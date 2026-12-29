##! Require evidence from the running host for the emulated and BSP cases.
use qualification.virtual.signature

type Host = {machine: Str, system: Str}
type Receipt = {schema: Int, id: Str, outcome: Str, backend: Str, host: Host, machine: Str, artifacts: Map[Any]}
type Lock = {entries: List[Any]}
type Named = {name: Str}
type Kernel = {artifacts: List[Payload]}
type Payload = {name: Str, url: Str, sha256: Str}
type Source = {source_url: Str, source_sha256: Str}
type Asset = {url: Str, sha256: Str, size: Int}
type Runtime = {targets: Map[Asset]}

## Hash one local artifact with SHA-256.
export proc digest(file: Path) -> Result[Str, Error] {
  hash.digest_file(file, "sha256")?.hex()
}

## Reject a download that differs from its lock.
export proc verify(file: Path, expected: Str) -> Result[Unit, Error] {
  guard digest(file)? == expected else { fail f"{file}: archive digest mismatch" }
}

proc locked(name: Str) -> Result[Any, Error] {
  let lock = json.read(p"sources.lock")?.require(Lock)?
  let entries = [e for e in lock.entries if e.require(Named)?.name == name]
  guard entries.len() == 1 else { fail f"expected one locked {name}" }
  entries[0]
}

proc fetch(file: Path, url: Str, expected: Str) {
  let _ = net.download({url, dest: file, timeout: 300s, redirects: 10, fail_status: true})?
  verify(file, expected)
  print f"{url} {expected}"
}

## Fetch and verify the qemu-sptm source archive.
export proc emulator_source(file: Path) -> Result[Unit, Error] {
  let source = locked("qemu-sptm")?.require(Source)?
  fetch(file, source.source_url, source.source_sha256)
}

## Both hosts run the same ARM64 guest from the pinned Stuff checkout.
export proc guest_xsh(file: Path) -> Result[Unit, Error] {
  let runtime = toml.decode(p".work/guest-runtime/fleet/xsh-runtime.toml".read_text()?)?.require(Runtime)?
  let asset = runtime.targets.get("aarch64-linux-musl")?
  fetch(file, asset.url, asset.sha256)
  guard fs.stat(file)?.size == asset.size else { fail "wrong guest XSH size" }
  file.chmod(0o755)
}

## Extract only the locked boot or board comparison inputs.
export proc distribution(tmp: Path, boot: Bool) -> Result[Path, Error] {
  let payloads = locked("kernel-aurora")?.require(Kernel)?.artifacts |> where .name == "payload"
  guard payloads.len() == 1 else { fail "expected one locked kernel payload" }
  let payload = payloads[0]
  let file = tmp / "artifacts/kernel-dist.tar.xz"
  if boot { fetch(file, payload.url, payload.sha256) } else { verify(file, payload.sha256) }
  let base = fp"{payload.url}".name().replace(".tar.xz", with: "")
  let modules = "lib/modules/7.4.0-aurora26"
  let drivers = [fp"{base}/{modules}/{driver}" for driver in signature.drivers]
  let extra = if boot { [] } else {
    [fp"{base}/dtb/apple/t8103-j313.dtb", fp"{base}/module-signing-cert.der", @drivers]
  }
  let dest = tmp / "reference"
  archive.extract(file, dest, .Tar, members: [fp"{base}/dtb/apple/t8103-j274.dtb", fp"{base}/Image", @extra], strip_components: 1)
  if !boot {
    print "Checking signed reference modules in the locked Aurora distribution"
    signature.platform(dest / "Image", dest / "module-signing-cert.der", dest / modules)
  }
  dest
}

## Check the case identity, host, outcome and artifact digests.
export proc receipt(dir: Path, id: Str, arch: Str, outcome: Str, backend: Str, artifacts: Map[Str]) -> Result[Unit, Error] {
  let row = json.read(dir / f"{id}.json")?.require(Receipt)?
  guard row.schema == 1 and (backend != "tcg" or row.machine == "darwin") else { fail f"{id}: wrong schema or machine" }
  guard row.id == id and row.outcome == outcome and row.backend == backend else { fail f"{id}: unexpected receipt {row.outcome}" }
  guard row.host.machine == arch and row.host.system == "Linux" else { fail f"{id}: wrong runner" }
  for {key, value} in artifacts {
    guard row.artifacts.get(f"{key}_sha256")?.require(Str)? == value else { fail f"{id}: {key} digest mismatch" }
  }
  print f"{id} {outcome} {json.encode(artifacts)?}"
}

## Require the ordered guest trace and all three negative controls.
export proc uart(work: Path) -> Result[Unit, Error] {
  let waiting = ["M0-PAYLOAD-START", "M0-TIMER-TICK-PASS", "M0-ADT-PASS", "M0-AIC-IDLE-PASS",
    "M0-FIQ-EXC", "M0-FIQ-PASS", "M0-AIC-WAIT"]
  let injected = [@waiting, "M0-IRQ-EXC", "M0-AIC-GOT byte=0x5a count=1", "M0-AIC-PASS", "M0-SENTINEL-PASS"]
  for tag in ["good-inject", "noinject"] {
    let lines = (work / f"{tag}.uart0.log").read_lines()? |> where .starts_with("M0-")
    let expected = if tag == "noinject" { waiting } else { injected }
    guard lines == expected else { fail f"{tag}: unexpected UART sequence {json.encode(lines)?}" }
  }
  for tag in ["badfw", "baduart"] {
    guard (work / f"{tag}.uart0.log").read_bytes()?.len() == 0 else { fail f"{tag}: unexpected UART output" }
  }
  guard "firmware-version doesn't match qemu-sptm" in (work / "badfw.stderr.log").read_text()? else { fail "missing firmware rejection" }
  for tag in ["noinject", "baduart"] {
    guard "terminating on signal 15" in (work / f"{tag}.stderr.log").read_text()? else { fail f"{tag}: premature exit" }
  }
}

