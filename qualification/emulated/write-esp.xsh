##! Build a private TCG disk with the canonical GPT writer and FAT utilities.
use system.image

cli main(source: Path, kernel: Path, initrd: Path, output: Path) {
  guard !output.exists() else { fail "require a new disk image" }
  let tools = fp"{e"XSH_MODULE_PATH"?}/packages/laputa-fs/files"
  tempdir scratch {
    let root = scratch / "root.ext4"
    let esp = scratch / "esp"
    image.extract_root_partition(source, root)
    esp.write(b"")
    esp.truncate(128MiB)
    run xsh $tools/mkfs.vfat.xsh -- -n LAPUTA_ESP $esp
    run xsh $tools/fat-put.xsh -- $esp $kernel EFI/BOOT/IMAGE $initrd EFI/BOOT/INITRD
    image.write_disk(root, output, esp:)
    image.verify_disk(output)
    let restored = scratch / "restored.ext4"
    image.extract_root_partition(output, restored)
    guard hash.sha256(restored)? == hash.sha256(root)? else { fail "GPT assembly changed the immutable root" }
  }
}
