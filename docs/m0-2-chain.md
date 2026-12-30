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
iBoot, Apple storage discovery, Stage 1 payload loading, EFI and Apple boot
policy are outside the test.

## Stage 1 storage boundary

With an ESP target configured, the locked Stage 1 reaches
`nvme: Error getting NVMe node /arm-io/ans` followed by
`chainload: NVME init failed`. The same image without a target reports
no valid payload without attempting NVMe. Neither boot reads an ESP.
The synthetic ADT has no ANS controller. Aura's storage path also
requires a working controller, SART and RTKit before it can load the
file. Adding a node alone cannot qualify discovery.

To reproduce after the Stage 2 run above, use the locked Aura source
at `$AURA_TREE`. Supply the fixture UUID only to a disposable copy.

```sh
c="$TMPDIR/chain"
stage1="$TMPDIR/m2-bsp/aura/stage1/aura.bin"
python3 "$AURA_TREE/tools/fill_stage1_config.py" --input "$stage1" \
  --output "$c/configured.bin" --esp-partuuid 10000000-0000-4000-8000-000000000001
cp "$stage1" "$c/empty.bin"
for variant in empty configured; do
  python3 qualification/emulated/tools/make_macho_trampoline.py \
    "$c/entry" 0 "$c/$variant.bin" "$c/$variant.kc" --aura
  agent-admit --class qualification --name "stage1-$$" --memory-max 3G -- \
    timeout 5 "$QEMU_SPTM" \
    -machine "darwin,t8103-dvfs=on,bootkc=$c/$variant.kc,dtree=$c/chain.adt,tc=$c/tc,ramdisk=$c/ramdisk,args=aura-console serial=0" \
    -device loader,addr=0x201000000,data=0x804200000,data-len=8 \
    -accel tcg -display none -serial "file:$c/$variant.log" \
    -serial null -serial null -serial null -serial null -run-with exit-with-parent=on \
    || test -s "$c/$variant.log" || exit 1
done
rg 'No valid payload|NVMe|NVME|Stage 1:' "$c/empty.log" "$c/configured.log"
```

The timeout stops the guest during its reboot countdown. Inspect both
UART logs for the messages above. A timeout alone proves nothing.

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

## Acquire the pinned serial generation

Use a fresh directory under `$TMPDIR`. The ARM64 candidate from Laputa
commit `b58dd86f4c5d41a0b378c209e8c39172a29bbed9` supplies the disk for
both tests below. Verify the archive before extraction and check the
plan, receipt, kernel and disk before booting.

```sh
(
  set -eu
  tag=gen-qemu-serial-d197917d1de155bfda202873b061f808d30e7c40beb164eb53bbba2d9e88d95f
  sha=14b9184d8a8bf894b6c903506f40eb362d737321c23dbf405673d56961e3f46f
  mkdir -p "$TMPDIR/qemu-serial"
  cd "$TMPDIR/qemu-serial"
  gh release download "$tag" -R laputa-systems/laputa -p qemu-serial.tar.xz
  printf '%s  qemu-serial.tar.xz\n' "$sha" | sha256sum -c -
  mkdir current
  tar -xJf qemu-serial.tar.xz -C current
  cd current
  sha256sum -c SHA256SUMS
)
```

## Two-way serial check of an immutable root

Use the exact qemu-serial generation disk (see below) with the first
partition at sector 2048 and length 524288 sectors. Extract a copy.
The runner checks its hash and the guest checks the generation receipt.
Use the trusted ARM64 XSH seed from the module test with loop support.

