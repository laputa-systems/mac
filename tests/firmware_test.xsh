use bsp.firmware.handoff

test diagnostic_bundle_checks_firmware_and_catalog [fs, error] {
  tempdir dir {
    let catalog = dir / "firmware-manifest.json"
    let record = dir / "firmware-binding.json"
    let archive_file = dir / "firmware.cpio"
    catalog.write("catalog")
    let empty: handoff.Binding = {catalog_sha256: hash.sha256(catalog)?.hex(), status: .CatalogOnly,
      vendorfw_sha256: "", binding: ""}
    record.write(json.encode(empty)?)
    handoff.verify_bundle(dir, empty)
    archive_file.write("fixture")
    assert handoff.verify_bundle(dir, empty) is Err(_)
    let digest = hash.sha256(archive_file)?.hex()
    let bound: handoff.Binding = {...empty, status: .Bound, vendorfw_sha256: digest, binding: f"sha256:{digest}"}
    assert handoff.verify_bundle(dir, bound) is Err(_)
    record.write(json.encode(bound)?)
    handoff.verify_bundle(dir, bound)
    archive_file.write("different")
    assert handoff.verify_bundle(dir, bound) is Err(_)
    archive_file.write("fixture")
    catalog.write("different")
    assert handoff.verify_bundle(dir, bound) is Err(_)
  }
}

test vendor_firmware_requires_the_bound_complete_archive [error, fs] {
  tempdir dir {
    let root = dir / "source"
    let vendor = root / "vendorfw"
    vendor.mkdir()
    let source = dir / "firmware.cpio"
    let runtime = dir / "run"
    runtime.mkdir()
    let active = runtime / "vendorfw"
    let manifest = vendor / ".vendorfw.manifest"
    manifest.write("")
    archive.create(source, root, [p"vendorfw"], .Cpio)
    let empty = f"sha256:{source.read_bytes()?.sha256().hex()}"
    assert handoff.stage(source, empty, runtime) is Err(_)
    assert !active.exists()?
    let valid = dir / "valid.cpio"
    manifest.write("fixture")
    (vendor / "calibration").write("per-device")
    archive.create(valid, root, [p"vendorfw"], .Cpio)
    let binding = f"sha256:{valid.read_bytes()?.sha256().hex()}"
    for wrong in ["", "none", "sha256:", empty, binding + "x"] {
      assert handoff.stage(valid, wrong, runtime) is Err(_)
      assert !active.exists()?
    }
    valid.truncate(valid.metadata()?.size / 2)
    let truncated = f"sha256:{valid.read_bytes()?.sha256().hex()}"
    assert handoff.stage(valid, truncated, runtime) is Err(_)
    assert !active.exists()?
    let full = dir / "full.cpio"
    archive.create(full, root, [p"vendorfw"], .Cpio)
    let expected = f"sha256:{full.read_bytes()?.sha256().hex()}"
    assert handoff.stage(full, expected, runtime)? == active
    assert (active / "calibration").read_text()? == "per-device"
    assert handoff.stage(full, expected, runtime) is Err(_)
    assert (active / ".vendorfw.manifest").read_text()? == "fixture"
  }
}
