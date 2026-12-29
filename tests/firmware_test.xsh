use bsp.firmware.handoff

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
