##! Exercise the diagnostic guest's firmware catalog and bound-archive staging branches in QEMU.
use admission
use aurora
use bsp.firmware.handoff
use qualification.hardware.diagnostic_failure as failure

const init = p"qualification/hardware/diagnostic-init.xsh"

proc make_initrd(work: Path, name: Str, seed: Path, binding: handoff.Binding, firmware: Path?) -> Result[Path, Error] {
  let root = work / f"{name}-root"
  root.mkdir()
  fs.install(seed / "xsh", root / "xsh", 0o755, parents: true, overwrite: true)?
  fs.install(init, root / "init", 0o755, parents: true, overwrite: true)?
  let catalog = root / "firmware-manifest.json"
  catalog.write("catalog")
  let record = {...binding, catalog_sha256: hash.sha256(catalog)?.hex()}
  (root / "firmware-binding.json").write(json.encode(record)? + "\n")
  (root / "plan").write("")
  if let path = firmware {
    fs.install(path, root / "firmware.cpio", 0o644, parents: true, overwrite: true)?
  }
  let initrd = work / f"{name}.cpio"
  archive.create(initrd, root, [p"."], .Cpio)?
  initrd
}

cli main(image: Path, seed: Path, work: Path) {
  let lock = admission.acquire()?
  let catalog_only: handoff.Binding = {catalog_sha256: "", status: .CatalogOnly, vendorfw_sha256: "", binding: ""}
  let catalog = make_initrd(work, "catalog", seed, catalog_only, null)?
  let optional_dir = work / "optional-signatures"
  optional_dir.mkdir()
  let optional = aurora.boot_failure(optional_dir, image, catalog, "panic=1",
    "DIAGNOSTIC_FAILED module signatures optional")?
  assert optional.find("LAPUTA_FIRMWARE_") == null
  let dir = work / "catalog"
  dir.mkdir()
  let console = aurora.boot_failure(dir, image, catalog, "panic=1 module.sig_enforce=1", "LAPUTA_FIRMWARE_CATALOG_ONLY")?
  let missing: List[failure.DiagnosticFailure] = [.MissingGenerationReceipt]
  assert failure.parse_failures(console)? == missing

  let vendor_root = work / "vendor-root"
  vendor_root.mkdir()
  let vendor = vendor_root / "vendorfw"
  vendor.mkdir()
  (vendor / ".vendorfw.manifest").write("manifest")
  (vendor / "calibration").mkdir()
  (vendor / "calibration/fixture").write("calibration")
  let archive_file = work / "vendor.cpio"
  archive.create(archive_file, vendor_root, [p"vendorfw"], .Cpio)?
  let digest = hash.digest_file(archive_file, "sha256")?.hex()
  let bound: handoff.Binding = {catalog_sha256: "", status: .Bound, vendorfw_sha256: digest, binding: f"sha256:{digest}"}
  let bound_initrd = make_initrd(work, "bound", seed, bound, archive_file)?
  let bound_dir = work / "bound"
  bound_dir.mkdir()
  let bound_console = aurora.boot_failure(bound_dir, image, bound_initrd, "panic=1 module.sig_enforce=1", f"LAPUTA_FIRMWARE_BOUND {digest}")?
  assert failure.parse_failures(bound_console)? == missing

  let bad_file = work / "bad.cpio"
  bad_file.write("tampered")
  let tamper_initrd = make_initrd(work, "tamper", seed, bound, bad_file)?
  let tamper_dir = work / "tamper"
  tamper_dir.mkdir()
  let tamper_console = aurora.boot_failure(tamper_dir, image, tamper_initrd, "panic=1 module.sig_enforce=1", "LAPUTA_DIAGNOSTIC_FAILURE ")?
  let changed: List[failure.DiagnosticFailure] = [.FirmwareArchiveChanged]
  assert failure.parse_failures(tamper_console)? == changed

  let unbound_initrd = make_initrd(work, "unbound", seed, catalog_only, archive_file)?
  let unbound_dir = work / "unbound"
  unbound_dir.mkdir()
  let unbound_console = aurora.boot_failure(unbound_dir, image, unbound_initrd, "panic=1 module.sig_enforce=1", "LAPUTA_DIAGNOSTIC_FAILURE ")?
  let unbound: List[failure.DiagnosticFailure] = [.UnboundFirmwareArchive]
  assert failure.parse_failures(unbound_console)? == unbound
  print "firmware staging QEMU checks passed"
}
