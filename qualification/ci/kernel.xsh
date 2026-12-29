##! Linux x86-64 cross-build support for the Aurora release kernel.
use hosted

const llvm_version = "22.1.6"
const llvm_sha256 = "c5ac8ef89ca39d30cb32e9b83772f995dd891c685ebc188d593c943a64d5f8b5"
const pahole_commit = "1f2805b6eef104df3125143c949b391f6122e5b9"
const libbpf_commit = "374f7807e197ff35b5c234478e89fddd03e6d0ef"

proc llvm(root: Path) {
  let file = root / "llvm.tar.xz"
  let url = f"https://github.com/llvm/llvm-project/releases/download/llvmorg-{llvm_version}/LLVM-{llvm_version}-Linux-X64.tar.xz"
  let _ = net.download({url, dest: file, timeout: 900s, redirects: 10, fail_status: true})?
  hosted.verify(file, llvm_sha256)
  let prefix = root / "llvm"
  prefix.mkdir()
  let members = ["*/bin/clang", "*/bin/clang++", "*/bin/clang-[0-9]*", "*/bin/ld.lld", "*/bin/lld",
    "*/bin/llvm-ar", "*/bin/llvm-config", "*/bin/llvm-link", "*/bin/llvm-nm", "*/bin/llvm-objcopy",
    "*/bin/llvm-objdump", "*/bin/llvm-readelf", "*/bin/llvm-readobj", "*/bin/llvm-strip",
    "*/lib/libclang.so*", "*/lib/clang/*"]
  run tar -xJf $file -C $prefix --strip-components=1 --wildcards @members
  file.remove()
}

proc pahole(root: Path, jobs: Str) {
  let source = root / "pahole-src"
  run git clone --depth 1 --branch v1.31 https://git.kernel.org/pub/scm/devel/pahole/pahole.git $source
  let commit = run.text git -C $source rev-parse HEAD
  guard commit.trim() == pahole_commit else { fail "pahole v1.31 revision changed" }
  run git -C $source submodule update --init --depth 1 lib/bpf
  let bpf = run.text git -C $source/lib/bpf rev-parse HEAD
  guard bpf.trim() == libbpf_commit else { fail "wrong pahole libbpf revision" }
  run cmake -S $source -B $source/build -DCMAKE_INSTALL_PREFIX=$root/pahole -D__LIB=lib -DCMAKE_BUILD_TYPE=Release
  run cmake --build $source/build --parallel $jobs --target install
}

## Install the release tools without changing the runner default toolchain.
export proc install(root: Path, jobs: Str) -> Result[Unit, Error] {
  let rust = e"RUSTUP_TOOLCHAIN"?
  run rustup toolchain install $rust --profile minimal -c rust-src --target aarch64-unknown-none-softfloat
  llvm(root)
  pahole(root, jobs)
  env ({LIBCLANG_PATH: f"{root}/llvm/lib"}) {
    run cargo install --locked --root $root/bindgen --jobs $jobs bindgen-cli --version 0.73.2
  }
}

## Select a volume with room for debug objects and the installed module tree.
export pure select_workspace(work: Path, available: Int, mounted: Int) -> Result[Path, Error] {
  let required = 17GiB
  return Ok(work) when available >= required
  return Ok(p"/mnt") when mounted >= required
  fail f"kernel needs {required} bytes free after tool setup, workspace has {available} and /mnt has {mounted}"
}

proc capacity(dir: Path) -> Result[Int] {
  let stat = fs.statvfs(dir)?
  return Ok(0) when stat.noexec or stat.readonly
  stat.blocks_available * stat.fragment_size
}

## Reopen the emitted bundle and reject a different canonical encoding of the same modules.
export proc check(archive_file: Path, out: Path) -> Result[Unit, Error] {
  let xsh = e"XSH"?
  tempdir fresh {
    let repacked = fresh / "modules.tar"
    run $xsh bsp/kernel/bundle.xsh -- $archive_file --build $out --output $repacked
    run cmp $out/modules.tar $repacked
  }
  for name in ["Image", "config", "toolchain", "modules.tar", "modules.sha256", "module-signing-cert.der",
               "dtb/apple/t8103-j274.dtb", "dtb/apple/t8103-j313.dtb"] {
    print f"{hosted.digest(out / name)?}  {name}"
  }
}

proc build(tools: Path, parent: Path, jobs: Str) {
  let scratch = fs.tempdir_in(parent)?
  let work = scratch.host_path()?
  let search = e"PATH"?
  let out = work / "kernel"
  let artifacts = work / "artifacts"
  env ({
    PATH: f"{tools}/llvm/bin:{tools}/pahole/bin:{tools}/bindgen/bin:{search}",
    LD_LIBRARY_PATH: f"{tools}/pahole/lib:{tools}/llvm/lib",
    LIBCLANG_PATH: f"{tools}/llvm/lib", TMPDIR: work.display(),
    BSP_FULL_KERNEL: "1", JOBS: jobs, OUT: out.display(),
    SRC_ROOT: f"{work}/src", ARTIFACTS: artifacts.display(),
  }) {
    run sh bsp/kernel/build.sh
    check(artifacts / "kernel-dist.tar.xz", out)
    print f"M2-BSP-004 pass_build, {work.du()?} bytes in build directory"
  }
}

## Use the runner's temporary disk when the workspace volume is too small.
export proc qualify(tmp: Path) -> Result[Unit, Error] {
  let jobs = f"{cpu.count()}"
  let tools = fs.tempdir_in(tmp)?
  let prefix = tools.host_path()?
  install(prefix, jobs)
  let available = capacity(tmp)?
  let mounted = if p"/mnt".exists() { capacity(p"/mnt")? } else { 0 }
  print f"Free bytes after tool setup: workspace={available} /mnt={mounted}"
  let parent = select_workspace(tmp, available, mounted)?
  if parent == tmp {
    build(prefix, tmp, jobs)
  } else {
    let created = run.text sudo mktemp -d /mnt/aurora.XXXXXXXX
    let scratch = fp"{created.trim()}"
    defer { run sudo rmdir $scratch }
    let owner = run.text id -u
    let uid = owner.trim()
    run sudo chown $uid $scratch
    build(prefix, scratch, jobs)
  }
}
