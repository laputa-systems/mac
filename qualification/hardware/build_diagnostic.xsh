##! Assemble the integrated J313 diagnostic candidate from a staged experimental bundle.
use bsp.firmware.handoff
use qualification.hardware.boot_record
use qualification.hardware.j313
use system.image
use system.installed_state
type Artifacts = {image: Str, initrd: Str, uboot: Str, dtb: Str, disk: Str, boot_json: Str, runtime_tar: Str}
enum GapStatus: Str {
  Unintegrated = "experimental-candidate-not-integrated",
  Variable = "varies-per-build",
  Standalone = "standalone-runtime-only",
  Chroot = "diagnostic-chroot",
}
type Gap = {id: Str, status: GapStatus}
type Manifest = {format: Str, generation_id: Str, receipt_sha256: Str, boot_json_sha256: Str,
  artifacts: Artifacts, firmware: handoff.Binding, gaps: List[Gap]}
type Current = {id: Str}
type Activation = {current: Current}
type SeedFiles = {xsh: Str}
type Seed = {arch: Str, files: SeedFiles}

proc copy_tree(source: Path, dest: Path) {
  dest.mkdir()
  for entry in fs.walk(source, gitignore: false)? {
    let target = dest / entry.path.strip_prefix(source)?
    if entry.kind == "dir" {
      target.mkdir()
    } else if entry.kind == "file" {
      let _ = fs.copy_file(entry.path, target, overwrite: false)?
    }
  }
}

proc debugfs_dump(image: Path, guest: Str, dest: Path) {
  run debugfs -R f"dump {guest} {dest.display()}" $image
}


proc stage_modules(bundle: Path, scratch: Path) -> Result[List[Str]] {
  let tree = scratch / "modules"
  archive.extract(bundle / "modules.tar", tree, .Tar, links: .Refuse)
  let wanted = ["virtio_pci_modern_dev.ko", "virtio_pci_legacy_dev.ko", "virtio_pci.ko", "loop.ko", "overlay.ko"]
  let found = collect {
    for entry in fs.walk(tree, gitignore: false)? {
      yield entry.path when entry.kind == "file" and entry.path.name() in wanted
    }
  }
  for name in wanted {
    guard [p for p in found if p.name() == name].len() == 1 else { fail f"expected one {name} in modules.tar" }
  }
  let mods = scratch / "mods"
  mods.mkdir()
  for path in found { path.copy(to: mods / path.name()) }
  wanted
}

proc stage_state(root: Path, scratch: Path, receipt_sha256: Str) -> Result[Path] {
  let libc = scratch / "libc.so"
  let mkfs = scratch / "mkfs.xfs"
  debugfs_dump(root, "/usr/lib/libc.so", libc)
  debugfs_dump(root, "/usr/bin/mkfs.xfs", mkfs)
  libc.chmod(0o755)
  mkfs.chmod(0o755)
  let state = scratch / "state.img"
  state.write(b"")
  state.truncate(installed_state.state_minimum_bytes)
  let size = installed_state.state_minimum_bytes - installed_state.state_reserved_tail_bytes
  let uuid = f"{receipt_sha256[..8]}-{receipt_sha256[8..12]}-{receipt_sha256[12..16]}-{receipt_sha256[16..20]}-{receipt_sha256[20..32]}"
  run qemu-aarch64 -E SOURCE_DATE_EPOCH=0 $libc $mkfs -q -f -L ${installed_state.state_partition_name} -m f"uuid={uuid}" -d f"size={size}" $state
  guard installed_state.state_content(bytes.read_at(state, 0, 4096)?)? == installed_state.XfsState else { fail "expected XFS state" }
  state
}

