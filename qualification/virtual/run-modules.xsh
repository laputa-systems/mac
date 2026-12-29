use aurora
use bsp.kernel.packaging

proc stage_modules(modules: Path, root: Path) -> Result[List[Str]] {
  let deps = (modules / "modules.dep").read_lines()?
  let installed = (modules / "modules.order").read_lines()?
  for driver in ["aurora", "drm_aurora"] {
    let entries = [line for line in deps if line.fields()[0].ends_with(f"/{driver}.ko:")]
    guard entries.len() == 1 else { fail f"missing {driver} dependency record" }
    let paths = entries[0].fields()[1..]
    for file in ["appledrm.ko", "macsmc-hwmon.ko", "apple-soc-cpufreq.ko"] {
      guard file in [fp"{rel}".name() for rel in paths] else { fail f"{driver} missing {file} dependency" }
    }
    for rel in paths {
      guard rel in installed and (modules / rel).exists() else { fail f"missing {rel}" }
    }
  }
  let dest = root / "modules"
  dest.mkdir()
  var plan = []
  for name in ["appledrm", "nvme-apple", "brcmfmac", "spi-hid-apple", "snd-soc-macaudio", "apfs"] {
    let rows = [line for line in deps if line.fields()[0].ends_with(f"/{name}.ko:")]
    guard rows.len() == 1 else { fail f"expected one dependency record for {name}" }
    let paths = rows[0].replace(":", with: "").fields()
    for i in range(paths.len()) {
      let rel = paths[paths.len() - 1 - i]
      guard rel in installed else { fail f"unlisted module {rel}" }
      let file = fp"{rel}".name()
      continue when file in plan
      (modules / rel).copy(to: dest / file)
      plan = [@plan, file]
    }
  }
  for rel in ["cpufreq/apple-soc-cpufreq", "hwmon/macsmc-hwmon", "gpu/drm/asahi/aurora", "gpu/drm/aurora/drm_aurora"] {
    let driver = modules / f"kernel/drivers/{rel}.ko"
    driver.copy(to: dest / driver.name())
  }
  let signed = (dest / "apple-soc-cpufreq.ko").read_bytes()?
  (dest / "unsigned.ko").write(signed[..signed.len() - 1])
  (root / "plan").write_lines(plan)
  [s.replace(".ko", with: "").replace("-", with: "_") for s in plan]
}

proc check_loader(log: Path, apple: Bool) {
  let lines = [line.trim() for line in log.read_lines()?]
  let cluster = "cpu cpu0: apple_soc_cpufreq_init: failed to get cluster info: -2"
  let probes = [
    "Loading of unsigned module is rejected",
    "macsmc_hwmon: Unknown symbol apple_soc_cpufreq_set_thermal_owner (err -2)",
    "aurora: Unknown symbol macsmc_hwmon_fans_request (err -2)",
    "drm_aurora: Unknown symbol macsmc_hwmon_fans_request (err -2)",
  ]
  for probe in [@probes, cluster] {
    let hits = [line for line in lines if line.ends_with(f"] {probe}")]
    let want = if probe == cluster and !apple { 0 } else { 1 }
    guard hits.len() == want else { fail f"expected {want} instance(s) of {probe}, got {hits.len()}" }
    if want == 1 { print $probe }
  }
}

cli main(payload: Path, seed: Path, build = "", soc = false) {
  tempdir dir {
    let {image, modules} = aurora.bundle(dir, payload, build)?
    let dtb = p"dtb/apple/t8103-j274.dtb"
    let {donor, board, extra} = if soc and build != "" {
      let out = fp"{build}"
      let stage = image.parent()
      let reference = dir / "reference"
      let config = (reference / "config").read_text()?
      let order = (modules / "modules.order").read_text()?
      let manifest = packaging.manifest(image, stage / "module-signing-cert.der", config, order, stage, modules.name())?
      guard manifest == (out / "modules.sha256").read_text()? else { fail "module digest mismatch" }
      let base = aurora.payload_root(payload)?
      archive.extract(payload, dir / "donor", .Tar, members: [fp"{base}/Image"], strip_components: 1)
      let args = ["--source-modules", image.display(), hash.sha256(image)?.hex()]
      {donor: dir / "donor/Image", board: out / dtb, extra: args}
    } else {
      {donor: image, board: image.parent() / dtb, extra: []}
    }
    let root = dir / "root"
    aurora.stage(seed, root, p"qualification/virtual/module-init.xsh")
    let expected = stage_modules(modules, root)?
    let initrd = dir / "initrd"
    archive.create(initrd, root, [p"."], .Cpio)
    let frame = aurora.boot(dir, image, initrd, "module.sig_enforce=1 loglevel=7 panic=-1")?
    check_loader(dir / "serial", false)
    let live = json.decode(frame)?.require(List[Str])?
    guard live == expected else { fail f"unexpected modules {frame}" }
    print $frame
    if soc {
      let work = dir / "soc"
      env ({
        M0_WORK: work.display(),
        M0_RECEIPTS: f"{work}/receipts",
        M0_MODULE_INITRD: initrd.display(),
        LINUX_IMAGE: donor.display(),
        LINUX_DTB: board.display(),
      }) {
        run sh qualification/emulated/run-m0.1.sh @extra
      }
      let log = work / "m01/modules.log"
      check_loader(log, true)
      let apple = aurora.serial_report(log)?
      guard json.decode(apple)?.require(List[Str])? == expected else { fail f"unexpected SoC modules {apple}" }
      print $apple
    }
  }
}