## Verify M0 against the built emulator and synthetic inputs.
export proc emulated(tmp: Path, arch: Str, qemu: Str) -> Result[Unit, Error] {
  let work = tmp / "m0"
  let dir = work / "receipts"
  receipt(dir, "M0-BUILD-001", arch, "pass_build", "tcg", {qemu})
  for i in [1, 2, 3, 4, 5, 6, 7, 8] {
    let tag = ["good-inject", "good-inject", "good-inject", "good-inject", "good-inject", "badfw", "baduart", "noinject"][i - 1]
    let boot = if tag == "baduart" { tag } else { "good" }
    let adt = if tag == "badfw" { tag } else { "good" }
    receipt(dir, f"M0-EMU-00{i}", arch, "pass_emulated", "tcg",
      {qemu, bootkc: digest(work / f"bootkc-{boot}.macho")?, dtree: digest(work / f"{adt}.adt")?, log: digest(work / f"{tag}.uart0.log")?})
  }
  uart(work)
}

## Bind the Linux boot checks to the locked distribution and generated inputs.
export proc linux_boot(tmp: Path, arch: Str, qemu: Str, reference: Path) -> Result[Unit, Error] {
  let work = tmp / "m0/m01"
  let image = digest(reference / "Image")?
  let board = digest(reference / "dtb/apple/t8103-j274.dtb")?
  let initrd = digest(work / "initrd.cpio")?
  let dtree = digest(work / "linux.adt")?
  for i in [1, 2, 3, 4, 5, 6] {
    let boot = if i == 6 { "corrupt" } else { "trampoline" }
    let tag = if i == 6 { "corrupt" } else { "linux" }
    receipt(tmp / "m0/receipts", f"M0.1-00{i}", arch, "pass_emulated", "tcg",
      {qemu, image, board, initrd, dtree, bootkc: digest(work / f"bootkc-{boot}.macho")?, log: digest(work / f"{tag}.uart0.log")?})
  }
}

## Bind each handoff to the raw Aura variant just built for this host.
export proc aura_boot(tmp: Path, arch: Str, qemu: Str, aura: Path) -> Result[Unit, Error] {
  let work = tmp / "m0/m01"
  let dtree = digest(work / "aura.adt")?
  for variant in ["stage1", "dev", "stage2"] {
    receipt(tmp / "m0/receipts", f"Aura-{variant}", arch, "pass_emulated", "tcg", {
      qemu, dtree, aura: digest(aura / variant / "aura.bin")?,
      bootkc: digest(work / f"aura-{variant}.macho")?, log: digest(work / f"aura-{variant}.log")?,
    })
  }
}

## Check the armv8 start.S offsets in the actual apple_m1 image shipped to the guest.
export pure uboot_layout(image: Bytes) -> Result[Unit, Error] {
  let size = bytes.unpack_le(image, 8, offset: 72)?
  let start = bytes.unpack_le(image, 8, offset: 80)?
  let end = bytes.unpack_le(image, 8, offset: 88)?
  guard size == image.len() and 96 <= start and start < end and end <= size else {
    fail f"invalid U-Boot BSS overlay: start={start} end={end} size={size}"
  }
}

## Verify all three source builds against their receipts and board data.
export proc bsp(tmp: Path, arch: Str) -> Result[Unit, Error] {
  let root = tmp / "m2-bsp"
  let dir = tmp / "m0/receipts"
  var aura: Map[Str] = {}
  for variant in ["dev", "stage1", "stage2"] {
    let file = root / f"aura/{variant}/aura.macho"
    guard file.read_bytes()?[0..8].hex() == "cffaedfe0c000001" else { fail f"{file}: expected arm64 Mach-O" }
    aura[f"aura_{variant}_macho"] = digest(file)?
  }
  guard (aura.values() |> unique-by . |> count()) == 3 else { fail "duplicate Aura variants" }
  aura["log"] = digest(root / "aura.log")?
  receipt(dir, "M2-BSP-001", arch, "pass_build", "native-build", aura)
  let binary = root / "u-boot/u-boot.bin"
  let dtb = root / "u-boot/u-boot.dtb"
  receipt(dir, "M2-BSP-002", arch, "pass_build", "native-build",
    {log: digest(root / "uboot.log")?, uboot_bin: digest(binary)?, uboot_dtb: digest(dtb)?})
  let compatible = run.text fdtget $dtb / compatible
  guard "apple,j274" in compatible.fields() else { fail "wrong U-Boot board" }
  let image = binary.read_bytes()?
  uboot_layout(image)
  guard image.find(bytes.from_text("U-Boot ")) != null else { fail "missing U-Boot version" }
  let reference = distribution(tmp, false)?
  var dtbs: Map[Str] = {}
  for board in ["j274", "j313"] {
    let name = f"dtb/apple/t8103-{board}.dtb"
    let sha = digest(root / "kernel" / name)?
    guard sha == digest(reference / name)? else { fail f"{board}: DTB differs from locked payload" }
    dtbs[f"dtb_{board}"] = sha
  }
  dtbs["log"] = digest(root / "kernel.log")?
  receipt(dir, "M2-BSP-003", arch, "pass_build", "native-build", dtbs)
}
