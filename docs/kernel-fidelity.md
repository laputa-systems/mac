# Aurora ARM64 kernel qualification

`BSP_FULL_KERNEL=1` runs the M2-BSP-004 build gate. The default DTB-only
path compares J274 and J313 with the locked distribution for M2-BSP-003.
It gives no kernel configuration, module or boot credit. The previous
`CONFIG_RUST=n` Image lacks the Rust AGX driver and cannot qualify.
`BSP_KERNEL_RUST=0` fails before the build.

## Reproduce the full build

Use an isolated Linux x86-64 build environment with a fresh source directory.
The pinned [Aurora cross-build workflow](https://github.com/aurora-silicon/linux/blob/19fb5b8d384197fb79d5b9ac36ca65694627e953/.github/workflows/kernel-xbuild.yml)
supplies the LLVM archive and build prerequisites. The
[distribution workflow](https://github.com/aurora-silicon/linux/blob/19fb5b8d384197fb79d5b9ac36ca65694627e953/.github/workflows/kernel-dist.yml)
pins the release tools. Use upstream LLVM 22.1.6 Linux-X64, including its
Clang headers, LLD, LLVM utilities and libclang, from the same prefix.
The archive SHA-256 is
`c5ac8ef89ca39d30cb32e9b83772f995dd891c685ebc188d593c943a64d5f8b5`.
On Debian Bookworm install the workflow's build dependencies including
`gcc-aarch64-linux-gnu` and `libc6-dev-arm64-cross` for the
`CONFIG_CC_CAN_LINK` probe. Use pahole v1.31 with its libbpf submodule.
Set `LLVM_ROOT` and `PAHOLE_ROOT` to their installation prefixes and
`XSH` to the pinned Stuff runner (XSH `09482c73153eccec520994b47082c0489a7b83e7`).

```sh
export PATH="$LLVM_ROOT/bin:$PAHOLE_ROOT/bin:$HOME/.cargo/bin:$PATH"
export LIBCLANG_PATH="$LLVM_ROOT/lib"
export LD_LIBRARY_PATH="$PAHOLE_ROOT/lib:$LLVM_ROOT/lib"
export RUSTUP_TOOLCHAIN=1.97.1
rustup toolchain install 1.97.1 --profile minimal -c rust-src
cargo install --locked bindgen-cli --version 0.73.2
export BSP_FULL_KERNEL=1 JOBS=16
sh bsp/kernel/build.sh
```

Set `ARTIFACTS`, `SRC_ROOT` and `OUT` for separate caches and output.
The source directory is a trusted, disposable Kbuild tree. Keep it private
to the run because it contains Kbuild's generated signing key. The
distribution's APFS source revision comes from `apfs.commit`, checked
against the kernel's `.github/kernel-dist/apfs.json` along with the
source archive digest. Cargo builds its freestanding Rust component
for `aarch64-unknown-none-softfloat`. Kbuild uses the pinned stable
rustc directly and APFS uses its bootstrap flags. Forge's nightly
backend does not qualify for this release toolchain.

## Evidence and limits

The XSH gate compares the actual tools with the payload's `toolchain`
and probes libclang through bindgen. The release uses stock bindgen
0.73.2. Kbuild warns that it can lose alignment on empty records. This
specific payload enables `CONFIG_SCHEDSTATS`, and the pinned kernel
declares `sched_statistics` opaque. Keep the generated layout assertions
enabled. A changed config or toolchain needs separate qualification.
See [Aurora's layout notes](https://github.com/aurora-silicon/linux/blob/19fb5b8d384197fb79d5b9ac36ca65694627e953/Documentation/rust/bindgen-layout-checks.rst).

The resolved and embedded configurations must match the locked config
byte for byte, including Rust, ARM64 16 KiB pages and platform drivers.
The installed module order must match the payload, including AGX
(`kernel/drivers/gpu/drm/asahi/aurora.ko`), DCP (`appledrm.ko`), NVMe,
Wi-Fi, input, audio and `extra/apfs.ko`. Every module is checked for an
AArch64 relocatable ELF header, name, release and appended signature
marker. The public certificate must be embedded in the Image. These
checks alone do not authenticate individual module signatures.

The output contains `Image`, `config`, `toolchain`, `modules.tar`,
`modules.sha256`, the public `module-signing-cert.der` and Apple DTBs.
Extract the tar and run
`sha256sum -c /absolute/path/to/modules.sha256` from its
`lib/modules/7.4.0-aurora26` directory. Run `sh qualification/bsp/run-m2-bsp.sh`
with the same environment to record hashes and the kernel log.
Run `xsht test` from `bsp/kernel` for negative controls. This is a
cross-build check. Native loading, GPU execution and binary reproducibility
require separate evidence.
