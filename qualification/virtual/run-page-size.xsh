use vmlib.vm

type Artifact = {name: Str, url: Str, sha256: Str}
type Entry = {name: Str}
type Kernel = {artifacts: List[Artifact]}
type Lock = {entries: List[Any]}
type SeedFiles = {xsh: Str}
type Seed = {arch: Str, files: SeedFiles}

type Report = {at_pagesz: Int, expected: Int, accepted: Bool}

proc boot(dir: Path, image: Path, initrd: Path, expected: Int) -> Result[Report] {
  let qemu = process.which("qemu-system-aarch64")?
  let argv = [qemu.display(), "-machine", "virt", "-cpu", "max", "-accel", "tcg", "-m", "1024",
    "-nographic", "-nic", "none", "-no-reboot", "-kernel", image.display(),
    "-initrd", initrd.display(), "-append", f"console=ttyAMA0 quiet -- {expected}"]
  let guest = vm.start(qemu, argv, dir / "serial", dir / "stderr")?
  defer { vm.stop(guest) }
  let exited = vm.wait_exit(guest, time.monotonic()? + 180000000000)
  if exited is Err(_) { eprint (vm.qemu_log_text(guest.console_log, guest.qemu_log)?) }
  let status = exited?
  let markers = guest.console_log.read_lines()? |> where .starts_with("XSH ")
  guard status.ok and markers.len() == 1 else {
    eprint (vm.qemu_log_text(guest.console_log, guest.qemu_log)?)
    fail "expected one page-size report and clean exit"
  }
  let frame = markers[0][4..].split(" END")
  guard frame.len() == 2 else { fail "incomplete serial report" }
  let report = json.decode(frame[0])?.require_exact(Report)?
  print (json.encode(report)?)
  guard report.expected == expected and report.at_pagesz == 16384 else { fail "wrong guest page size or argument" }
  report
}

cli main(payload: Path, seed: Path) {
  let lock = json.read(p"sources.lock")?.require(Lock)?
  let kernels = [e for e in lock.entries if e.require(Entry)?.name == "kernel-aurora"]
  guard kernels.len() == 1 else { fail "expected one kernel-aurora" }
  let artifacts = kernels[0].require(Kernel)?.artifacts |> where .name == "payload"
  guard artifacts.len() == 1 else { fail "expected one kernel payload" }
  let artifact = artifacts[0]
  guard hash.digest_file(payload, "sha256")?.hex() == artifact.sha256 else { fail "wrong kernel payload" }
  let base = fp"{artifact.url}".name().replace(".tar.xz", with: "")
  let manifest = json.read(seed / "manifest.json")?.require(Seed)?
  guard manifest.arch == "aarch64" else { fail "expected aarch64 seed" }
  tempdir dir {
    let kernel = dir / "kernel"
    archive.extract(payload, kernel, .Tar, members: [fp"{base}/Image", fp"{base}/config"], strip_components: 1)
    guard "CONFIG_ARM64_16K_PAGES=y" in (kernel / "config").read_lines()? else { fail "wrong kernel config" }
    let root = dir / "root"
    (root / "proc").mkdir()
    (seed / "xsh").copy(to: root / "xsh")
    guard hash.digest_file(root / "xsh", "sha256")?.hex() == manifest.files.xsh else { fail "wrong seed XSH" }
    p"qualification/virtual/page-size-init.xsh".copy(to: root / "init")
    let initrd = dir / "initrd"
    archive.create(initrd, root, [p"."], .Cpio)
    print f"payload={artifact.sha256} xsh={manifest.files.xsh}"
    let image = kernel / "Image"
    guard boot(dir, image, initrd, 16384)?.accepted else { fail "guest rejected 16 KiB" }
    guard !boot(dir, image, initrd, 4096)?.accepted else { fail "guest accepted 4 KiB" }
  }
}