proc stage_initrd(bundle: Path, seed: Path, receipt_sha256: Str, scratch: Path) -> Result[Path] {
  let manifest = json.read(seed / "manifest.json")?.require(Seed)?
  guard manifest.arch == "aarch64" else { fail "expected aarch64 seed" }
  let root = scratch / "initrd-root"
  root.mkdir()
  (root / "usr").mkdir()
  (root / "usr/lib").mkdir()
  (root / "usr/lib/laputa").mkdir()
  (root / "usr/lib/laputa/qualification").mkdir()
  let xsh = seed / "xsh"
  xsh.copy(to: root / "xsh")
  guard hash.digest_file(root / "xsh", "sha256")?.hex() == manifest.files.xsh else { fail "wrong seed XSH" }
  p"qualification/hardware/diagnostic-init.xsh".copy(to: root / "init")
  for name in ["run-j313.xsh", "j313.xsh"] {
    fp"qualification/hardware/{name}".copy(to: root / f"usr/lib/laputa/qualification/{name}")
  }
  (root / "xsh").chmod(0o755)
  (root / "init").chmod(0o755)
  (root / "receipt.sha256").write(receipt_sha256)
  let plan = stage_modules(bundle, scratch)?
  (root / "mods").mkdir()
  for name in plan {
    (scratch / f"mods/{name}").copy(to: root / f"mods/{name}")
  }
  (root / "plan").write_lines(plan)
  fs.set_times(root, atime_ns: 0, mtime_ns: 0)?
  for entry in fs.walk(root, gitignore: false)? {
    fs.set_times(entry.path, atime_ns: 0, mtime_ns: 0)?
  }
  let initrd = scratch / "initrd"
  archive.create(initrd, root, [p"."], .Cpio)
  initrd
}

proc stage_disk(bundle: Path, laputa: Path, root: Path, initrd: Path, receipt_sha256: Str, scratch: Path) -> Result[Path] {
  let tools = laputa / "packages/laputa-fs/files"
  let esp = scratch / "esp.img"
  esp.write(b"")
  esp.truncate(128MiB)
  run xsh $tools/mkfs.vfat.xsh -- -n LAPUTA_ESP $esp
  run xsh $tools/fat-put.xsh -- $esp $bundle/Image EFI/BOOT/IMAGE $initrd EFI/BOOT/INITRD $bundle/t8103-j313.dtb EFI/BOOT/DTB
  let state = stage_state(root, scratch, receipt_sha256)?
  let disk = scratch / "disk.img"
  image.write_disk(root, disk, esp:, state:)
  image.verify_disk(disk)?
  let restored = scratch / "restored.ext4"
  image.extract_root_partition(disk, restored)
  guard hash.digest_file(restored, "sha256")?.hex() == hash.digest_file(root, "sha256")?.hex() else {
    fail "integrated disk changed the diagnostic root"
  }
  disk
}

proc firmware_record(bundle: Path, source: Str, binding: Str, scratch: Path, stage: Path) -> Result[handoff.Binding] {
  let catalog = hash.digest_file(bundle / "firmware-manifest.json", "sha256")?.hex()
  if source == "" {
    guard binding == "" else { fail "firmware binding without a vendor archive" }
    return {catalog_sha256: catalog, status: .CatalogOnly, vendorfw_sha256: "", binding: ""}
  }
  let parsed = handoff.parse_binding(binding)?
  let archive_file = stage / "firmware.cpio"
  fp"{source}".copy(to: archive_file)
  let runtime = scratch / "fw-runtime"
  runtime.mkdir()
  let _active = handoff.stage(archive_file, binding, runtime)?
  {catalog_sha256: catalog, status: .Bound, vendorfw_sha256: parsed.sha256, binding}
}

proc verify_mesa(bundle: Path) {
  let listing = run.text tar -tf $bundle/runtime.tar
  let lines = listing.lines()
  for name in ["usr/lib/libgbm.so.1", "usr/lib/libEGL.so.1", "usr/lib/libGLESv2.so.2"] {
    guard name in lines else { fail f"runtime.tar lacks {name}" }
  }
  guard [l for l in lines if l.starts_with("usr/lib/libgallium-")].len() == 1 else { fail "runtime.tar lacks one gallium library" }
}

