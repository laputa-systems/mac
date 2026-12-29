# Aurora Mesa ARM64 runtime qualification

Run from the repository root on x86_64 Linux. The output is a standalone
musl runtime tar for qualification. Keep it separate from the canonical
Laputa generation. Its library names overlap Laputa's existing Mesa package.

```sh
mkdir -p .work/tmp
export TMPDIR="$PWD/.work/tmp"
xsh bsp/mesa/build.xsh -- .work/tmp/artifacts/mesa.tar.gz "$SDK" .work/tmp/mesa.tar --jobs 6
(cd bsp/mesa && xsht test)
```

Use a new output path. The builder checks the archive against the single
`mesa-aurora` source hash in `sources.lock`, applies the two
[host qualification patches](../../qualification/emulated/mesa.md) and
applies `resolve-shim.patch` for the private test shim. The musl loader can
call interposed functions while holding its write lock during `dlopen`.
Repeated `dlsym` calls from those wrappers can then wait on the same lock.
The patch resolves the real functions once at startup and retains the
guarded lookup for calls before the constructor runs.

## Build inputs

Use the [host build dependencies](../../qualification/emulated/mesa.md)
with Python Meson, Ninja, Clang, LLD, llvm-ar, llvm-strip and llvm-readelf
on PATH. Start the Kache daemon before building. The runner builds
`mesa_clc`, `vtn_bindgen2` and `asahi_clc` from the same source tree for
the host. It uses those programs for the cross build. The execution checks
need Bubblewrap with user namespaces and static `/usr/bin/qemu-aarch64`.

Set `SDK` to a trusted AArch64 musl sysroot. Provisioning this directory is
external to the builder. The archive lock covers Mesa only. The SDK needs

- Target musl headers, Linux UAPI headers, startup objects, shared
  `usr/lib/libc.so` and its `libm.so` and `libpthread.so` symlinks. Retain
  the shared aliases when staging a Laputa SDK. With only static aliases,
  the linker can embed a second copy of musl in the driver.
- Target libdrm with headers, `usr/lib/pkgconfig/libdrm.pc` and both
  development and runtime library names.
- PIC static libc++, libc++abi and libunwind with matching C++ headers.
  Provide compiler-rt startup objects in the target library search path
  and Clang resources at `res`, including
  `res/lib/aarch64-unknown-linux-musl/libclang_rt.builtins.a`.
- `cc.cfg` and `cxx.cfg` at the sysroot root. Each is a complete list of
  extra compile arguments for that language, one literal argument per
  line. For a self-contained SDK with default include paths these may be
  empty. For external headers use joined flags like
  `-isystem/absolute/path/to/headers` and the corresponding libc++ ABI
  defines. The builder expands these lists before Kache, sets the target
  and sysroot, and supplies LLD and compiler-rt at link time.

## Coverage

The builder checks each library's AArch64 ELF format, SONAME, dependency
list, absence of embedded search paths and compatibility of load segments
with 16 KiB pages. Inside a private device namespace QEMU loads the staged
libraries with the SDK's musl and libdrm and the donor's G13G no-op shim.
The GBM probe checks XRGB8888 rendering capability, rejects simultaneous
cursor and rendering use, creates a surfaceless GLES context through GBM
and checks the synthetic renderer. The donor EGL probe checks both high
priority and the downgrade when the shim denies high priority.

On success the tar contains four libraries under their runtime SONAMEs
(Gallium, GBM, EGL and GLESv2), `usr/lib/gbm/dri_gbm.so` and the donor's
license documentation. The test shim stays private. The archive excludes
Wayland, Vulkan, X11, build headers and dependency libraries. This check
does not cover kernel DRM, rendered pixels, DMA-BUF transfer, a 16 KiB
guest boot, or use on Apple hardware. Wayland needs a matching target SDK
and wayland-protocols 1.50 or newer. Package integration, dependency
provenance and redistribution review remain separate.
