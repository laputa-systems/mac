# ARM64 XSH on 16 KiB pages

This check boots the unmodified Aurora kernel on QEMU's ARM64 `virt`
board under TCG. It covers the Linux page size visible to one static
Laputa XSH seed running as PID 1. It leaves the workstation generation,
desktop, JITs, other runtimes and Apple hardware untested.

## Run from the mac checkout

Use a Laputa checkout with host XSH tools and its pinned Buildlib
`vmlib/vm.xsh` staged. The ARM64 seed directory must contain the
executable `xsh` and its `manifest.json` from the same trusted seed.
The manifest checks consistency only. Supply the `kernel-aurora`
payload archive from `sources.lock` as the first argument.

```sh
mkdir -p .work/tmp
export TMPDIR="$PWD/.work/tmp"
export XSH_MODULE_PATH="$PWD/../laputa"
export PATH="$XSH_MODULE_PATH/.out/host/x86_64:$PATH"
xsht check qualification/virtual/run-page-size.xsh qualification/virtual/page-size-init.xsh
agent-admit --class qualification --name "mac-16k-$$" --memory-max 2G -- \
  xsh qualification/virtual/run-page-size.xsh -- \
  .work/tmp/artifacts/kernel-dist.tar.xz "$XSH_MODULE_PATH/.out/seed/aarch64"
```

On hosts without the experimental cgroup tree, invoke the same
`xsh` command directly. QEMU must support `-run-with exit-with-parent=on`.
Buildlib supervises each boot with a 180-second deadline.

The runner verifies the archive digest and extracts only its `Image` and
`config`. It checks the 16 KiB config and the seed digest, then makes
a temporary initramfs with XSH and the probe. The guest reads its own
`/proc/self/auxv` as little-endian ARM64 tag/value pairs and reports
`AT_PAGESZ` (tag 6) over the serial console. The host requires one
structured report per successful QEMU exit. Both boots must measure
16384 bytes. Only the expected value passed to PID 1 changes.

```text
{"accepted":true,"at_pagesz":16384,"expected":16384}
{"accepted":false,"at_pagesz":16384,"expected":4096}
```

## Compare the Apple SoC boot

Append `--soc` to the same command on Threadripper with
[qemu-sptm](m0-1-trampoline.md) built and `xz` available. The runner
extracts the J274 DTB from the same verified archive, runs the six
trampoline gates, then boots the same XSH initramfs twice on the Darwin
machine. The host compresses the cpio with XZ and CRC32 to fit the
56 MiB blob alongside the Image. The kernel unpacks it.

The same two reports must appear in order on each machine. The Darwin
machine has no poweroff device, so its harness stops QEMU after the
serial response. The generic board still requires a clean QEMU exit.
The XSH seed and the six minimal boot receipts are separate checks.

## Check packaged ARM64 ELF geometry

Use `qualification/virtual/run-elf.xsh` with a private extraction of a
trusted activation disk, the independent SHA-256 of the package manifest
and the SHA-256 of the generation receipt. Use `debugfs` only on the
regular ext4 image. An unprivileged extraction need not preserve owners
for this byte check. Inspect extraction diagnostics for other errors.

```sh
mkdir "$EXTRACTED"
debugfs -R "rdump / $EXTRACTED" "$DISK"
xsh qualification/virtual/run-elf.xsh -- "$EXTRACTED" "$ROOT_MANIFEST" "$RECEIPT"
```

