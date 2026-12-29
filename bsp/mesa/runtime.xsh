##! Prepare ARM64 Clang arguments for Mesa and the out-of-tree probes.

const dt_needed = 1
const dt_rpath = 15
const dt_runpath = 29

## Expand SDK flags before invoking Kache so all options affect its keys.
export proc flags(sdk: Path, compiler: Str) -> Result[List[Str], Error] {
  let extra = (sdk / f"{compiler}.cfg").read_lines()?
  let args = [@extra, "--target=aarch64-linux-musl", f"--sysroot={sdk}"]
  for arg in args {
    guard !("'" in arg) else { fail "single quotes in SDK flags cannot be encoded in a Meson machine file" }
  }
  args
}

enum Format: Str { Arm64 = "elf64-littleaarch64" }
enum HeaderKind: Str {
  Load = "PT_LOAD", Dynamic = "PT_DYNAMIC", Note = "PT_NOTE", Table = "PT_PHDR", Tls = "PT_TLS",
  Frame = "PT_GNU_EH_FRAME", Relro = "PT_GNU_RELRO", Stack = "PT_GNU_STACK",
}
type Kind = {Name: HeaderKind}
type Segment = {Type: Kind, Offset: UInt, VirtualAddress: UInt, Alignment: UInt}
type Header = {ProgramHeader: Segment}
type Summary = {Format: Format, LoadName: Str}
type Tag = {Tag: UInt}
type Needed = {Library: Str}
type Readelf = {
  FileSummary: Summary,
  ProgramHeaders: List[Header],
  DynamicSection: List[Any],
}
type Arm64Library = {soname: Str, loads: List[Segment], needed: List[Str]}

pure decode_library(raw: Str) -> Result[Arm64Library, Error] {
  let files = json.decode(raw)?.require(List[Readelf])?
  guard files.len() == 1 else { fail "expected one ARM64 ELF file" }
  let elf = files[0]
  let loads = [h.ProgramHeader for h in elf.ProgramHeaders if h.ProgramHeader.Type.Name == .Load]
  let needed = collect {
    for field in elf.DynamicSection {
      let tag = field.require(Tag)?.Tag
      guard tag != dt_rpath and tag != dt_runpath else { fail "embedded ELF search path" }
      yield field.require(Needed)?.Library when tag == dt_needed
    }
  }
  Ok({soname: elf.FileSummary.LoadName, loads, needed})
}

## Reject wrong-machine libraries, nonportable load paths and 4 KiB-only segments.
export pure verify(raw: Str, lib: Str, allowed: List[Str]) -> Result[Unit, Error] {
  let elf = decode_library(raw)?
  guard elf.soname == lib else { fail f"wrong ARM64 library for {lib}" }
  guard !elf.loads.is_empty() else { fail f"no loadable segments in {lib}" }
  for load in elf.loads {
    guard load.Alignment >= 16384 and load.Alignment % 16384 == 0 and load.Offset % 16384 == load.VirtualAddress % 16384 else { fail f"{lib} requires smaller pages" }
  }
  for soname in elf.needed {
    guard soname in allowed else { fail f"{lib} requires unexpected {soname}" }
  }
  Ok(())
}

proc exercise(sdk: Path, source: Path, stage: Path, test: Path) {
  let cc = flags(sdk, "cc")?
  let inc = source / "include"
  let probe = source / "src/gallium/drivers/aurora/tests/test-agx-egl-priority.c"
  let libs = stage / "usr/lib"
  let app = test / "priority"
  let gbm = test / "gbm"
  let args = [@cc, "--rtlib=compiler-rt", f"-resource-dir={sdk}/res", "-fuse-ld=lld", "-I", inc.display()]
  run kache clang @args $probe -o $app
  let headers = source / "src/gbm/main"
  run kache clang @args -I $headers bsp/mesa/gbm-test.c -o $gbm -L $libs -l:libGLESv2.so.2 -l:libgbm.so.1 -l:libEGL.so.1
  let loader = sdk / "usr/lib/libc.so"
  let drm = (sdk / "usr/lib/libdrm.so.2").resolve()?
  let sandbox = [
    "--unshare-all", "--die-with-parent", "--clearenv", "--dev", "/dev", "--proc", "/proc", "--tmpfs", "/tmp",
    "--ro-bind", "/usr/bin/qemu-aarch64", "/qemu",
    "--ro-bind", loader.display(), "/sdk/libc.so", "--ro-bind", drm.display(), "/sdk/libdrm.so.2",
    "--ro-bind", libs.display(), "/usr/lib", "--ro-bind", test.display(), "/test", "--chdir", "/",
    "/qemu", "-E", "ASAHI_SHIM_CHIP=g13g",
  ]
  let launch = ["/sdk/libc.so", "--library-path", "/usr/lib:/sdk", "--preload", "/test/shim.so"]
  run --timeout=90s bwrap @sandbox @launch /test/gbm
  for options in [[], ["-E", "ASAHI_SHIM_HIGH_PRIORITY=deny"]] {
    run --timeout=90s bwrap @sandbox @options @launch /test/priority
  }
}

## Package the four runtime SONAMEs and the GBM backend after exercising them.
export proc package(sdk: Path, source: Path, build: Path, output: Path) {
  tempdir tmp {
    let stage = tmp / "stage"
    let test = tmp / "test"
    let installed = tmp / "install"
    let libs = stage / "usr/lib"
    (libs / "gbm").mkdir()
    test.mkdir()
    run meson install -C $build --no-rebuild --strip --destdir $installed
    let version = (source / "VERSION").read_text()?.trim()
    let names = [f"libgallium-{version}.so", "libgbm.so.1", "libEGL.so.1", "libGLESv2.so.2"]
    for name in [@names, "gbm/dri_gbm.so"] {
      let lib = libs / name
      (installed / "usr/lib" / name).resolve()?.copy(to: lib)
      let raw = run.text llvm-readelf --elf-output-style=JSON -l -d $lib
      verify(raw, lib.name(), [@names, "libc.so", "libm.so", "libpthread.so", "libdrm.so.2"])
    }
    (installed / "usr/lib/libasahi_noop_drm_shim.so").copy(to: test / "shim.so")
    exercise(sdk, source, stage, test)
    let notices = stage / "usr/share/licenses/mesa-aurora"
    notices.mkdir()
    (source / "docs/license.rst").copy(to: notices / "license.rst")
    for file in fs.walk(source / "licenses", gitignore: false)? {
      let dest = notices / "licenses" / file.path.strip_prefix(source / "licenses")?
      if file.kind == "file" {
        dest.parent().mkdir()
        file.path.copy(to: dest)
      }
    }
    for entry in fs.walk(stage, gitignore: false)? {
      entry.path.chmod(if entry.kind == "dir" { 0o755 } else { 0o644 }, follow_symlinks: false)
    }
    archive.create(output, stage, [p"usr"], .Tar)
    print f"mesa={hash.sha256(output)?.hex()}"
  }
}
