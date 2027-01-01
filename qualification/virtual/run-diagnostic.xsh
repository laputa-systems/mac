##! Boot the integrated J313 diagnostic candidate and require its collector-shaped report.
use admission
use aurora
use qualification.hardware.boot_record as diag
use qualification.hardware.diagnostic_failure
use bsp.firmware.handoff
use system.activation

type Report = {board: Str, at_pagesz: Int, receipt_sha256: Str, generation_sha256: Str, root_readonly: Bool, sig_enforce: Str,
  pid1_exe: Str, scanner_pid: Int}
type DiagArtifacts = {image: Str, initrd: Str, uboot: Str, dtb: Str, disk: Str, boot_json: Str}
type DiagManifest = {format: Str, generation_id: Str, receipt_sha256: Str, boot_json_sha256: Str, accounts_sha256: Str,
  artifacts: DiagArtifacts, firmware: handoff.Binding}
type Refusal = {expected_sha256: Str, rejected_sha256: Str}
type ServiceHealth = {name: Str, state: Str}
type ServiceReady = {name: Str, boottime_ns: Int}
type BootTimings = {first_userspace_boottime_ns: Int, service_ready_boottime_ns: List[ServiceReady]}
type HealthReport = {format: Str, generation_id: Str, boot_serial: Int, root_digest: Str, profile: Str,
  services: List[ServiceHealth], timings: BootTimings}
type HealthSummary = {health: HealthReport, host_key_sha256: Str, accounts_sha256: Str, boot_markers: Int}
const wrong_receipt = "0000000000000000000000000000000000000000000000000000000000000000"

proc tampered_initrd(bundle: Path, work: Path) -> Path {
  let root = work / "tamper-root"
  archive.extract(bundle / "initrd", root, .Cpio, links: .Refuse)
  (root / "receipt.sha256").write(wrong_receipt)
  let initrd = work / "initrd-tampered"
  archive.create(initrd, root, [p"."], .Cpio)
  initrd
}

proc tampered_firmware_initrd(bundle: Path, work: Path) -> Result[Path, Error] {
  let root = work / "firmware-tamper-root"
  archive.extract(bundle / "initrd", root, .Cpio, links: .Refuse)
  guard (root / "firmware.cpio").exists() else { fail "bound firmware is missing from the initrd" }
  (root / "firmware.cpio").write("tampered firmware")
  let initrd = work / "initrd-firmware-tampered"
  archive.create(initrd, root, [p"."], .Cpio)
  initrd
}

