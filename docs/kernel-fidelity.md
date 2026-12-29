# Aurora ARM64 kernel qualification

`BSP_FULL_KERNEL=1` runs the M2-BSP-004 build gate. The default DTB-only
path compares J274 and J313 with the locked distribution for M2-BSP-003.
It gives no kernel configuration, module or boot credit. The previous
`CONFIG_RUST=n` Image lacks the Rust AGX driver and cannot qualify.
`BSP_KERNEL_RUST=0` fails before the build.

## Run the manual hosted check

Select **Aurora full kernel** under GitHub Actions and run it on a
trusted revision. [The workflow](../.github/workflows/full-kernel.yml)
is manual only. It runs on the standard Ubuntu 24.04 amd64 runner.
The push and pull request jobs still build the bootloaders and Apple
DTBs on both host architectures.

The full job uses the release tools below and verifies pahole commit
`1f2805b6eef104df3125143c949b391f6122e5b9` and its libbpf submodule
`374f7807e197ff35b5c234478e89fddd03e6d0ef`. It runs
`bsp/kernel/build.sh` with `BSP_FULL_KERNEL=1` in a fresh directory.
The job reopens the packaged modules with `bsp/kernel/bundle.xsh`,
checks the complete inventory and manifest against the locked payload
and built files, and verifies each CMS signature against the public
certificate in the Image. It then rebuilds the archive and requires a
byte-for-byte match. The log records artifact hashes. The build directory
and its private signing key stay on the ephemeral runner.
The workflow neither publishes artifacts nor populates a shared cache.

[GitHub's standard public Linux runner](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)
has four CPUs, 16 GB of RAM and 14 GB of advertised storage, with a
[six-hour job limit](https://docs.github.com/en/actions/reference/limits).
The local Ubuntu 24.04 test used 16.0 GiB for the source tree, debug
objects, downloaded inputs and output. Rechecking the archive needs
another 0.5 GiB for the extracted modules and second archive. After tool
installation the job requires 17 GiB free on one executable, writable
volume. It tries the workspace first, then a private directory on `/mnt`.
If both are too small the job fails before compilation. Use the local
build below on a larger filesystem.
The job does not remove runner software or disable debug information.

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
Use OpenSSL 3 with CMS support. Set `LLVM_ROOT` and `PAHOLE_ROOT` to their installation prefixes and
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
AArch64 relocatable ELF header, name and release. The packager verifies
every detached CMS signature with OpenSSL using the public certificate
embedded in that Image. A missing module, an unlisted driver, a link
or a signature failure stops packaging before it publishes a new tar.

The output contains `Image`, `config`, `toolchain`, `modules.tar`,
`modules.sha256`, the public `module-signing-cert.der` and Apple DTBs.
Extract the tar and run
`sha256sum -c /absolute/path/to/modules.sha256` from its
`lib/modules/7.4.0-aurora26` directory. Run `sh qualification/bsp/run-m2-bsp.sh`
with the same environment to record hashes and the kernel log.
Run `xsht test` from `bsp/kernel` for negative controls. This is a
cross-build check. Native loading, GPU execution and binary reproducibility
require separate evidence.

## Verify and repack signed modules

Run these checks from the checkout root. The donor check verifies the
archive hash in `sources.lock`. The local check compares the resolved
and embedded configuration and the installed module order to the donor.
It recomputes `modules.sha256` after verifying every module. The optional
`--output` writes a new modules archive to a fresh path.

```sh
export XSH_MODULE_PATH=$PWD
payload=.work/tmp/artifacts/kernel-dist.tar.xz
out=.work/tmp/m2-bsp/kernel
scratch=$(mktemp -d .work/tmp/repack.XXXXXXXX)
"$XSH" bsp/kernel/bundle.xsh -- "$payload"
"$XSH" bsp/kernel/bundle.xsh -- "$payload" --build "$out" --output "$scratch/modules.tar"
cmp "$out/modules.tar" "$scratch/modules.tar"
```

For identical signed files, paths and depmod indexes, XSH writes a
byte-identical tar in sorted order with zero timestamps and owner IDs,
mode 0755 directories and mode 0644 files. The check works on private
staging copies. Older builds with host metadata can pass verification
but differ on `cmp`. Repacking requires no private key.

This does not establish reproducibility across fresh builds. Kbuild
generates a new signing key and embeds its certificate. Build timestamps,
debug paths and depmod output may also change. A trusted source of the
Image and bundle digest is still required. Module signatures authenticate
the signed objects, not the depmod indexes or the origin of the Image.
The verifier does not change the kernel's trust store or test device I/O.

## Verify the signed platform set and exercise the guest loader

Use the environment and trusted ARM64 seed from
[the 16 KiB check](virtual-page-size.md), plus OpenSSL with CMS support.
Run from the mac checkout on Linux. Allow each guest 180 seconds.

```sh
seed="$XSH_MODULE_PATH/.out/seed/aarch64"
export XSH_MODULE_PATH="$PWD:$XSH_MODULE_PATH"
agent-admit --class qualification --memory-max 2G -- \
  xsh qualification/virtual/run-modules.xsh -- \
  .work/tmp/artifacts/kernel-dist.tar.xz "$seed"
agent-admit --class qualification --memory-max 2G -- \
  xsh qualification/virtual/run-modules.xsh -- \
  .work/tmp/artifacts/kernel-dist.tar.xz "$seed" \
  --build .work/tmp/m2-bsp/kernel
```

The first invocation boots the locked distribution and the second uses
the trusted local build. The local signer differs from the distribution
signer. Each certificate must occur in its corresponding Image. OpenSSL
verifies the detached signature on both AGX drivers, DCP, NVMe, Wi-Fi,
SPI HID, audio and APFS. An altered AGX object must fail verification.
This checks matching build artifacts. The caller still needs a trusted
archive or build directory.

On Threadripper both guests reported signature enforcement enabled and
19 live modules in /proc/modules. The guest loads DCP, NVMe, Wi-Fi,
SPI HID, audio, APFS and their dependencies. Removing the last byte of
the signature marker from a copy of the CPU frequency module must cause
the guest kernel to reject it with EKEYREJECTED. The original signed
module must reach initialization and return ENODEV.

Add `--soc` to either command to compare the same kernel and initramfs on
virt and the [Darwin trampoline](m0-1-trampoline.md). This needs the
unpatched qemu-sptm build and XZ. The six baseline receipts always use
the locked distribution Image and J274 DTB. With `--build`, the runner
also verifies the local embedded configuration, all module signatures
and the manifest before booting. It passes the local Image digest to the
packer only for the extra module boot. The source J274 DTB must match
the distribution hash. Both kernel pairs produced the same 19 live
modules on Threadripper.

On virt there is no `apple,arm-platform` root.
On the synthetic T8103, the driver reaches
`apple_soc_cpufreq_find_cluster`. The minimal CPU node has no
`performance-domains` reference, so cluster lookup returns ENOENT and
CPU frequency registration fails. The comparison requires this precise
diagnostic on T8103 and its absence on virt.

In both guests, loading `macsmc_hwmon` then fails to resolve
`apple_soc_cpufreq_set_thermal_owner`. Both `aurora` and `drm_aurora`
fail to resolve `macsmc_hwmon_fans_request`. The check requires the
three loader errors and their corresponding kernel messages. No GPU
module is counted as loaded. Establishing real cluster state, thermal
ownership and GPU device behavior remains a hardware task.

The [M0.2 domain comparison](m0-2-chain.md#cpu-domains-and-module-loading)
separately supplies operating points and modeled registers to test
frequency registration and signed dependencies. Retain the missing
symbol checks on the stock machine.
