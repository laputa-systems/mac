##! Boot the integrated J313 diagnostic candidate and require its collector-shaped report.
use admission
use aurora
use qualification.hardware.boot_record as diag
use bsp.firmware.handoff

type Report = {board: Str, at_pagesz: Int, receipt_sha256: Str, generation_sha256: Str, root_readonly: Bool, sig_enforce: Str,
  pid1_exe: Str, scanner_pid: Int}
type DiagArtifacts = {image: Str, initrd: Str, uboot: Str, dtb: Str, disk: Str, boot_json: Str, runtime_tar: Str}
type DiagManifest = {format: Str, generation_id: Str, receipt_sha256: Str, boot_json_sha256: Str,
  artifacts: DiagArtifacts, firmware: handoff.Binding}
type Refusal = {expected_sha256: Str, rejected_sha256: Str}
const wrong_receipt = "0000000000000000000000000000000000000000000000000000000000000000"

proc tampered_initrd(bundle: Path, work: Path) -> Path {
  let root = work / "tamper-root"
  archive.extract(bundle / "initrd", root, .Cpio, links: .Refuse)
  (root / "receipt.sha256").write(wrong_receipt)
  let initrd = work / "initrd-tampered"
  archive.create(initrd, root, [p"."], .Cpio)
  initrd
}

cli main(bundle: Path, payload: Path, seed: Path, negative = false) {
  let lock = admission.acquire()?
  let manifest = json.read(bundle / "diag-manifest.json")?.require(DiagManifest)?
  guard manifest.format == "laputa-j313-diagnostic-1" else { fail "wrong diagnostic manifest" }
  handoff.verify_bundle(bundle, manifest.firmware)
  let boot_raw = (bundle / "boot.json").read_bytes()?
  guard boot_raw.sha256().hex() == manifest.boot_json_sha256 and manifest.artifacts.boot_json == manifest.boot_json_sha256 and
      (bundle / "boot.json.sha256").read_text()?.trim() == manifest.boot_json_sha256 else { fail "boot.json changed" }
  let boot = diag.decode_boot(boot_raw as Str)?
  guard boot.image == manifest.artifacts.image and boot.initrd == manifest.artifacts.initrd and
      boot.uboot == manifest.artifacts.uboot and boot.identity.receipt_sha256 == manifest.receipt_sha256 and
      rx"^[0-9a-f]{64}$".matches(boot.identity.generation_sha256) else { fail "boot.json disagrees with manifest" }
  for row in [
    {name: "Image", digest: manifest.artifacts.image},
    {name: "initrd", digest: manifest.artifacts.initrd},
    {name: "u-boot.bin", digest: manifest.artifacts.uboot},
    {name: "t8103-j313.dtb", digest: manifest.artifacts.dtb},
    {name: "disk.img", digest: manifest.artifacts.disk},
    {name: "runtime.tar", digest: manifest.artifacts.runtime_tar},
  ] {
    guard hash.digest_file(bundle / row.name, "sha256")?.hex() == row.digest else { fail f"changed {row.name}" }
  }
  tempdir work {
    guard !("," in work.display()) else { fail "unsupported QEMU drive path" }
    let {image, modules} = aurora.bundle(work, payload, bundle.display())?
    guard hash.digest_file(image, "sha256")?.hex() == manifest.artifacts.image else { fail "wrong Aurora Image" }
    let disk = bundle / "disk.img"
    let before = hash.digest_file(disk, "sha256")?.hex()
    let drives = ["-drive", f"file={disk},if=none,id=diagroot,format=raw,readonly=on",
      "-device", "virtio-blk-pci,drive=diagroot"]
    if negative {
      let initrd = tampered_initrd(bundle, work)
      let dir = work / "negative"
      dir.mkdir()
      let frame = aurora.boot(dir, image, initrd, "panic=1 module.sig_enforce=1 XSH_MODULE_PATH=/", drives:)?
      let refusal = json.decode(frame)?.require_exact(Refusal)?
      guard refusal.expected_sha256 == wrong_receipt and refusal.rejected_sha256 == manifest.receipt_sha256 and
          refusal.rejected_sha256 != wrong_receipt else { fail "wrong diagnostic receipt refusal" }
      guard hash.digest_file(disk, "sha256")?.hex() == before else { fail "diagnostic disk changed" }
      print "PASS diagnostic tamper refused"
      return
    }
    let dir = work / "boot"
    dir.mkdir()
    let frame = aurora.boot(dir, image, bundle / "initrd",
      "panic=1 module.sig_enforce=1 XSH_MODULE_PATH=/", drives:)?
    let report = json.decode(frame)?.require_exact(Report)?
    guard report.board == "j313-diagnostic" and report.at_pagesz == 16384 and
        report.generation_sha256 == boot.identity.generation_sha256 and
        report.receipt_sha256 == manifest.receipt_sha256 and report.root_readonly and
        report.sig_enforce == "Y" and report.pid1_exe == "/newroot/usr/bin/xsh" and
        report.scanner_pid > 1 else { fail f"unexpected diagnostic report {frame}" }
    guard hash.digest_file(disk, "sha256")?.hex() == before else { fail "diagnostic disk changed" }
    print f"PASS diagnostic boot receipt={report.receipt_sha256} scanner={report.scanner_pid}"
  }
}
