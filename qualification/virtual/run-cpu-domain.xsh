use aurora
use bsp.kernel.packaging
use qualification.emulated.darwin

proc stage_agx(modules: Path, root: Path) -> Result[List[Str]] {
  let deps = (modules / "modules.dep").read_lines()?
  let installed = (modules / "modules.order").read_lines()?
  let dest = root / "modules"
  dest.mkdir()
  var plan = []
  for name in ["aurora", "drm_aurora"] {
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
  for file in ["apple-soc-cpufreq.ko", "macsmc-hwmon.ko", "appledrm.ko"] {
    guard file in plan else { fail f"missing AGX dependency {file}" }
  }
  (root / "plan").write_lines([file for file in plan if file != "apple-soc-cpufreq.ko"])
  [file.replace(".ko", with: "").replace("-", with: "_") for file in plan]
}

enum Mode: Str { Domain = "domain", NoDomain = "no-domain", NoOpp = "no-opp" }
type Report = {mode: Mode, live: List[Str], khz: List[Int], cooling: List[Int]}

proc check_boot(log: Path, mode: Mode, modules: List[Str]) {
  let frame = aurora.serial_report(log)?
  let report = json.decode(frame)?.require_exact(Report)?
  guard report.mode == mode else { fail f"wrong CPU domain case {frame}" }
  let lines = log.read_lines()?
  let failures = [line.trim() for line in lines if "apple_soc_cpufreq_init: failed" in line]
  if mode == .Domain {
    guard failures.is_empty() else { fail failures.join("\n") }
    guard report.live.len() == modules.len() and set.from(report.live) == set.from(modules) else { fail f"wrong live modules {frame}" }
    guard report.khz == [600000, 972000, 1332000, 1704000, 2064000] else { fail f"wrong CPU0 readbacks {frame}" }
    guard report.cooling == [1332000, 600000, 2064000] else { fail f"wrong cooling limits {frame}" }
  } else {
    let reason = if mode == .NoDomain { "get cluster info: -2" } else { "add OPP table: -19" }
    guard failures.len() == 1 and failures[0].ends_with(f"cpu cpu0: apple_soc_cpufreq_init: failed to {reason}") else { fail f"wrong {mode} diagnostic: {failures.join(", ")}" }
    guard report.live.is_empty() and report.khz.is_empty() and report.cooling.is_empty() else { fail f"unexpected CPU policy {frame}" }
    print (failures[0])
  }
  print $frame
}

cli main(payload: Path, seed: Path, build = "") {
  tempdir dir {
    let {image, modules} = aurora.bundle(dir, payload, build)?
    let stage = image.parent()
    let {donor, extra} = if build != "" {
      let config = (dir / "reference/config").read_text()?
      let order = (modules / "modules.order").read_text()?
      let manifest = packaging.manifest(image, stage / "module-signing-cert.der", config, order, stage, modules.name())?
      guard manifest == fp"{build}/modules.sha256".read_text()? else { fail "module digest mismatch" }
      let base = aurora.payload_root(payload)?
      archive.extract(payload, dir / "donor", .Tar, members: [fp"{base}/Image"], strip_components: 1)
      let args = ["--source-modules", hash.sha256(image)?.hex()]
      {donor: dir / "donor/Image", extra: args}
    } else {
      {donor: image, extra: []}
    }
    let board = if build == "" { stage } else { fp"{build}" }
    let root = dir / "root"
    aurora.stage(seed, root, p"qualification/virtual/cpu-domain-init.xsh")
    let expected = stage_agx(modules, root)?
    let initrd = dir / "initrd"
    archive.create(initrd, root, [p"."], .Cpio)
    let work = dir / "soc"
    let qemu = fp"{e"QEMU_SPTM"?}"
    let dtb = board / "dtb/apple/t8103-j274.dtb"
    env ({
      M0_WORK: work.display(),
      M0_RECEIPTS: f"{work}/receipts",
      LINUX_IMAGE: donor.display(),
      LINUX_DTB: dtb.display(),
    }) {
      run sh qualification/emulated/run-m0.1.sh
    }
    let flat = dir / "entry"
    let entry = run.text python3 qualification/emulated/tools/extract_flat.py $work/m01/trampoline.bin $flat
    let offset = entry.trim()
    let start = run.text python3 qualification/emulated/tools/image_entry.py $image
    let pc = start.trim()
    let packed = dir / "initrd.xz"
    run xz -T1 -6 --check=crc32 -c $initrd > $packed
    let size = packed.metadata()?.size
    for mode in [NoDomain, NoOpp, Domain] {
      let flags = match mode {
        NoDomain => []
        NoOpp => ["--cpu-domain-no-opp"]
        Domain => ["--cpu-domain"]
      }
      let args = f"console=ttySAC0,115200n8 earlycon loglevel=7 module.sig_enforce=1 m02={mode}"
      let tree = dir / "guest.dtb"
      let blob = dir / "blob"
      let kc = dir / "bootkc"
      run python3 qualification/emulated/tools/fdt_edit.py $dtb $tree $args 0x809000000 $size @flags
      run python3 qualification/emulated/tools/pack_trampoline.py $image $tree $packed 0x800000000 0x808000000 0x809000000 $pc $blob @extra
      run python3 qualification/emulated/tools/make_macho_trampoline.py $flat $offset $blob $kc
      let log = work / f"{mode}.log"
      let machine = darwin.Machine(qemu:, kc:, adt: work / "m01/linux.adt", tc: work / "tc.bin", ramdisk: work / "ramdisk.bin")
      darwin.boot(machine, .Direct, log)
      check_boot(log, mode, expected)
    }
  }
}
