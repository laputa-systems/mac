# M0.1 — Apple SoC Linux boot trampoline experiment

The unmodified Aurora 7.4.0-aurora26 Image reaches Linux userspace on
qemu-sptm's Darwin machine under TCG on Threadripper and M1 Max. All six
gates pass on both hosts. No QEMU changes or proprietary inputs are needed.
The guest has one CPU, a synthetic T8103 device tree and a minimal
initramfs. Linux enters directly. A separate handoff runs Aura up to
payload discovery or a specific CPU frequency fault. Neither run
executes U-Boot or the Laputa desktop. The separate [M0.2 chain](m0-2-chain.md)
enables an optional T8103 register model for Stage 2 and U-Boot.

## Reproduce

Build qemu-sptm at `bad6336fb24211f8c4e8e946c259bd5b12417340` as in
[m0-feasibility](m0-feasibility.md). Verify the kernel payload archive
against `kernel-aurora` in `sources.lock`. Extract its Image and
t8103-j274.dtb under `.work/tmp/artifacts/` and run
`sh qualification/emulated/run-m0.1.sh`. The runner checks both member
hashes and exits nonzero if any gate fails. It writes receipts under
`.work/tmp/m0/receipts` and serial logs under `.work/tmp/m0/m01`.

| Gate | Required evidence |
| --- | --- |
| M0.1-001 | Trampoline jump and Linux banner |
| M0.1-002 | Early s5l console at 0x235200000, ttySAC0 driver probe and console enabled |
| M0.1-003 | Apple AIC initialized with 1024 of 1024 IRQs |
| M0.1-004 | Switch to arch_sys_counter and nonzero arch_timer count on AIC-FIQ 1 in /proc/interrupts |
| M0.1-005 | Kernel starts /init and PID 1 emits its own sentinel |
| M0.1-006 | Corrupt FDT magic, trampoline jump observed, QEMU alive without banner or sentinel after 45 seconds |