cli main(bundle: Path, seed: Path, laputa: Path, output: Path, firmware_source = "", firmware_binding = "") {
  assert boot_record.decode_boot("{\"image\":\"a\",\"initrd\":\"b\",\"uboot\":\"c\",\"identity\":{\"generation_sha256\":\"d\",\"receipt_sha256\":\"e\"}}")?.identity.receipt_sha256 == "e"
  assert boot_record.decode_boot("{\"image\":\"a\"}") is Err(_)
  guard !output.exists() else { fail "require fresh diagnostic output" }
  guard firmware_source == "" or firmware_binding != "" else { fail "require the trusted firmware binding" }
  tempdir scratch {
    let stage = scratch / "candidate"
    stage.mkdir()
    stage.chmod(0o700)
    for line in (bundle / "experimental.sha256").read_lines()? {
      let fields = line.split("  ")
      guard fields.len() == 2 else { fail "invalid BSP pin" }
      let source = bundle / fields[1]
      guard source.is_file() else { fail f"missing pinned {fields[1]}" }
      guard hash.digest_file(source, "sha256")?.hex() == fields[0] else { fail f"wrong {fields[1]} digest" }
      let _ = fs.copy_file(source, stage / fields[1], overwrite: false)?
    }
    copy_tree(bundle / "generations", stage / "generations")
    copy_tree(bundle / "terminal", stage / "terminal")
    copy_tree(bundle / "xtty", stage / "xtty")
    let activation = json.decode((bundle / "generations/activation.json").read_text()?)?.require(Activation)?
    let disk_source = bundle / f"generations/images/{activation.current.id}/disk"
    let diag_root = scratch / "diag-root.ext4"
    let _ = fs.copy_file(disk_source, diag_root, overwrite: false)?
    let receipt_file = scratch / "generation.json"
    debugfs_dump(diag_root, "/var/lib/laputa/generation.json", receipt_file)
    let receipt = receipt_file.read_bytes()?
    let receipt_sha256 = receipt.sha256().hex()
    let generation = j313.decode_generation(receipt)?
    verify_mesa(bundle)
    let initrd = stage_initrd(bundle, seed, receipt_sha256, scratch)?
    let disk = stage_disk(bundle, laputa, diag_root, initrd, receipt_sha256, scratch)?
    initrd.copy(to: stage / "initrd")
    disk.copy(to: stage / "disk.img")
    let firmware = firmware_record(bundle, firmware_source, firmware_binding, scratch, stage)?
    (stage / "firmware-binding.json").write(json.encode(firmware)? + "\n")
    let boot: boot_record.Boot = {image: hash.digest_file(stage / "Image", "sha256")?.hex(),
      initrd: hash.digest_file(stage / "initrd", "sha256")?.hex(),
      uboot: hash.digest_file(stage / "u-boot.bin", "sha256")?.hex(),
      identity: {generation_sha256: generation.sha256, receipt_sha256}}
    let boot_raw = json.encode(boot)?
    (stage / "boot.json").write(boot_raw)
    let boot_sha256 = hash.digest_file(stage / "boot.json", "sha256")?.hex()
    (stage / "boot.json.sha256").write(boot_sha256 + "\n")
    let manifest: Manifest = {format: "laputa-j313-diagnostic-1", generation_id: activation.current.id,
      receipt_sha256, boot_json_sha256: boot_sha256,
      artifacts: {image: boot.image, initrd: boot.initrd, uboot: boot.uboot,
        dtb: hash.digest_file(stage / "t8103-j313.dtb", "sha256")?.hex(),
        disk: hash.digest_file(stage / "disk.img", "sha256")?.hex(), boot_json: boot_sha256,
        runtime_tar: hash.digest_file(stage / "runtime.tar", "sha256")?.hex()},
      firmware, gaps: [{id: "ssh-server", status: .Unintegrated},
        {id: "state-image-timestamps", status: .Variable},
        {id: "canonical-mesa-recipe", status: .Standalone},
        {id: "pivot-root", status: .Chroot}]}
    (stage / "diag-manifest.json").write(json.encode(manifest)? + "\n")
    stage.rename(to: output, overwrite: false)
    print f"diagnostic receipt={receipt_sha256} boot={boot_sha256} initrd={boot.initrd} disk={manifest.artifacts.disk}"
  }
}
