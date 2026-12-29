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
48 MiB blob alongside the Image. The kernel unpacks it.

The same two reports must appear in order on each machine. The Darwin
machine has no poweroff device, so its harness stops QEMU after the
serial response. The generic board still requires a clean QEMU exit.
The XSH seed and the six minimal boot receipts are separate checks.
