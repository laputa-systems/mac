use qualification.virtual.signature

test disk_boot_rejects_invalid_inputs_before_staging [error, fs, process] {
  tempdir dir {
    let wrong = dir / "wrong.img"
    wrong.write("another disk")
    let work = dir / "boot"
    let inputs = [work, wrong, wrong, wrong, wrong, wrong]
    for sample in [
      {flags: ["--terminal-root", "root", "--terminal-disk", wrong.display()], reason: "select only one terminal root"},
      {flags: ["--terminal-disk", wrong.display()], reason: "wrong.img: archive digest mismatch"},
      {flags: ["--serial-login"], reason: "serial login requires a terminal disk"},
      {flags: ["--build-dir", "build"], reason: "source kernel requires a terminal disk"},
    ] {
      let flags = sample.flags
      let reply = run.capture --text xsh qualification/emulated/run-chain.xsh -- @inputs @flags
      assert !reply.status.ok and sample.reason in reply.stderr
      assert !work.exists()?
    }
  }
}

test source_disk_checks_the_full_inventory_before_using_selected_modules [error, fs] {
  tempdir dir {
    let modules = p"lib/modules/7.4.0-aurora26"
    let driver = modules / "kernel/drivers/virtio/virtio_mmio.ko"
    let order = modules / "modules.order"
    let reference = dir / "reference"
    let staged = dir / "staged"
    let out = dir / "build"
    out.mkdir()
    (reference / modules).mkdir()
    (reference / "config").write("config")
    (reference / order).write("virtio_mmio.ko\nother.ko\n")
    (out / "Image").write("image")
    (out / "module-signing-cert.der").write("cert")
    for name in signature.drivers {
      let file = staged / modules / name
      file.parent().mkdir()
      file.write(name)
    }
    (staged / driver).parent().mkdir()
    (staged / driver).write("transport")
    (staged / order).write("virtio_mmio.ko\nother.ko\n")
    (staged / "unrelated").write("unused")
    archive.create(out / "modules.tar", staged, [p"lib", p"unrelated"], .Tar)
    (out / "config").write("incompatible")
    assert signature.stage_source(out, dir / "bad-config", reference, selected: [driver]) is Err(_)
    (out / "config").write("config")
    let verified = dir / "verified"
    signature.stage_source(out, verified, reference, selected: [driver])
    assert (verified / driver).read_text()? == "transport" and !(verified / "unrelated").exists()?
    for name in signature.drivers { assert (verified / modules / name).read_text()? == name }
    signature.stage_source(out, dir / "all", reference)
    assert (dir / "all/unrelated").read_text()? == "unused"
    (reference / order).write("virtio_mmio.ko\n")
    assert signature.stage_source(out, dir / "bad-order", reference, selected: [driver]) is Err(_)
  }
}