```sh
dd if="$TMPDIR/qemu-serial/current/disk.img" of="$TMPDIR/terminal.ext4" bs=1048576 skip=1 count=256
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

## Disk-backed boot and interactive serial login

The optional disk test presents the qemu-serial generation's 288 MiB GPT image (256 MiB root partition) to Linux
through one VirtIO MMIO transport. The host still supplies Image and the
initramfs to U-Boot. No filesystem image travels inside this initramfs.
The synthetic transport occupies 0x400000000 and uses level interrupt 606
on AIC v1. It exercises the Linux block driver and partition scan. It
cannot make an ESP visible to Aura or qualify Apple's ANS controller.

Apply the additional patch after the DVFS and UART patches, before
building QEMU as above. On macOS add `--disable-pvg` to configure.
Use the current Linux ADT generator even with a saved M0.1 directory.
An older ADT selected AIC v2. Keep the original control files separate.

```sh
git -C "$QEMU_TREE" apply "$PWD/qualification/emulated/patches/virtio-disk.patch"
```

After rebuilding, set `seed` to the trusted ARM64 seed directory and
`build` to the [full Aurora output](kernel-fidelity.md). Use the same
payload and bootloader inputs as above. Run one guest at a time in
fresh directories with the same terminal image on both boots. Concurrent
TCG boots on a loaded development host missed the 60-second xinit
scanner deadline after mounting the partition. Record such timeouts as
failures even when an isolated run passes.

```sh
mkdir -p "$TMPDIR/control/m01"
cp "$TMPDIR/m0/ramdisk.bin" "$TMPDIR/m0/tc.bin" "$TMPDIR/control/"
cp "$TMPDIR/m0/m01/bootkc-trampoline.macho" "$TMPDIR/control/m01/"
python3 qualification/emulated/tools/make_adt.py "$TMPDIR/control/m01/linux.adt" --profile linux
xsh qualification/emulated/test-dvfs.xsh -- "$TMPDIR/control/m01" --disk
disk="$TMPDIR/qemu-serial/current/disk.img"
xsh qualification/emulated/run-chain.xsh -- "$TMPDIR/disk-donor" "$QEMU_SPTM" \
  "$TMPDIR/m2-bsp/aura/stage2/aura.bin" "$TMPDIR/m2-bsp/u-boot/u-boot.bin" \
  "$payload" "$seed/xsh" --terminal-disk "$disk" --serial-login
xsh qualification/emulated/run-chain.xsh -- "$TMPDIR/disk-source" "$QEMU_SPTM" \
  "$TMPDIR/m2-bsp/aura/stage2/aura.bin" "$TMPDIR/m2-bsp/u-boot/u-boot.bin" \
  "$payload" "$seed/xsh" --terminal-disk "$disk" --serial-login --build-dir "$build"
