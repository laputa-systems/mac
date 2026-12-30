##! Exercise canonical generation selection with a disposable, persistent XFS volume.
use admission
use aurora
use system.activation
use system.installed_state
use system.image as gpt

proc verified(source: Path, dest: Path, digest: Str) {
  source.copy(to: dest)
  guard hash.digest_file(dest, "sha256")?.hex() == digest else { fail f"changed {source}" }
}

cli main(bundle: Path, payload: Path, extracted: Path, activation_sha = "d36cd82a5cd179e81a53dfd806be14308393bdae0358354ddbf829dc8211015f", disk_sha = "") {
  let lock = admission.acquire()?
  let repo = fp"{e"XSH_MODULE_PATH"?}"
  let head = run.text git --no-replace-objects -C $repo rev-parse HEAD
  guard head.trim() == "4b677fcc8f7b46bff1154c05e0dfeb554f1c2cdc" else { fail "wrong Laputa revision" }
  tempdir work {
    guard !("," in work.display()) else { fail "unsupported QEMU drive path" }
    let records = work / "generations"
    records.mkdir()
    verified(bundle / "generations/activation.json", records / "activation.json", activation_sha)
    let initial = activation.activation_status(records)?
    let images = initial.admission_policy.images
    for item in images {
      let path = fp"images/{item.generation.id}"
      let dest = records / path
      dest.mkdir()
      let source = bundle / "generations" / path
      for name in ["disk", "kernel", "receipt.json"] { (source / name).copy(to: dest / name) }
      let _ = activation.activation_verify_image(records, item.generation)?
    }
    let volume = work / "state"
    let stage = work / "root"
    (stage / "proc").mkdir()
    if disk_sha != "" {
      verified(bundle / "disk.img", volume, disk_sha)
      gpt.verify_disk(volume)
      (stage / "state-label").write(gpt.vm_state_label)
    } else {
      guard !(bundle / "diag-manifest.json").exists() else { fail "diagnostic bundle requires --disk-sha" }
      let libc = work / "libc.so"
      let mkfs = work / "mkfs.xfs"
      verified(extracted / "usr/lib/libc.so", libc, "570b402503893c466b1fa2a99f7f4a334f1683d9c569b543c1dd204efdaf1caf")
      verified(extracted / "usr/bin/mkfs.xfs", mkfs, "c8e04589ef0c1313e62ea0933d148231c85d0a827379651c3395ec1da7e53821")
      let size = installed_state.state_minimum_bytes - installed_state.state_reserved_tail_bytes
      volume.write(b"")
      volume.truncate(installed_state.state_minimum_bytes)
      run qemu-aarch64 $libc $mkfs -q -f -L ${installed_state.state_partition_name} -d f"size={size}" $volume
      guard installed_state.state_content(bytes.read_at(volume, 0, 4096)?)? == installed_state.XfsState else { fail "expected XFS" }
    }
    (stage / "sys").mkdir()
    verified(extracted / "usr/bin/xsh", stage / "xsh", "3571198fa784f9b7a1832bb629058896e1f13bca3404a4aac3411b411ba120fd")
    p"qualification/virtual/state-init.xsh".copy(to: stage / "init")
    let tarball = work / "laputa.tar"
    run git --no-replace-objects -C $repo archive 4b677fcc8f7b46bff1154c05e0dfeb554f1c2cdc system/activation.xsh system/installed_state.xsh system/kept_files.xsh system/saved_files.xsh system/first_boot.xsh installer/state_seed.xsh installer/phase.xsh installer/desktop_account.xsh installer/time_zone.xsh > $tarball
    archive.extract(tarball, stage, .Tar, links: .Refuse)
    (stage / "root").mkdir()
    (stage / "state").mkdir()
    let {image, modules} = aurora.bundle(work, payload, bundle.display())?
    let kernel = hash.digest_file(image, "sha256")?.hex()
    let drivers = ["drivers/virtio/virtio_pci_legacy_dev", "drivers/virtio/virtio_pci_modern_dev", "drivers/virtio/virtio_pci", "fs/xfs/xfs"]
    for driver in drivers {
      let path = modules / f"kernel/{driver}.ko"
      path.copy(to: stage / path.name())
    }
    (stage / "plan").write_lines([fp"{driver}.ko".name() for driver in drivers])
    var prior = ""
    let order = [0, 1, 1, 0]
    for step in range(order.len()) {
      let item = images[order[step]]
      if step == 1 { activation.activation_stage(records, item.generation) }
      let launch = activation.activation_select_image(records)?
      guard launch.image.id == item.generation.id and item.generation.kernel == kernel else { fail "wrong boot selection" }
      let dir = work / f"boot-{step}"
      dir.mkdir()
      let initrd = dir / "initrd"
      (stage / "receipt").write(item.generation.root_digest)
      (stage / "prior").write(prior)
      archive.create(initrd, stage, [p"."], .Cpio)
      let drives = [
        "-drive", f"file={launch.image.disk_file},if=none,id=rootfs,format=raw,readonly=on", "-device", "virtio-blk-pci,drive=rootfs",
        "-drive", f"file={volume},if=none,id=state,format=raw", "-device", "virtio-blk-pci,drive=state",
      ]
      let report = aurora.boot(dir, image, initrd, "panic=1 module.sig_enforce=1 XSH_MODULE_PATH=/", drives:)?
      guard report == item.generation.root_digest else { fail "wrong guest receipt" }
      print f"serial={launch.boot_serial} mounted={launch.image.id} receipt={report}"
      prior += report
    }
    let restored = activation.activation_status(records)?
    guard restored.current == initial.current and restored.last_operation == activation.ACTIVATION_FELL_BACK and
      restored.failure == {generation: images[1].generation, attempts: 2} else { fail "expected rollback" }
    if disk_sha != "" {
      guard hash.sha256(bundle / "disk.img")?.hex() == disk_sha else { fail "diagnostic disk changed" }
    }
    print "PASS XFS persistence and unconfirmed rollback"
  }
}
