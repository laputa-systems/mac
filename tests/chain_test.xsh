use qualification.emulated.darwin
use qualification.virtual.signature

test login_waits_for_kernel_shutdown_after_the_report {
  let report = "\nXSH {} END\r\n"
  let halt = "[   10.000] reboot: Power off not available: System halted instead\r\n"
  assert darwin.completed(bytes.from_text(report), false)
  assert !darwin.completed(bytes.from_text(report), true)
  assert !darwin.completed(bytes.from_text(halt + report), true)
  assert !darwin.completed(bytes.from_text(" END\nXSH {" + halt), true)
  assert darwin.completed(bytes.from_text(report + halt), true)
}

test disk_boot_rejects_invalid_inputs_before_staging [error, fs, process] {
  tempdir dir {
    let wrong = dir / "wrong.img"
    wrong.write("another disk")
    let work = dir / "boot"
    let inputs = [work, wrong, wrong, wrong, wrong, wrong]
    for sample in [
      {flags: ["--terminal-root", "root", "--terminal-disk", wrong.display()], reason: "select only one terminal root"},
      {flags: ["--terminal-disk", wrong.display()], reason: "wrong.img: archive digest mismatch"},
      {flags: ["--discover-disk"], reason: "U-Boot discovery requires a terminal disk"},
      {flags: ["--esp-laputa", "repo"], reason: "U-Boot discovery requires a terminal disk"},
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

test disk_discovery_checks_both_records_and_ordered_loads [error] {
  let listing = "Device 0: QEMU VirtIO Block Device\r\n    1413   generation.json\r\n 219902   root.json\r\n"
  let previous = "4974 generation.json\r\n430431 root.json\r\n"
  let kernel = "1234 bytes read in 2 ms\r\n"
  let initrd = "3456 bytes read in 3 ms\r\n"
  darwin.verify_discovery(listing, 0, 3456)
  darwin.verify_discovery(listing + kernel + initrd, 1234, 3456)
  assert darwin.verify_discovery(previous + kernel + initrd, 1234, 3456) is Err(_)
  for wrong in [kernel + initrd, listing, listing + kernel, listing + initrd + kernel, listing + kernel + initrd + initrd] {
    assert darwin.verify_discovery(wrong, 1234, 3456) is Err(_)
  }
}
