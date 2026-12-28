# M0.1 — Apple SoC Linux boot trampoline experiment

Status: bounded experiment complete. Kernel entry and early PI boot
reached; boot blocked at first identity-mapped C call in
`__pi_early_map_kernel`. Zero QEMU patches. See Investment decision.

## Question

M0 rejected Aurora/Linux in qemu-sptm only because the
`darwin` machine's XNU loader (`arm_load_xnu`) requires a Mach-O
kernelcache. Neither guest executed an instruction. M0.1 tests
whether the existing emulated Apple SoC (AIC, UARTs, timers, ADT)
can boot the pinned unmodified Aurora Linux `Image` through a
freestanding Mach-O trampoline payload that the XNU loader accepts,
with no QEMU modifications.

## Method

- Two-segment Mach-O trampoline (`__TEXT_EXEC` code + `__M01BLOB`
  data): a single-segment layout tripped qemu-sptm's `kc_uses_mte`
  LDG scan over Linux `Image` bytes. The blob segment carries the
  descriptor, kernel `Image`, edited DTB and initramfs.
- Trampoline copies payloads to physical addresses, cleans caches,
  clears fine-grained EL2 traps (HFGRTR/HFGWTR/HDFGRTR/HDFGWTR/
  HFGITR_EL2 with the REV-bit pattern for N* registers), sets
  HCR_EL2.RW, HCRX_EL2.TCR2EN|SCTLR2EN, then `eret`s to EL1 at the
  kernel's native `primary_entry` (offset parsed from the Image
  header branch at file offset 4; `tools/image_entry.py`), x0=FDT.
  EL2 entry was tried first and faults in the kernel idmap path;
  the EL1 entry matches the documented boot protocol
  (MMU off, D-cache off, x0=FDT).
- Synthetic ADT at DTB-real addresses (AIC `0x23B100000`, UART0
  `0x235200000`, UART2 `0x235208000` IRQ 607, DRAM 8 GiB at
  `0x800000000`); edited J274 DTB (bootargs, initrd start/size,
  chosen stdout) from the locked Aurora payload.
- Gates M0.1-001..005 require serial evidence (banner, ttySAC
  probe, AIC init, clocksource switch, init sentinel);
  M0.1-006 is the corrupted-FDT negative control.

## Results (Threadripper, TCG)

| Gate | Predicate | Result |
| --- | --- | --- |
| M0.1-001 | trampoline jump + `Linux version` | `failed` |
| M0.1-002 | ttySAC console probe | `failed` |
| M0.1-003 | AIC initialized line | `failed` |
| M0.1-004 | `Switching to clocksource` | `failed` |
| M0.1-005 | initramfs sentinel | `failed` |
| M0.1-006 | corrupt FDT: no banner | `pass_emulated` |

Established by direct evidence (serial, `-d int` trace, monitor
register/stack/page-table dumps):

1. Mach-O loader accepts the trampoline; payload copies 39.9 MiB
   kernel image, DTB and initrd, then jumps
   (`M0.1-TRAMP-JUMP kern=0x801f790a0 fdt=0x801000000`).
2. Kernel executes at EL1 through `primary_entry`,
   `__pi_create_init_idmap`, `__cpu_setup` — after trampoline
   handling of three EL2-resident trap classes that bare-metal
   EL2 entry exposes: FGT PIRE0/PIR (REV bits), HCRX.TCR2EN for
   TCR2_EL1. Each was confirmed by trace advancing to the next
   instruction.
3. Boot stops at the first identity-mapped C call in
   `__pi_early_map_kernel`: `bl memset` (Image VA `0x11E4F88`)
   from LR `0x801F97E30`. Prefetch Abort, ESR
   `0x8600000F` (level-3 translation fault), FAR `0x8011E4F88`,
   then EL1 vector-0 loop (VBAR_EL1 not yet installed).
4. Manual monitor walk of `__pi_init_idmap_pg_dir` tables finds a
   valid leaf PTE for the faulting VA — the tables built by
   `create_init_idmap` for [__stext, _end) are present. The walk
   the CPU performs at fault time disagrees (starting level /
   TCR_EL1 interaction unresolved in this experiment's budget).
5. Comparator: the same Image+DTB+initrd on upstream QEMU `virt`
   (PE entry via EFI stub, EL1) passes this stage, reaches kernel
   VA execution (`0xFFFF800080BBD10C`), then dies on a wild data
   abort (`FAR=0xFFFFFFFFFF5F4008`) from DTB/device mismatch on
   that machine. Payloads and entry protocol are sound; the
   blocker is specific to the darwin machine's EL2/TCR context.

## Investment decision

Do not abandon Apple SoC boot emulation, and do not rewrite the
machine. The next step is a focused diagnosis, not more payload
work: capture TCR_EL1/TTBR0_EL1 at the fault (aarch64-capable
gdb or a temporary QEMU trace patch in the scratch tree) and
compare against the `virt` run's registers at the same point.
Suspects in order: TCR_EL1 starting-level interaction with the
IDMAP root level under EL2-present CPU, TTBR0 selection at
`__enable_mmu`, output-size/address-size fault masking. If the
cause is a qemu-sptm CPU-model detail (has_el2 set post-hoc),
a minimal machine patch (raw Image/FDT boot mode preserving
Darwin behavior) remains authorized; a wholesale rewrite is not.

M1/M2 lanes proceed independently; none of this blocks them.
No result here is hardware qualification: everything is TCG
emulation of a synthetic machine.

## Mesa musl lane (M2-C early evidence)

`patches/mesa-drm-shim-musl.patch` fixes the pinned Mesa
drm-shim on musl: `off64_t` typedef when `!_LARGEFILE64_SOURCE`,
glibc-only `_LARGEFILE64_SOURCE`, `*64` wrappers/aliases guarded
to glibc, musl `ioctl` signature + unsigned-int cast, glibc-only
time64 forwarders. With the patch applied to the locked Mesa
tree, `run-mesa.sh` passes on Threadripper:
`M0-MESA-001 pass_build` (shim library built,
`asahi-aurora-kick-0x3` test passed). Full `--suite asahi` still
fails to build one unrelated CLC helper (missing
`clang/Config/config.h` on this host); the shim tests themselves
pass. Lane C should upstream the patch where possible.

## Hosted CI lane

`.github/workflows/m0-qualification.yml` runs the replay harness
and syntax checks on `ubuntu-24.04` and `ubuntu-24.04-arm`
hosted runners. Both legs pass on push (`replay (ubuntu-24.04)`
and `replay (ubuntu-24.04-arm)` success), proving the hosted
ARM64 lane. M0.1 gates replicate identically on m1-max (TCG;
receipts under `qualification/emulated/receipts/m1-max/`).
