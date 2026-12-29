# Aurora Mesa host qualification

On Alpine Linux, place the `mesa-aurora` source archive from `sources.lock`
at `.work/tmp/artifacts/mesa.tar.gz` or set `MESA_ARCHIVE` to its path.
The runner verifies the SHA-256 before unpacking a fresh tree. It rejects
the former `MESA_DIR` override because a prepared tree can contain unrecorded
changes. Use `MESA_LIBC=glibc` to omit `patches/mesa-drm-shim-musl.patch` on
glibc hosts. Both profiles apply `patches/mesa-agx-scalar-channels.patch`.

Use Python Meson, Ninja, jaq with XML support, XSH, Kache and the build dependencies for Aurora
Gallium, including Mako, packaging, libdrm, SPIRV-Tools, LLVM and the LLVM
SPIR-V translator. Mesa builds its own OpenCL compiler for libagx. Install
Clang's C++ development headers as well as its resource headers and shared
library, matching the LLVM selected by `llvm-config`. A successful Meson
configure alone does not verify these headers.

```sh
XSH=../stuff/fleet/xsh CC=clang CXX=clang++ MESON=/usr/bin/meson NINJA=/usr/bin/ninja PYTHON=/usr/bin/python3 \
    sh qualification/emulated/run-mesa.sh
```

For GCC, substitute `CC=gcc CXX=g++`. To retain both runs, set a separate
`M0_WORK` directory for each compiler.

The AGX scalar checks read `channels_m1` directly. On x86_64, this
three-bit field spans bits 38–40 of the packed operand. In GCC 15.2 at
`-O2`, dead store elimination can drop the byte containing bit 40 when
passing a local operand copy to `agx_channels`. This can make a scalar
look like a five-channel vector or vice versa. Testing the stored count
minus one against zero keeps the same meaning and avoids the extra copy
in the half-precision packer and texture fusion checks. Retire the patch
when the locked donor or supported compilers handle these checks correctly
without it. Verify both builds against the full suite first.

The runner checks the Kache daemon connection and wraps the C and C++
compilers. Set `CC` and `CXX` to unwrapped compilers if needed. The two
GCC options `-fzero-init-padding-bits=unions` and `-flifetime-dse=1` affect
code generation. The runner allows those exact spellings as cache key inputs
until Kache classifies both directly.

Ninja builds the selected targets and Meson runs their donor tests.
The runner gives each test five times its donor wall-clock limit so the
full unit suite can finish on shared hosts. A skipped or missing Meson
test fails its receipt. Any failed receipt makes the runner exit nonzero.
Inspect `mesa-build.log` and `receipts/` under `M0_WORK` (default
`.work/tmp/m0`). Raw Meson test logs include the host environment and must
stay private.

* `M0-MESA-001` runs `asahi-aurora-kick-0x3` with the no-op DRM shim preloaded.
* `M0-MESA-002` runs `agx3_compile_fail_closed`,
  `agx3_graphics_compile` and `agx3_graphics_program` directly on the host.
  These cover compute emission and rejection paths, vertex and fragment
  compilation from lowered NIR, and graphics program encoding.
* `M0-MESA-003` runs the donor's `agx_tests` GoogleTest binary without a
  filter. The runner requires 3,208 unique completed cases in
  `mesa-build/agx_tests.xml`, including `NativeFMA.ExactDyadicOracle`.
  The locked archive omits its input. `fma-cases.xsh` generates 32,844
  binary32 cases on both sides of the normal/subnormal boundary for both
  signs. It uses integer products to decide whether round-to-nearest-even
  reaches the smallest normal before flushing subnormals to signed zero.
  The SHA-256 of `fma-rte.txt` is
  `1f77252de0ef847d7984133fd75b9f7446f6e576cc564e76867f989810a79426`.

These receipts describe host builds and tests. They do not establish rendered
pixels, kernel DRM operation, shader-db coverage or Apple hardware behavior.