The [optional XSH comparison](virtual-page-size.md#compare-the-apple-soc-boot)
uses a larger, compressed initramfs. The entry assembly reserves its
stack in the first 2 MiB at the trampoline load address. Keep it there
until the branch to Linux. The next 56 MiB hold input bytes that the
trampoline still needs to copy, including the end of the initramfs.
The [signed module comparison](kernel-fidelity.md#verify-the-signed-platform-set-and-exercise-the-guest-loader)
needs about 51.4 MiB for the Image, FDT and compressed initramfs combined.
Both the packer and Mach-O writer use the same limit. At the current
load address the reserved span ends at 0x807a00000, before the FDT.

## Aura handoff

Build all three Aura variants from the locked archive and use the same
QEMU binary and Linux inputs as above. Put Clang and llvm-objcopy on PATH.

```sh
export OUT="$PWD/.work/tmp/m2-bsp/aura"
sh bsp/aura/build.sh
M0_AURA_DIR="$OUT" sh qualification/emulated/run-m0.1.sh
```

The runner first requires all six Linux checks. It then starts a fresh
Darwin guest for each raw `aura.bin`. Inspect `aura-{stage1,dev,stage2}.log`
in the same log directory. The hosted jobs check the raw binary, wrapper,
QEMU, synthetic ADT and UART log hashes against each receipt.

The wrapper places the unmodified raw image at 0x804200000 and branches
to its load entry at +0x800 with QEMU's boot arguments in x0. The loader
scans the full 2 MiB executable segment on disk for MTE instructions.
Starting the data segment after just the stub placed Aura bytes inside
the scan and triggered the loader assertion. The file now reserves the
whole executable span. This also applies to the Linux wrapper.

Aura needs bus cell widths, a complete ranges entry and the board model
in the synthetic ADT. The stub sets HCR_EL2.E2H before Aura writes
CNTP_CTL_EL02. Without it the development build trapped at 0x80422c8bc.
An empty video descriptor then caused a data abort at 0xa07a0bf10.
The stub reserves 4 MiB of guest RAM below the boot arguments for a
1280×800 buffer. There is no display controller or scanout.

All variants reach EL2, enable the MMU and caches, and identify AIC v1.
Stage 1 reports initialization complete, scans the empty payload area
and reports no next stage. The development and Stage 2 checks require
an external abort with ESR 0x96000010 at 0x210e20020, the T8103 ECPU
base plus CLUSTER_PSTATE. Aura reports an unknown CPU and no board ID.
These are independent post-iBoot tests. The Aura-to-Linux chain, CPU
performance controller, PMGR and physical platform remain open.

## Mesa musl lane

[Host graphics qualification](../qualification/emulated/mesa.md)
covers the shim, direct AGX3 compiler tests and the full donor unit
suite separately. None of those cases runs in the trampoline guest.

## Why the first boot faulted

The original FDT at 0x801000000 and initrd at 0x802000000 both overwrote
the Image starting at 0x800000000 (header span 0x25d0000). Linux
`arch/arm64/kernel/pi/map_kernel.c:map_fdt` also mapped the full 2 MiB
FDT window as data. That window includes `__pi_memset` at 0x8011e4f88.
ESR_EL1 0x8600000f indicates a level-3 **permission** fault. The old
translation-fault diagnosis was wrong.

To reproduce the differential, use the pre-fix runner at 534598f and
QEMU's GDB stub with `-S`. For the comparator use upstream
`qemu-system-aarch64 -machine virt -cpu max -accel tcg -m 1024 -kernel Image -append 'console=ttyAMA0 nokaslr'`
with the virt-generated FDT. Break at Image base + 0x1f97e2c, the call
inside `__pi_early_map_kernel`. Read the system registers via the stub's
target XML, enable `Qqemu.PhyMemMode:1` and walk from TTBR0_EL1
using shifts 47, 36, 25 and 14 (16 KiB granule, 8-byte descriptors).
The middle row changes only payload placement, keeping the old EL1 entry.

| Run | PC | TTBR0_EL1 | TTBR1_EL1 | memset descriptor |
| --- | --- | --- | --- | --- |
| Darwin original | 0x801f97e2c | 0x8020b0000 | 0x801f84000 | 0xe80008011e4703 |
| Darwin relocated | 0x801f97e2c | 0x8020b0000 | 0x801f84000 | 0xc00008011e4783 |
| virt | 0x42197e2c | 0x422b0000 | 0x42184000 | 0xc00000413e4783 |

All three reported TCR_EL1 0x41000f57550b510, TCR2_EL1 2,
PIR_EL1 0xcc880e0ac0800000 and SCTLR_EL1 0x200000034f4d91d.
The Darwin walk followed 0x8020b0000 → 0x8020b4000 → 0x8020ba000 →
0x8020be3c8. Single-stepping the call and first instruction originally
entered vector 0x200 with FAR_EL1 and ELR_EL1 both 0x8011e4f88. After
moving the FDT to 0x808000000 and initrd to 0x809000000, PC advanced to
0x8011e4f8c and ESR stayed zero. The packer rejects the old layout.

## Timer and platform handoff

The Mach-O wrapper separates executable code from the data segment to
keep Linux bytes out of the XNU loader's MTE scan. The trampoline copies
the three payloads, maintains caches and branches with interrupts masked,
x0 pointing to the FDT and x1–x3 zero. It stays at EL2 so Linux can set
up VHE. The old EL1 path selected the virtual timer. The only FIQ wire
in `hw/arm/darwin.c` is GTIMER_HYPVIRT. The EL2 guest selected hyp-virt
at 24 MHz. PID 1 counted 3,343 timer interrupts on Threadripper and 295
on M1 Max. These counts vary by run.

The synthetic ADT now selects AIC v1 to match the J274 register layout.
The v2 model reported zero sources to this driver. The full board
tree next caused an external abort in apple_pmgr_ps_probe. The synthetic
FDT keeps CPU0, memory, fixed clock, timer, AIC and UART0, dropping PMU
affinities, power-domain links and unmodeled peripherals. UART output
does not prove receive interrupts. No PMGR model or raw loader is needed
for these gates.
