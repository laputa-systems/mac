use aurora

type Report = {at_pagesz: Int, expected: Int, accepted: Bool}

proc check_report(frame: Str, expected: Int) {
  let report = json.decode(frame)?.require_exact(Report)?
  print (json.encode(report)?)
  guard report.expected == expected and report.at_pagesz == 16384 else { fail "wrong guest page size or argument" }
  guard report.accepted == (expected == report.at_pagesz) else { fail "wrong guest page size decision" }
}

cli main(payload: Path, seed: Path, soc = false) {
  let base = aurora.payload_root(payload)?
  tempdir dir {
    let kernel = dir / "kernel"
    let board = p"dtb/apple/t8103-j274.dtb"
    let extra = if soc { [fp"{base}/{board}"] } else { [] }
    archive.extract(payload, kernel, .Tar, members: [fp"{base}/Image", fp"{base}/config", @extra], strip_components: 1)
    guard "CONFIG_ARM64_16K_PAGES=y" in (kernel / "config").read_lines()? else { fail "wrong kernel config" }
    let root = dir / "root"
    aurora.stage(seed, root, p"qualification/virtual/page-size-init.xsh")
    let initrd = dir / "initrd"
    archive.create(initrd, root, [p"."], .Cpio)
    let image = kernel / "Image"
    let sizes = [16384, 4096]
    for size in sizes {
      check_report(aurora.boot(dir, image, initrd, f"-- {size}")?, size)
    }
    if soc {
      let work = dir / "soc"
      env ({
        M0_WORK: work.display(),
        M0_RECEIPTS: f"{work}/receipts",
        M0_PAGE_INITRD: initrd.display(),
        LINUX_IMAGE: image.display(),
        LINUX_DTB: (kernel / board).display(),
      }) {
        run sh qualification/emulated/run-m0.1.sh
      }
      for size in sizes {
        check_report(aurora.serial_report(work / f"m01/page-{size}.log")?, size)
      }
    }
  }
}
