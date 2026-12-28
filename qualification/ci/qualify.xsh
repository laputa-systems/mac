use hosted

type Stats = {eligible: Int}

proc emulated(tmp: Path, arch: Str, jobs: Str) {
  let archive_file = tmp / "qemu.tar.gz"
  let tree = tmp / "qemu"
  hosted.emulator_source(archive_file)
  archive.extract(archive_file, tree, .Tar, strip_components: 1)
  cd (tree) {
    run ./configure --python=/usr/bin/python3 --target-list=aarch64-softmmu --without-default-features --enable-tcg --enable-fdt=internal --disable-werror --disable-docs
    run ninja -C build -j $jobs qemu-system-aarch64
  }
  let qemu = tree / "build/qemu-system-aarch64"
  let sha = hosted.digest(qemu)?
  env ({QEMU_SPTM: qemu.display()}) {
    run sh qualification/emulated/run-m0.sh
    hosted.emulated(tmp, arch, sha)
    let reference = hosted.distribution(tmp, true)?
    env ({LINUX_IMAGE: f"{reference}/Image", LINUX_DTB: f"{reference}/dtb/apple/t8103-j274.dtb"}) {
      run sh qualification/emulated/run-m0.1.sh
    }
    hosted.linux_boot(tmp, arch, sha, reference)?
  }
}

proc eligible() -> Result[Int] {
  let stats = run.text kache stats --json
  json.decode(stats)?.require(Stats)?.eligible
}

proc bsp(tmp: Path, arch: Str) {
  let toolchain = e"RUSTUP_TOOLCHAIN"?
  run rustup toolchain install $toolchain --profile minimal --target aarch64-unknown-none-softfloat
  let before = eligible()?
  run sh qualification/bsp/run-m2-bsp.sh
  let result = hosted.bsp(tmp, arch)
  if result is Err(_) {
    for log in ["aura", "uboot", "kernel"] {
      let file = tmp / f"m2-bsp/{log}.log"
      if file.exists() { run tail -n 50 $file }
    }
  }
  result?
  let after = eligible()?
  print f"Kache eligible compilations {before} -> {after}"
  guard after > before else { fail "no eligible Kache compilations during BSP build" }
}

let tmp = fs.cwd()? / ".work/tmp"
(tmp / "artifacts").mkdir()
let machine = run.text uname -m
let arch = machine.trim()
let jobs = f"{cpu.count()}"
let search = e"PATH"?
env ({TMPDIR: tmp.display(), PATH: f"/usr/lib/llvm-18/bin:{search}", JOBS: jobs}) {
  match e"SUITE"? {
    "emulated" => emulated(tmp, arch, jobs)
    "bsp" => bsp(tmp, arch)
    else => { eprint "expected emulated or bsp"; exit 2 }
  }
}
