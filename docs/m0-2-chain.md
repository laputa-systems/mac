# M0.2 — T8103 boot chain and CPU frequency

One Darwin TCG process runs Aura Stage 2, U-Boot, Aurora Linux and
XSH as PID 1. The guest has one CPU and synthetic board data. The
[stock M0.1 checks](m0-1-trampoline.md) still run against a separate,
unmodified qemu-sptm binary. Keep their receipts and expected faults.

## Reproduce the chain

Use the locked qemu-sptm checkout at
`bad6336fb24211f8c4e8e946c259bd5b12417340`. Complete M0.1 first.
In a separate clean checkout at `$QEMU_TREE`, build the optional
machine properties. Use the locked Aura Stage 2 and apple_m1 U-Boot
outputs from `bsp/aura/build.sh` and `bsp/u-boot/build.sh`. U-Boot
needs AArch64 GNU ld for the BSS overlay. The runner checks the linked
layout before starting the guest.

```sh
export TMPDIR="$PWD/.work/tmp" XSH_MODULE_PATH="$PWD"
git -C "$QEMU_TREE" apply "$PWD/qualification/emulated/patches/t8103-dvfs.patch"
git -C "$QEMU_TREE" apply "$PWD/qualification/emulated/patches/t8103-uart.patch"
(cd "$QEMU_TREE" && ./configure --target-list=aarch64-softmmu \
  --without-default-features --enable-tcg --enable-fdt=internal \
  --disable-werror --disable-docs && ninja -C build qemu-system-aarch64)
export QEMU_SPTM="$QEMU_TREE/build/qemu-system-aarch64"
xsh qualification/emulated/test-dvfs.xsh -- "$TMPDIR/m0/m01"
payload="$TMPDIR/artifacts/kernel-dist.tar.xz"
xsh qualification/emulated/run-chain.xsh -- "$TMPDIR/chain" "$QEMU_SPTM" \
  "$TMPDIR/m2-bsp/aura/stage2/aura.bin" "$TMPDIR/m2-bsp/u-boot/u-boot.bin" \
  "$payload" "$ARM64_XSH"
```

