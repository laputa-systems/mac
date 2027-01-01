##! Exercise the pinned OxiSH packages in a network-isolated Aurora guest.
use admission
use aurora
use packages.oxish.PKGBUILD as server
use packages.oxish-client.PKGBUILD as client
use qualification.hardware.collector

cli main(image: Path, laputa: Path, archive_file: Path) {
  let held = admission.acquire()?
  guard hash.digest_file(image, "sha256")?.hex() == "93d669c88e13511bb0efd6bd68c24a88507c59fc6cb0f0d4a0f6daa0d8845e54" else { fail "wrong Aurora image" }
  tempdir work {
    let release = work / "release"
    collector.unpack(archive_file, release)
    let root = work / "root"
    aurora.stage(laputa / ".out/seed/aarch64", root, p"qualification/virtual/collector-init.xsh")?
    server.install_release(release, laputa / "packages/oxish", root)
    client.install_release(release, root)
    for name in ["dev", "tmp", "root", "home", "etc", "run"] { (root / name).mkdir() }
    fs.install(root / "xsh", root / "usr/bin/xsh", 0o755)
    fs.install(root / "xsh", root / "usr/bin/xsh-login", 0o755)
    for name in ["system/activation.xsh", "system/first_boot.xsh", "packages/upstream_pins.xsh"] {
      fs.install(laputa / name, root / name, 0o644, parents: true)
    }
    for name in ["collector.xsh", "boot_record.xsh"] {
      let path = fp"qualification/hardware/{name}"
      fs.install(path, root / path, 0o644, parents: true)
    }
    for name in ["run-j313.xsh", "j313.xsh"] {
      fs.install(fp"qualification/hardware/{name}", root / f"usr/lib/laputa/qualification/{name}", 0o644, parents: true)
    }
    fs.install(p"qualification/hardware/collector-fixture.xsh", root / "fixture", 0o644)
    (root / "init").chmod(0o755)
    let initrd = work / "initrd"
    archive.create(initrd, root, [p"."], .Cpio)
    let report = aurora.boot(work, image, initrd, "panic=1 module.sig_enforce=1 XSH_MODULE_PATH=/ HOME=/root")?
    guard report == "restricted-collector-ok" else { fail "unexpected collector result" }
    print $report
  }
}