```

The runner checks the disk digest before and after QEMU on both the
input and a private copy. Only the copy is attached, so rotating a
generation symlink cannot change the guest's disk. The guest
requires 16 KiB pages, mandatory module signatures, a live
`virtio_mmio` driver, a read-only disk, the expected first partition,
read-only ext4 without replay, the pinned receipt and the same init and
scanner checks as the loop boot. A disk run requires interrupts on AIC
event 66142 and rejects a live loop driver. The source build must match
the locked config and complete module order. Only the boot and signature
check modules are extracted on this path, since unrelated netfilter
filenames differ only in case.

Omit `--serial-login` for the observer alone. With it, the observer
finishes the UART status check and gives the line to the generation's
`getty`, `login` and `xshi`. A separate initramfs directory bind-mounts
the generation's read-only `/usr` and supplies a disposable home and
account database. Each run generates a new password. Before submitting
it, the host sends an invalid fixture password and requires the login
error and exit status 1. A new getty must then accept the generated
password. The test requires
the shell to execute a command under UID and GID 1000 on `ttySAC0`,
return to the prompt and log out successfully. An echoed password
fails the run. Treat the staging directory and UART log as private.

The shipped XSH disables echo before showing the password prompt
(`tui.read_secret` clears ECHO before writing it), so the fixture
needs no precaution: passwords never reach the UART log. The
qualification generation is Laputa's minimal `qemu-serial` profile
(baselayout accounts and init, the release-backed XSH seed package
with getty/login core, xinit as PID 1), built with
`laputa.xsh -- build qemu-serial` on an arm64 host. Its disk
(SHA-256 `9e042a4392af8a5588e7d13da274fbb45f85e8072ecf0673cc8ec16ea129662f`)
and generation receipt
(SHA-256 `7b5fa065540ea73750a1c3490e8ef9616891df914a359e46b266ef643af9bc47`)
are pinned in `run-chain.xsh`; the generation `/usr/bin/xsh` is
byte-identical to the release-a8516f74b binary qualified in
[virtual-page-size.md](virtual-page-size.md). No service beyond
baselayout's accounts and the xinit scan is required for serial login.
Laputa's separate reboot test uses the same disk with a private state
image and the `LAPUTA_SERIAL_PROOF_FLAG=1` kernel argument. Leave that
flag unset for the read-only Aurora login and loop checks.

### Admit desktop and UART sessions

Run one terminal guest at a time with the documented `agent-admit`
memory limits. The two runners take the same nonblocking per-user lock
at `~/.s/mac-session.lock` across worktrees before staging. Linux also
requires one-minute load below `nproc`. This conservative admission
rule rejects saturation before starting a deadline-sensitive session.
The lock releases on process exit. Do not unlink a held lock.

Keep resource refusals separate from guest failures. In particular,
retain the concurrent scanner timeouts and the distributed kernel run
that reached the Tinyland ready marker but missed the first frame under
load. A quiet sample cannot guarantee that unrelated jobs stay idle.
Keep the scanner and QMP deadlines unchanged and preserve the console,
QEMU log and capture directory for each attempt.

### Discover the disk from U-Boot

Keep the production U-Boot build unchanged. Its Apple defconfig enables
EFI and Apple NVMe but omits VirtIO MMIO. Merely enabling VirtIO causes
a synchronous abort in `virtio_mmio_probe` at `0x400000000`. The opt-in
build maps the single containing device page on T8103 and enables
the block driver and scan command. The mapped board source is checked
after patching. This build is for the emulator only.

With the variables from the disk test, set `LAPUTA` to a local Git
repository containing commit `4b677fcc8f7b46bff1154c05e0dfeb554f1c2cdc`.
Use a fresh work directory for each invocation. Reserve the host
memory budget for the build and for each VM separately.

```sh
OUT="$TMPDIR/uboot-lab" SOURCE_DATE_EPOCH=1700000000 \
  sh bsp/u-boot/build.sh --emulated-virtio
agent-admit --class qualification --name "mac-esp-$$" --memory-max 3G -- \
  xsh qualification/emulated/run-chain.xsh -- "$TMPDIR/esp-boot" "$QEMU_SPTM" \
  "$TMPDIR/m2-bsp/aura/stage2/aura.bin" "$TMPDIR/uboot-lab/virtio/u-boot.bin" \
  "$payload" "$seed/xsh" --terminal-disk "$disk" --serial-login --esp-laputa "$LAPUTA"
```

Use `--discover-disk` instead of `--esp-laputa "$LAPUTA"` to isolate
discovery with the original payload injection. Both modes require an
ext4 listing from VirtIO partition 1 with the known generation and root
manifest sizes before Linux starts. ESP mode exports the pinned Laputa
image writer and FAT tools from Git. They build a GPT disk from the
unchanged root and a 128 MiB FAT16 ESP. The host compares the extracted
root bytes and supplies only zeros in the machine RAMDisk. U-Boot must
load Image and initrd from partition 2 and report both exact lengths in
order. Append `--build-dir "$build"` to select the matching local kernel.

The entry still supplies Stage 2, the control DTB and U-Boot. The host
issues `booti` over UART. Reading a FAT ESP here gives no credit for
Stage 1 storage, Apple boot policy, EFI application execution or ANS.
Keep the private image and session files off real disks.

With `--serial-login`, wait for Linux to report
`reboot: Power off not available: System halted instead` after the
observer result. Linux runs the shutdown path after logout. T8103
has no modeled power controller. This gate establishes the kernel
halt fallback only. Repeat in a new directory to prove a second cold
boot, retaining the original logs. Persistent state and physical
power transitions need separate tests.