Use fresh output directories, Clang, llvm-objcopy, gzip and Python 3.
The hosted job downloads the ARM64 musl guest from the Stuff runtime
manifest at `a1fb68bcb434d30b8a344a5634a6a921a43e1bc5` and verifies size
and SHA-256 (`076ff856f5b4329e027e41e0eab0ebc0b30d77d97551040496a125df937e68b8`).
The newer static PIE guest at XSH `09482c73` exits 127 on the 16 KiB
kernel. The identical initrd works on 4 KiB virt. Its startup code
rounds the RELRO range to 4 KiB. A local relink with the
[Crabc page-size fix](https://github.com/joshuarli/crabc/commit/6ce1f6ed973f3d390e49b88a4a05dedd08c170d4)
passes both 16 KiB decisions. Remove the separate guest pin once
the fleet release passes those decisions.

The post-iBoot trampoline enters Stage 2 with a synthetic ADT, a
reduced J274 FDT and gzip-compressed U-Boot. The loader initializes
the existing CPU implementation register at 0x201000000 with the boot
CPU reset vector 0x804200000. Omitting it must stop at Aura's RVBAR
check. Aura measures the payload, edits the FDT and enters U-Boot.
The runner checks the measured U-Boot digest prefix and ordered UART
events through Apple AIC initialization and the XSH report.

The Darwin RAMDisk contains Image at 0x807a08000 and the initrd
64 MiB later. At the U-Boot prompt the host sends `setenv bootargs`
and `booti 807a08000 80ba08000:<size> ${fdtcontroladdr}` over UART.
U-Boot moves Image to 0x807c00000 and passes the Aura-edited control
tree. Fresh boots must accept 16384 and reject 4096 with the same
measured AT_PAGESZ. This exercises serial input and output. Boot ROM,
iBoot, storage discovery, Stage 1 payload loading, EFI and Apple boot
policy are outside the test.

## CPU domains and module loading

The default Darwin machine still faults on Aura's CLUSTER_PSTATE read
at 0x210e20020. With `t8103-dvfs=on`, two independent SysBus devices
implement command and status at offsets 0x20 and 0x50 from 0x210e20000
and 0x211e20000. Changes complete immediately. Aura can raise PCPU to
P7 while leaving the second request field at P1. The next abort at
0x210e48400 identified the cluster initialization path. Only its seven
configuration words retain values. The two P1 calibration reads return
zero. No clock, voltage, thermal sensor or PMGR behavior is inferred.
Paused QTest checks the default and enabled machine, state bounds,
SET handling, field independence, access widths, holes and isolation.

For the independent Linux comparison use the [signed module test
inputs](kernel-fidelity.md), including the seed directory and XSH
module search path. Keep `QEMU_SPTM` set to the optional build.

```sh
xsh qualification/virtual/run-cpu-domain.xsh -- "$payload" "$seed"
xsh qualification/virtual/run-cpu-domain.xsh -- "$payload" "$seed" --build "$build"
```

Direct boots isolate the Linux driver from the bootloaders. Removing
the CPU performance domain must fail cluster lookup with -2. Keeping
the domain without its operating points must fail table setup with -19.
With both present the driver reads back 600000, 972000, 1332000,
1704000 and 2064000 kHz. Cooling states 2, 4 and 0 cap the readback at
1332000, 600000 and 2064000 kHz. These are register values.

The test checks 13 live signed modules including apple_soc_cpufreq,
macsmc_hwmon, appledrm, aurora and drm_aurora, their dependency links
and driver registration. The stock 19-module test remains separate.
There is no SMC sensor, bound GPU, command submission or graphics output.

## Two-way serial check of an immutable root

Use the exact [28-package terminal disk](m1-m2.md) with the first
partition at sector 2048 and length 968704 sectors. Extract a copy.
The runner checks its hash and the guest checks the generation receipt.
Use the trusted ARM64 XSH seed from the module test with loop support.

```sh
dd if="$TMPDIR/terminal/current/disk.img" of="$TMPDIR/terminal.ext4" bs=1048576 skip=1 count=473
xsh qualification/emulated/run-chain.xsh -- "$TMPDIR/root-chain" "$QEMU_SPTM" \
  "$TMPDIR/m2-bsp/aura/stage2/aura.bin" "$TMPDIR/m2-bsp/u-boot/u-boot.bin" \
  "$payload" "$seed/xsh" --terminal-root "$TMPDIR/terminal.ext4"
```

The initramfs loads the signed loop module with enforcement enabled,
mounts ext4 read-only without journal replay and gives logs a tmpfs.
PID 1 enters that root and executes its /init. A separate observer
checks the executable, root, parentage and arguments of PID 1 and
the xinit boot scanner. Once the observer prints `XINIT READY`, the host
sends `status` through UART0. The observer must read that exact line
and report a positive interrupt count for `235200000.serial` on AIC
event 66141 (IRQ type 1, source 605). Echo alone cannot satisfy the
structured report. This request goes to the observer in the initramfs.
It does not test an interactive login, persistent state or desktop.

U-Boot polls the serial registers. On stock Darwin, UART0 has no
interrupt connection and the Linux request times out even after the
scanner starts. Only the terminal run enables `t8103-uart=on`.
The model uses the T8103 device tree's AIC source, the S5L receive
threshold and timeout flags in UTRSTAT, and write-one-to-clear
acknowledgement. The short-line timeout is one modeled character time.
There is no TX interrupt, DMA or physical timing qualification.

The paused QTest uses the same UART FIFO with both properties off and
on. With an eight-byte trigger, the seventh byte leaves the flag clear.
The eighth sets it. Enabling interrupts exposes the pending level.
Reading EVENT masks the source. Unmasking before clearing the status
must report it again. Acknowledging UART0 then unmasking must leave
EVENT empty. Reading all eight bytes checks FIFO ordering.
