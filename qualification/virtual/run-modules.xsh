use aurora
use signature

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
  (modules / "kernel/drivers/cpufreq/apple-soc-cpufreq.ko").copy(to: dest / "apple-soc-cpufreq.ko")
  (root / "plan").write_lines(plan)
  [s.replace(".ko", with: "").replace("-", with: "_") for s in plan]
}

cli main(payload: Path, seed: Path, build = "") {
  let base = aurora.payload_root(payload)?
  tempdir dir {
    let kernel = dir / "kernel"
    let root = dir / "root"
    let version = "7.4.0-aurora26"
    let modules = kernel / f"lib/modules/{version}"
    if build == "" {
      archive.extract(payload, kernel, .Tar, strip_components: 1)
    } else {
      let out = fp"{build}"
      archive.extract(out / "modules.tar", kernel, .Tar)
      (out / "Image").copy(to: kernel / "Image")
      (out / "module-signing-cert.der").copy(to: kernel / "module-signing-cert.der")
      archive.extract(payload, dir / "reference", .Tar, members: [fp"{base}/config", fp"{base}/lib/modules/{version}/modules.order"], strip_components: 1)
      guard (dir / "reference/config").read_bytes()? == (out / "config").read_bytes()? else { fail "config mismatch" }
      let order = dir / "reference" / f"lib/modules/{version}/modules.order"
      guard order.read_bytes()? == (modules / "modules.order").read_bytes()? else { fail "module inventory mismatch" }
    }
    let image = kernel / "Image"
    signature.platform(image, kernel / "module-signing-cert.der", modules)
    let digest = hash.digest_file(image, "sha256")?.hex()
    print f"Image={digest}"
    aurora.stage(seed, root, p"qualification/virtual/module-init.xsh")
    let expected = stage_modules(modules, root)?
    let initrd = dir / "initrd"
    archive.create(initrd, root, [p"."], .Cpio)
    let frame = aurora.boot(dir, image, initrd, "module.sig_enforce=1")?
    let live = json.decode(frame)?.require(List[Str])?
    guard live == expected else { fail f"unexpected modules {frame}" }
    print $frame
  }
}