cli main(bundle: Path, payload: Path, seed: Path, negative = false, firmware_negative = false, boot_serial = 1) {
  let lock = admission.acquire()?
  guard !negative or !firmware_negative else { fail "select only one negative case" }
  let manifest = json.read(bundle / "diag-manifest.json")?.require(DiagManifest)?
  guard manifest.format == "laputa-j313-diagnostic-2" else { fail "wrong diagnostic manifest" }
  handoff.verify_bundle(bundle, manifest.firmware)
  let boot_raw = (bundle / "boot.json").read_bytes()?
  guard boot_raw.sha256().hex() == manifest.boot_json_sha256 and manifest.artifacts.boot_json == manifest.boot_json_sha256 and
      (bundle / "boot.json.sha256").read_text()?.trim() == manifest.boot_json_sha256 else { fail "boot.json changed" }
  let boot = diag.decode_boot(boot_raw as Str)?
  guard boot.image == manifest.artifacts.image and boot.initrd == manifest.artifacts.initrd and
      boot.uboot == manifest.artifacts.uboot and boot.firmware_binding == manifest.firmware.binding and
      boot.identity.receipt_sha256 == manifest.receipt_sha256 and
      rx"^[0-9a-f]{64}$".matches(boot.identity.generation_sha256) else { fail "boot.json disagrees with manifest" }
  for row in [
    {name: "Image", digest: manifest.artifacts.image},
    {name: "initrd", digest: manifest.artifacts.initrd},
    {name: "u-boot.bin", digest: manifest.artifacts.uboot},
    {name: "t8103-j313.dtb", digest: manifest.artifacts.dtb},
    {name: "disk.img", digest: manifest.artifacts.disk},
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
    if firmware_negative {
      guard manifest.firmware.status == .Bound else { fail "firmware negative requires a bound candidate" }
      let initrd = tampered_firmware_initrd(bundle, work)?
      let dir = work / "firmware-negative"
      dir.mkdir()
      let before_boot = hash.digest_file(disk, "sha256")?.hex()
      let console = aurora.boot_failure(dir, image, initrd, "panic=1 module.sig_enforce=1 XSH_MODULE_PATH=/",
        "LAPUTA_DIAGNOSTIC_FAILURE ", drives:)?
      let expected: List[diagnostic_failure.DiagnosticFailure] = [.FirmwareArchiveChanged]
      guard diagnostic_failure.parse_failures(console)? == expected else { fail "unexpected firmware failure reason" }
      guard hash.digest_file(disk, "sha256")?.hex() == before_boot else { fail "diagnostic disk changed" }
      print "PASS firmware tamper refused"
      return
    }
    let original = activation.activation_status(bundle / "generations")?
    guard original.current.id == manifest.generation_id else { fail "manifest does not name the current generation" }
    let store = work / "activation"
    store.mkdir()
    (store / "images").symlink(to: path.absolute(bundle / "generations/images")?)?
    activation.activation_install(store, original.fallback, original.admission_policy)?
    activation.activation_stage(store, original.current)?
    let launch = activation.activation_select_image(store)?
    guard launch.image.id == manifest.generation_id and launch.boot_serial == boot_serial and launch.failed == null else {
      fail "unexpected upgrade selection"
    }
    let foreign = work / "foreign-state"
    foreign.mkdir()
    let split = ["-drive", f"file={launch.image.disk_file},if=none,id=bare,format=raw,readonly=on",
      "-device", "virtio-blk-pci,drive=bare", @drives]
    let rejected = aurora.boot_failure(foreign, image, bundle / "initrd",
      "panic=1 module.sig_enforce=1 XSH_MODULE_PATH=/ laputa.root=/dev/vda",
      "LAPUTA_STATE_FAILED no state partition on generation disk", drives: split)?
    guard rejected.find("LAPUTA_STATE_SEEDED") == null and rejected.find("LAPUTA_STATE_READY") == null else {
      fail "accepted state from a different disk"
    }
    let dir = work / "boot"
    dir.mkdir()
    let writable = work / "disk.img"
    let _ = fs.copy_file(disk, writable, sparse: "auto", reflink: "auto", overwrite: false)?
    let boot_drives = ["-drive", f"file={writable},if=none,id=diagroot,format=raw",
      "-device", "virtio-blk-pci,drive=diagroot"]
    let network = ["-netdev", "user,id=net0", "-device", "virtio-net-pci,netdev=net0"]
    let cmdline = f"panic=1 module.sig_enforce=1 XSH_MODULE_PATH=/ LAPUTA_DIAGNOSTIC_HEALTH=1 LAPUTA_GENERATION_ID={manifest.generation_id} LAPUTA_BOOT_SERIAL={boot_serial}"
    let frame = aurora.boot(dir, image, bundle / "initrd", cmdline, drives: boot_drives, network: network)?
    let report = json.decode(frame)?.require_exact(Report)?
    guard report.board == "j313-diagnostic" and report.at_pagesz == 16384 and
        report.generation_sha256 == boot.identity.generation_sha256 and
        report.receipt_sha256 == manifest.receipt_sha256 and report.root_readonly and
        report.sig_enforce == "Y" and report.pid1_exe == "/newroot/usr/bin/xsh" and
        report.scanner_pid > 1 else { fail f"unexpected diagnostic report {frame}" }
    let console = (dir / "serial").read_text()?
    let console_lines = [line.trim() for line in console.lines()]
    if manifest.firmware.status == .Bound {
      guard f"LAPUTA_FIRMWARE_BOUND {manifest.firmware.vendorfw_sha256}" in console_lines else {
        fail "missing bound firmware report"
      }
    } else {
      guard "LAPUTA_FIRMWARE_CATALOG_ONLY" in console_lines else { fail "missing catalog-only firmware report" }
    }
    for marker in ["LAPUTA_STATE_SEEDED", "LAPUTA_STATE_READY", "LAPUTA_STATE_MOUNTED /dev/vda3"] {
      guard marker in console_lines else { fail f"missing maintained state marker {marker}" }
    }
    let health_lines = [line for line in console.lines() if line.starts_with("LAPUTA_DIAGNOSTIC_HEALTH ")]
    guard health_lines.len() == 1 else { fail "expected one maintained health summary" }
    let summary = json.decode(health_lines[0][25..])?.require_exact(HealthSummary)?
    let health = summary.health
    guard health.format == "laputa-guest-health-1" and health.profile == "qemu-maintained-xtty" and
        health.generation_id == manifest.generation_id and health.boot_serial == boot_serial and
        health.root_digest == boot.identity.generation_sha256 else { fail "unexpected maintained health identity" }
    let oxish = [service for service in health.services if service.name == "oxish"]
    let firewall = [service for service in health.services if service.name == "firewall"]
    guard oxish.len() == 1 and oxish[0].state == "running" and
        firewall.len() == 1 and firewall[0].state == "running" else { fail "maintained services are not running" }
    guard rx"^[0-9a-f]{64}$".matches(summary.host_key_sha256) and
        rx"^[0-9a-f]{64}$".matches(summary.accounts_sha256) and
        summary.accounts_sha256 == manifest.accounts_sha256 and summary.boot_markers == 1 else {
      fail "maintained state evidence is incomplete"
    }
    let services: List[activation.ServiceHealth] = [activation.ServiceHealth(name: service.name, state: service.state) for service in health.services]
    let guest_report: activation.GuestHealthReport = {
      format: health.format,
      generation_id: health.generation_id,
      boot_serial: health.boot_serial,
      root_digest: health.root_digest,
      profile: health.profile,
      services: services,
    }
    activation.activation_confirm_guest_health(store, guest_report,
      {profile: "qemu-maintained-xtty", critical_services: ["oxish", "firewall"]})?
    let confirmed = activation.activation_status(store)?
    guard confirmed.current == original.current and confirmed.fallback == original.fallback and
        confirmed.pending == null and confirmed.failure == null and confirmed.boot_serial == boot_serial and
        confirmed.last_operation == "confirmed" else { fail "unexpected confirmed upgrade" }
    guard hash.digest_file(disk, "sha256")?.hex() == before else { fail "diagnostic disk changed" }
    guard hash.digest_file(writable, "sha256")?.hex() != before else { fail "diagnostic state was not written" }
    let changed = work / "changed-collector"
    changed.mkdir()
    let root = changed / "root"
    archive.extract(bundle / "initrd", root, .Cpio, links: .Refuse)
    (root / "collector.accounts").write("unrelated\n")
    let altered = changed / "initrd"
    archive.create(altered, root, [p"."], .Cpio)
    let refusal = aurora.boot_failure(changed, image, altered, "panic=1 module.sig_enforce=1 laputa.tether=1",
      "LAPUTA_STATE_FAILED collector account differs from this boot", drives: boot_drives)?
    guard "LAPUTA_STATE_READY" not in refusal and "LAPUTA_J313_INIT_VERIFIED" not in refusal else {
      fail "started with unrelated collector state"
    }
    print f"PASS diagnostic boot receipt={report.receipt_sha256} scanner={report.scanner_pid} oxish={summary.host_key_sha256[..12]} markers={summary.boot_markers} upgrade={confirmed.current.id}"
  }
}