For the [J313 inputs](m1-m2.md#stage-the-experimental-j313-set)
use the digests below. Match the counts as well as the exit status.

| Profile | root.json | generation.json | Objects | Loads | RELRO ends inside a 16 KiB page |
|---|---|---|---:|---:|---:|
| Terminal | `a6e47674cf0eae819d3521f90f6adca71535391f7a8e5fe8bfb82994c4a28203` | `c76b1a10cacc34e1883aa4ccd34207da841ecadadfbc1b5c0e2cc402a33c215c` | 26 | 100 | 20 |
| Kiosk | `c8fd0f4dc4ee10270ba1f684ff7f5542c334cbb225fa22ba39bd98b8f2e492d0` | `69e5c345372c3fd086ffc0f61965f08f8f61151c53e985d1bdedf1e73a01c714` | 42 | 143 | 26 |

The check binds both manifests and verifies regular package files.
The generation replaces inittab and the seatd service. Their original
package hashes no longer apply. Reject ELF replacements and verify
the complete root separately through activation. Objects without
program headers do not count as loads. Each load must have compatible
alignment and congruent offsets, with no writable executable segment.
The RELRO count reports geometry only. Runtime page protections still
depend on the loader. Run `xsht test tests/elf_test.xsh` for the
cross-linked 64 KiB, 4 KiB-only and changed-file controls.

## Compare ARM64 executable startup

Use the same host tools and seed as above. Supply the generic Laputa
kernel and the distributed and source-built Aurora Images, in order.
The runner verifies their digests and the executable before use.
The seed XSH used for this matrix has SHA-256
`7c9615207caceb568036d5f447efdd9c0a0fcad9b3fdcdc54e9d197fea9e4dcd`.

```sh
agent-admit --class qualification --name "mac-start-$$" --memory-max 2G -- \
  flock -w 200 "$HOME/.s/mac-session.lock" \
  xsh qualification/virtual/run-startup.xsh -- "$seed" "$xtty" "$sha256" \
  'xtty 0.1.0' "$generic" "$distributed" "$source"
```

PID 1 reads AT_PAGESZ and launches the supplied program with
`--version`. Require success and the expected text on all three
kernels. Preserve failures even if another build works. This probe
does not start Wayland or load the session font.

The ARM64 executable from XTTY release
`b7679207baa4727528dd422bf2f98fc1d01c8754` has SHA-256
`55bd1a1708d051eddfcaae0d02360e190fe5a1debc4d5a342e09ca61320038c4`.
It prints the expected version on 4096-byte pages and exits 127
on both 16384-byte kernels. Its Crabc pin predates
[the startup repair](https://github.com/joshuarli/crabc/pull/161).
The earlier local control
`778726bdd9afc770fa8765a6a99bc08a014c3c3f0ac659909eb5ccfdb92da33b`
passed all three. Require a fresh release test before adoption.

The XSH release `a8516f74b31f8fff0d319269da0f8411634a0184`, built
with the Crabc `release-9e3b3d6c` pin from `dev/crabc.lock`,
publishes an aarch64 binary with SHA-256
`87a9094a91af7842b44778b131f642a8ca62c9fafe68d96fe4740231b82eee50`.
Its GNU_RELRO ends at `0x1810000`, exactly on a 16 KiB boundary.
It prints `xsh 0.0.1 (a8516f74b31f8fff0d319269da0f8411634a0184)` and
passes startup on all three kernels. Cutting the release first
needed [XSH #1837](https://github.com/laputa-systems/xsh/pull/1837):
the Linux packaging jobs failed on an `Ioctl` type error and the
Darwin job on `fcntl(F_NOCACHE)` returning EBADF for pipes.

### Runtime checks with the terminal sysroot

Use the verified terminal extraction from the geometry check, with
its headers, static musl libraries and compiler builtins. The probe
is a test fixture built with the foreign ABI of that generation.
Keep it out of the published system and report Crabc separately.

```sh
lib="$EXTRACTED/usr/lib"
probe="$TMPDIR/runtime-pie"
clang -target aarch64-linux-musl --sysroot="$EXTRACTED" -fuse-ld=lld \
  -O2 -Wall -Wextra -Werror -static-pie -fPIE -nostdlib \
  -Wl,-z,relro,-z,now,-z,max-page-size=65536,-z,common-page-size=16384 \
  "$lib/rcrt1.o" "$lib/crti.o" \
  qualification/virtual/runtime.c "$lib/libc.a" \
  "$lib/libclang_rt.builtins-aarch64.a" "$lib/crtn.o" -o "$probe"
llvm-readelf -l "$probe"
digest=$(sha256sum "$probe" | cut -d ' ' -f 1)
agent-admit --class qualification --name "mac-runtime-$$" --memory-max 2G -- \
  flock -w 200 "$HOME/.s/mac-session.lock" \
  xsh qualification/virtual/run-startup.xsh -- "$seed" "$probe" "$digest" \
  'runtime ok' "$generic" "$distributed" "$source"
```

Require a DYN image with GNU_RELRO and no interpreter. Each guest
must resolve the pointer and show its mapping as read-only. The same
process checks thread creation and join, allocation across a page,
fork and wait, shared writes ending at a protected page boundary,
and a writable mapping changed to read/execute. No JIT code runs.
Keep the per-kernel stderr and status even when a guest report fails.

With Clang and LLD 23.1.7 the RELRO range ends at 0x34000 and
all three kernels pass. Repeat with `common-page-size=4096` to
retain the negative control. The range then ends at 0x31000 and
the same pointer remains writable on both 16 KiB kernels. A 64 KiB
load alignment alone does not establish runtime RELRO. Require new
package builds or per-object runtime evidence before accepting any
partial range in the desktop.

Rebuilt against the Crabc `release-82def1ec` sysroot (static PIE
startup and pthread page-size fixes), the same probe fails
earlier on both 16 KiB kernels: `getauxval(AT_PAGESZ)` is 16384 but
`sysconf(_SC_PAGESIZE)` returns the hardcoded x86-64 4096. That is a
Crabc defect, not a probe error. Crabc #163 fixes it by publishing
the startup page size from a dedicated owner; with
`release-9e3b3d6c` the probe passes on all three kernels again,
including the RELRO read-only check, pthread create/join and the
auxv/sysconf cross-check. The negative control above still stands.
An XTTY binary built with Forge from the `82def1ec` sysroot
(`6c9ec492…`, RELRO ends at `0x5a0000`) also passes startup on all
three kernels; its closure check admits the release mimalloc
allocator object when linked live.
