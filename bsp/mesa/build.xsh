##! Build the locked Aurora userspace and its private DRM test shim.
use runtime

type Lock = {entries: List[Any]}
type Named = {name: Str}
type Pin = {source_sha256: Str}
type Stats = {daemon_connected: Bool, local_hits: Int, misses: Int}

proc unpack(payload: Path, source: Path) {
  let lock = json.read(p"sources.lock")?.require(Lock)?
  let entries = [e for e in lock.entries if e.require(Named)?.name == "mesa-aurora"]
  guard entries.len() == 1 else { fail "expected one mesa-aurora pin" }
  let digest = entries[0].require(Pin)?.source_sha256
  guard hash.sha256(payload)?.hex() == digest else { fail "wrong Mesa archive" }
  archive.extract(payload, source, .Tar, strip_components: 1)
  let patches = p"qualification/emulated/patches"
  for file in [patches / "mesa-drm-shim-musl.patch", patches / "mesa-agx-scalar-channels.patch", p"bsp/mesa/resolve-shim.patch"] {
    let diff = file.resolve()?
    run patch -d $source -p1 -i $diff
  }
}

proc counters() -> Result[Int] {
  let raw = run.text kache stats --json
  let stats = json.decode(raw)?.require(Stats)?
  guard stats.daemon_connected else { fail "Mesa requires the Kache daemon" }
  stats.local_hits + stats.misses
}

proc generators(source: Path, native: Path, jobs: Int) {
  env ({CC: "kache clang", CXX: "kache clang++"}) {
    run meson setup $native $source --wrap-mode=nofallback -Dplatforms= -Dgallium-drivers=aurora -Dvulkan-drivers= -Dgbm=disabled -Degl=disabled -Dglx=disabled -Dbuild-tests=false
  }
  run ninja -C $native -j $jobs src/compiler/clc/mesa_clc src/compiler/spirv/vtn_bindgen2 src/aurora/clc/asahi_clc
}

proc machine(sdk: Path, dest: Path) {
  let cc = runtime.flags(sdk, "cc")?
  let cxx = runtime.flags(sdk, "cxx")?
  let c = cc.join("', '")
  let cpp = cxx.join("', '")
  dest.write_atomic(f"""[binaries]
c = ['kache', 'clang', '{c}']
cpp = ['kache', 'clang++', '{cpp}']
c_ld = 'lld'
cpp_ld = 'lld'
ar = 'llvm-ar'
strip = 'llvm-strip'
pkg-config = 'pkg-config'
[properties]
sys_root = '{sdk}'
pkg_config_libdir = '{sdk}/usr/lib/pkgconfig'
needs_exe_wrapper = true
[built-in options]
cpp_link_args = ['--rtlib=compiler-rt', '-resource-dir={sdk}/res', '-stdlib=libc++', '-lc++abi', '-Wl,-z,max-page-size=16384']
c_link_args = ['--rtlib=compiler-rt', '-resource-dir={sdk}/res', '-Wl,-z,max-page-size=16384']
[host_machine]
system = 'linux'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
""")
}

cli main(payload: Path, sysroot: Path, output: Path, jobs = 6) {
  guard jobs > 0 else { fail "positive job count required" }
  guard !output.exists() else { fail f"output already exists: {output}" }
  let sdk = sysroot.resolve()?
  let libc = (sdk / "usr/lib/libc.so").resolve()?
  for alias in ["libm.so", "libpthread.so"] {
    guard (sdk / "usr/lib" / alias).resolve()? == libc else { fail f"expected musl alias: {alias}" }
  }
  let _ = counters()?
  tempdir tmp {
    let source = tmp / "src"
    let native = tmp / "native"
    let build = tmp / "build"
    let cross = tmp / "cross.ini"
    unpack(payload, source)
    machine(sdk, cross)
    env ({KACHE_CC_EXTRA_ALLOWLIST_FLAGS: "-fzero-init-padding-bits=unions -flifetime-dse=1"}) {
      generators(source, native, jobs)
      let tools = [native / "src/compiler/clc", native / "src/compiler/spirv", native / "src/aurora/clc"]
      env ({PATH: [@tools, @env.PathList.PATH ?? []], CC_FOR_BUILD: "kache clang", CXX_FOR_BUILD: "kache clang++"}) {
        run meson setup $build $source --cross-file $cross --prefix=/usr --libdir=lib --wrap-mode=nofallback --buildtype=release -Doptimization=2 -Dplatforms= -Dgallium-drivers=aurora -Dvulkan-drivers= -Degl=enabled -Dgbm=enabled -Dgles2=enabled -Dgles1=disabled -Dopengl=true -Dllvm=disabled -Dglx=disabled -Dxlib-lease=disabled -Dvalgrind=disabled -Dlibunwind=disabled -Dzstd=disabled -Dexpat=disabled -Dxmlconfig=disabled -Dzlib=disabled -Dlmsensors=disabled -Dshader-cache=disabled -Dgallium-va=disabled -Dvideo-codecs= -Dtools=drm-shim -Dbuild-tests=false -Dmesa-clc=system -Dprecomp-compiler=system
        let before = counters()?
        run ninja -C $build -j $jobs
        guard counters()? > before else { fail "no Kache lookups in Mesa cross build" }
      }
    }
    runtime.package(sdk, source, build, output)
  }
}
