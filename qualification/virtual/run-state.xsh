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

cli main(bundle: Path, payload: Path, extracted: Path, activation_sha = "50b71b09f0aad04d5629b0a47ef4df1c4ebed8728249251f31ba26289faa8f21", disk_sha = "") {
  let lock = admission.acquire()?
  let repo = fp"{e"XSH_MODULE_PATH"?}"
  let head = run.text git --no-replace-objects -C $repo rev-parse HEAD
  guard head.trim() == "37970b47cf68811d7e141a447d254685ad140294" else { fail "wrong Laputa revision" }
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
      (stage / "state-label").write(installed_state.state_partition_name)
    } else {
      guard !(bundle / "diag-manifest.json").exists() else { fail "diagnostic bundle requires --disk-sha" }
      let libc = work / "libc.so"
      let mkfs = work / "mkfs.xfs"
      verified(extracted / "usr/lib/libc.so", libc, "570b402503893c466b1fa2a99f7f4a334f1683d9c569b543c1dd204efdaf1caf")
      verified(extracted / "usr/bin/mkfs.xfs", mkfs, "45ef34d7007a5532a0a9080eb985e1b9ac8464ab81b6d43595aff4e76350a41e")
      let size = installed_state.state_minimum_bytes - installed_state.state_reserved_tail_bytes
      volume.write(b"")
      volume.truncate(installed_state.state_minimum_bytes)
      run qemu-aarch64 $libc $mkfs -q -f -L ${installed_state.state_partition_name} -d f"size={size}" $volume
      guard installed_state.state_content(bytes.read_at(volume, 0, 4096)?)? == installed_state.XfsState else { fail "expected XFS" }
    }
    (stage / "sys").mkdir()
    verified(extracted / "usr/bin/xsh", stage / "xsh", "87a9094a91af7842b44778b131f642a8ca62c9fafe68d96fe4740231b82eee50")
    p"qualification/virtual/state-init.xsh".copy(to: stage / "init")
    let tarball = work / "laputa.tar"
    run git --no-replace-objects -C $repo archive 37970b47cf68811d7e141a447d254685ad140294 system/activation.xsh system/installed_state.xsh system/kept_files.xsh system/saved_files.xsh system/first_boot.xsh installer/state_seed.xsh installer/phase.xsh installer/desktop_account.xsh installer/time_zone.xsh > $tarball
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
    let maintained = initial.current
    let previous = initial.fallback
    guard maintained != previous else { fail "expected a retained previous generation" }
    (records / "activation.json").remove()
    activation.activation_install(records, previous, initial.admission_policy)
    activation.activation_stage(records, maintained)
    var prior = ""
    let order = [maintained, maintained, previous, previous]
    for step in range(order.len()) {
      let item = order[step]
      let launch = activation.activation_select_image(records)?
      guard launch.image.id == item.id and item.kernel == kernel else { fail "wrong boot selection" }
      let dir = work / f"boot-{step}"
      dir.mkdir()
      let initrd = dir / "initrd"
      (stage / "receipt").write(item.root_digest)
      (stage / "prior").write(prior)
      archive.create(initrd, stage, [p"."], .Cpio)
      let drives = [
        "-drive", f"file={launch.image.disk_file},if=none,id=rootfs,format=raw,readonly=on", "-device", "virtio-blk-pci,drive=rootfs",
        "-drive", f"file={volume},if=none,id=state,format=raw", "-device", "virtio-blk-pci,drive=state",
      ]
      let report = aurora.boot(dir, image, initrd, "panic=1 module.sig_enforce=1 XSH_MODULE_PATH=/", drives:)?
      guard report == item.root_digest else { fail "wrong guest receipt" }
      print f"serial={launch.boot_serial} mounted={launch.image.id} receipt={report}"
      prior += report
    }
    let restored = activation.activation_status(records)?
    guard restored.current == previous and restored.pending == null and
      restored.last_operation == activation.ACTIVATION_FELL_BACK and
      restored.failure == {generation: maintained, attempts: 2} else { fail "expected rollback" }
    if disk_sha != "" {
      guard hash.sha256(bundle / "disk.img")?.hex() == disk_sha else { fail "diagnostic disk changed" }
    }
    print "PASS XFS persistence and unconfirmed upgrade rollback"
  }
}
