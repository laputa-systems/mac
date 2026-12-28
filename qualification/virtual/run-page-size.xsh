use aurora

type Report = {at_pagesz: Int, expected: Int, accepted: Bool}

proc boot(dir: Path, image: Path, initrd: Path, expected: Int) -> Result[Report] {
  let frame = aurora.boot(dir, image, initrd, f"-- {expected}")?
  let report = json.decode(frame)?.require_exact(Report)?
  print (json.encode(report)?)
  guard report.expected == expected and report.at_pagesz == 16384 else { fail "wrong guest page size or argument" }
  report
}

cli main(payload: Path, seed: Path) {
  let base = aurora.payload_root(payload)?
  tempdir dir {
    let kernel = dir / "kernel"
    archive.extract(payload, kernel, .Tar, members: [fp"{base}/Image", fp"{base}/config"], strip_components: 1)
    guard "CONFIG_ARM64_16K_PAGES=y" in (kernel / "config").read_lines()? else { fail "wrong kernel config" }
    let root = dir / "root"
    aurora.stage(seed, root, p"qualification/virtual/page-size-init.xsh")
    let initrd = dir / "initrd"
    archive.create(initrd, root, [p"."], .Cpio)
    let image = kernel / "Image"
    guard boot(dir, image, initrd, 16384)?.accepted else { fail "guest rejected 16 KiB" }
    guard !boot(dir, image, initrd, 4096)?.accepted else { fail "guest accepted 4 KiB" }
  }
}
