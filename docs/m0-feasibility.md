# M0 feasibility — capability matrix and tranche record

Date: 2026-12-28. Scope: roadmap M0 items 1–7, executed as a bounded tranche on two development hosts. This doc is the M0 completion record. Receipts live under `qualification/emulated/receipts/<host>/` with serial logs under `logs/` in the same directory.

## Verdict

qemu-sptm (`darwin` machine at `bad6336`) is a usable first experiment for Apple-UART, AIC, generic-timer and ADT/boot-args contract testing under TCG on both Linux x86-64 and macOS arm64. It is not a Linux boot platform: its loader is XNU-kernelcache-specific, so neither the pinned Aura payload nor the pinned Aurora Linux `Image` can start on it (exact loader assertions recorded under M0-AURA-001 / M0-LINUX-001). HVF cannot run the machine at all (EL2 guest rejected). No new device models were added in this tranche; the models that exist were sufficient for the sentinel/AIC/FIQ contracts, and the binding constraint is the loader/boot contract, not missing UART/AIC/timer models. Recommendation: keep qemu-sptm as a contract-harness donor only. Do not fund a full SoC rewrite from M0 evidence; that remains a separate owner decision. Toolchain work proceeds on Linux x86-64 (primary) and macOS arm64 (secondary); Apple hardware is required only for native qualification (M3+), and for tethered proxy traces when a dedicated bare-metal M1 is assigned.

## Hosts and backends

| Host | Role | Backend for `darwin` machine | Evidence |
|---|---|---|---|
| threadripper (Linux x86-64, Alpine, 32 threads) | primary development | TCG only (binary lists `tcg`; no KVM visibility for aarch64 guest on x86 host) | M0-BUILD-001, M0-EMU-* |
| m1-max (macOS 27 arm64, Apple M1 Max) | secondary development / hosted ARM64 runner | TCG (explicit fallback after HVF probe failed) | M0-BUILD-001, M0-EMU-*, M0-HVF-001 |

HVF probe (M0-HVF-001, m1-max): `qemu-system-aarch64: Error: ret = HV_BAD_ARGUMENT (0xfae94003, at ../accel/hvf/hvf-all.c:123)` at vCPU creation. The `darwin` machine forces EL2 (`hw/arm/darwin.c` sets `has_el2`, unset EL3), and Apple HVF does not accept this EL2 configuration. No hidden fallback was used: main cases on m1-max are labelled `backend=tcg` in their receipts. Generic EL1 guests (`virt` machine) are unaffected by this finding and were not part of M0.

Build notes (both hosts): QEMU 11.1.0-based fork, `--target-list=aarch64-softmmu --disable-werror --disable-docs --disable-gtk --disable-sdl --disable-vnc --disable-spice --disable-curses --disable-slirp`. On m1-max the build additionally needs `--disable-pvg` because macOS 27 obsoleted the ParavirtualizedGraphics `PGTask` API used by `hw/display/apple-gfx.m`. On threadripper, `PYTHON=/usr/bin/python3` is required (the buildlib Python lacks `venv`).

## What the `darwin` machine actually models

Source: qemu-sptm `bad6336`, files under `hw/arm/darwin.c`, `hw/arm/xnuboot_sptm.c`, `hw/arm/macho.c`, `hw/arm/xnu_patch.c`, `hw/arm/apple_regs.c`, `hw/arm/apple_amcc.c`, `hw/arm/apple_dtree.c`, `hw/intc/apple_aic.c`, `hw/char/exynos4210_uart.c`, `hw/misc/applesmc.c` (SMC present in tree; not instantiated by `darwin.c`).

| Subsystem | Model in `darwin` machine | Fidelity / limits |
|---|---|---|
| CPU | Single core (`max_cpus = 1`), EL2 forced, EL3/PMU/CBAR disabled, PAC disabled in TCG helper, lockdown regs are NOPs | No multicore (`rvbar` ignored per README). MTE tag memory only when kernelcache uses LDG ops |
| Sysregs | Appledefinite regs: SPRR/CTRR/GXF banks, PMC0/PMC1 (random-incrementing counters), AMCC lock regs | CTRR regions sourced from ADT `chosen/memory-map` entries even on the no-SPTM path; values are inert for baremetal payloads |
| Loader (no-SPTM) | Mach-O `MH_FILESET`-warning path: requires `__TEXT_EXEC` segment (`kc_uses_mte` assert), `patch_kc` img4 patch (no-op without AppleImage4 fileset entry), loads segments at `dram_base + strip35(virtlo)`, writes `boot_args` + ADT + trustcache + ramdisk into DRAM | XNU-specific. No ELF/FDT/PE boot path. This is the binding constraint for Linux/Aura payloads |
| Loader (SPTM) | Full SPTM/TXM segment choreography with `SPTM_EXPECTED_STRIDE` layout asserts | Requires real SPTM/TXM firmware files (proprietary; excluded by policy) |
| AIC | `apple_aic_create` from ADT `arm-io/aic`: v1 (IACK at `0x2004`, ack region), v2/v3 (IACK offset from ADT `aic-iack-offset`, 0x1000 IRQs), enable/disable bitvecs, EOI semantics | Everything outside num-ints/IACK/enable/disable/ack reads as 0. No priority, no per-CPU banks beyond the single output IRQ |
| UART | Samsung/Exynos 4210 UART model (upstream QEMU) at ADT `uart0` reg + `arm-io` ranges offset, FIFO depth 16. `uart0` output only (no IRQ). Optional `qemuport0..3` tunnel UARTs with AIC IRQs | Register map is Samsung, which matches Apple’s `s5l-uart` programming model closely enough for polling TX and RX IRQ (exercised in M0-EMU-005) |
| Timer | Upstream generic timers. `GTIMER_HYPVIRT` (CNTHV) wired to FIQ pin; AIC output wired to IRQ pin | FIQ from EL2 code requires `HCR_EL2.FMO=1`; IRQ requires `HCR_EL2.IMO=1` (see findings) |
| SEP | Zeroed RAM hole for `InvalidateHmac` reg-block when present in ADT | Stub; no SEP protocol |
| AMCC / CPU impl regs | Zeroed RAM holes sized from ADT | Stub |
| Everything else (DART, RTKit mailboxes, IOPs, PCIe, NVMe/ANS, GPU/AGX, DCP, PMGR, SMC drivers, USB, Wi-Fi/BT, audio, ISP/ANE) | Not modeled | Linux T8103 driver probes for these cannot bind on this machine |

Upstream QEMU `virt` comparison (item 1): `virt` provides GICv3, PL011, virtio and PCIe, but zero Apple devices; the Aurora kernel’s T8103 DTB probes Apple-specific compatibles (`apple,t8103-aic`, `apple,t8103-dart`, `apple,pmgr`, `apple,sep`, `apple,smc`, `apple,nvme-ans2`, `apple,agx-*`, `apple,dcp`, ASC/m3 mailboxes, PCIe tunnels). Neither machine can boot the pinned kernel today; they fail at different layers (`virt`: no Apple DT drivers bind / no AIC; `darwin`: loader rejects the payload before the kernel starts). Older Apple-SoC QEMU forks surveyed at roadmap level (iPhone-era) target XNU/iOS device sets and do not change this conclusion; qemu-sptm remains the closest reusable donor for AIC/UART/sysreg contracts.

PureDarwin provenance (item 1): the PureDarwin T8103 handbook page states the port “has only been booted in an emulator outside this tree, where it reached a root shell on serial” and names no emulator implementation. It is not evidence for or against qemu-sptm and was not used as a donor.

darwin-vm (item 1): at `edfc194` its `qemu-sptm` submodule pin is exactly `bad6336` (verified via `git ls-tree`), i.e. the pin in `sources.lock`. Its `dt_fixup.py`/`run.sh` flow targets real IPSW-extracted firmware (kernelcache/SPTM/TXM/DTB/trustcache), which policy excludes; M0 used a lawful synthetic ADT instead (below).

## Test IDs

Frozen at M0 epoch. Outcomes use roadmap labels only; `pass_emulated` requires the guest-observable token plus negative controls in the same harness run family. Per-host receipts: `qualification/emulated/receipts/threadripper/`, `qualification/emulated/receipts/m1-max/`.

| ID | Case | threadripper (TCG) | m1-max (TCG) | Notes |
|---|---|---|---|---|
| M0-BUILD-001 | qemu-sptm builds; `-machine help` lists `darwin` | pass_build | pass_build | m1-max needs `--disable-pvg` (macOS 27 PGTask removal) |
| M0-EMU-001 | Freestanding payload emits `M0-SENTINEL-PASS` on uart0 | pass_emulated | pass_emulated | End-to-end sentinel |
| M0-EMU-002 | Guest parses boot_args + synthetic ADT (firmware-version, uart0 reg) | pass_emulated | pass_emulated | Boot-args/ADT contract |
| M0-EMU-003 | CNTHV timer expiry taken as FIQ at EL2 | pass_emulated | pass_emulated | Requires HCR_EL2.FMO (below) |
| M0-EMU-004 | AIC num-ints read (0x1000) and idle IACK==0 | pass_emulated | pass_emulated | Register contract |
| M0-EMU-005 | qemuport0 byte via socket chardev → AIC IRQ → handler drains IACK/URXH | pass_emulated | pass_emulated | Byte 0x5a, count 1 |
| M0-EMU-006 | Negative: ADT firmware-version mismatch → QEMU exits, no sentinel | pass_emulated | pass_emulated | Harness expectation met |
| M0-EMU-007 | Negative: payload linked with wrong uart0 phys → no sentinel in window | pass_emulated | pass_emulated | Fake-sentinel guard |
| M0-EMU-008 | Negative: no injection → no `M0-AIC-PASS`/sentinel in window | pass_emulated | pass_emulated | Injection is causal, not assumed |
| M0-HVF-001 | HVF attempt on macOS arm64 | unsupported (not probed; Linux host) | unsupported (HV_BAD_ARGUMENT) | EL2 guest rejected by HVF |
| M0-AURA-001 | Unmodified pinned `aura.macho` as `-bootkc` with synthetic ADT | failed | failed | `kc_exec_seg` assert (below) |
| M0-LINUX-001 | Pinned Aurora kernel `Image` as `-bootkc` directly | failed | failed | Same assert; `Image` is PE/COFF, not Mach-O |
| M0-MESA-001 | Mesa AGX drm-shim configure + library build (threadripper/musl) | failed | untested | musl portability blockers (below) |
| M0-PROXY-001 | m1n1 proxy replay harness vs synthetic fixture (9 checks) | pass_replay | pass_replay | Hardware traces blocked (below) |

## Tranche findings (roadmap items 1–7)

### 1. Donor selection

Selected qemu-sptm `bad6336` as first experiment (not permanent fork). Rationale: it is the only evaluated donor with an Apple AIC + Samsung-UART + Apple sysreg machine that builds unmodified on both hosts and executes baremetal ARM64 payloads. TCG is the only backend available for this machine on either host (x86 host: cross-arch TCG; arm64 macOS host: HVF rejects EL2, M0-HVF-001). J274/T8103 used as the emulator profile (single CPU, synthetic ADT); J313 remains a separate board profile (no J313-specific device claims made).

### 2. Freestanding sentinel (positive)

Built an original freestanding payload (`qualification/emulated/payload/`) loaded through the real `darwin` Mach-O loader path (no-SPTM branch) with a lawful synthetic ADT (`qualification/emulated/tools/make_adt.py`, firmware-version `qemu-sptm` set by construction — the same string `dt_fixup` would write, without IPSW firmware). The guest proves, in order: UART output, CNTFRQ/CNVCT ticking, boot_args `CommandLine` + ADT `chosen/firmware-version` + `arm-io/uart0` reg parsing, AIC num-ints/idle-IACK, CNTHV→FIQ, qemuport0→AIC→IRQ with byte readback, final sentinel. Negative controls M0-EMU-006/007/008 pass on both hosts.

Two guest-side contract discoveries worth recording:

- EL2-resident code must set `HCR_EL2.IMO|FMO` (bits 4:3) or physical IRQ/FIQ target EL1 in QEMU’s `target_el_table` and stay pending forever while executing at EL2. This is correct architecture behavior, not an emulator bug; XNU-at-EL1 (the donor’s intended guest) never hits it.
- The EL2 virtual timer is `CNTHV_*_EL2` (`S3_4_C14_C3_0/1`), driven to the FIQ pin. `CNTV_*_EL0` accesses from EL2 alias to the EL1 virtual timer (`GTIMER_VIRT`), whose output is unconnected on this machine.

Modeled vs bypassed in this proof: modeled = CPU EL2 (single), AIC, 2×UART, CNTHV timer, Mach-O loader, boot_args/ADT placement. Bypassed = SPTM/TXM entirely (no `-sptm/-txm`), secure boot not tested, no DART/RTKit/IONPI devices, no virtio substitute I/O (socket chardev is the host test endpoint, not a guest device model).

### 3. Aura and Aurora Linux attempts (negative, exact)

Attempted on both hosts via the harness (`AURA_MACHO`, `LINUX_IMAGE` env), unmodified pinned artifacts, synthetic ADT:

- `aura.macho` (stage1 release zip, sha256 verified): QEMU aborts `Assertion failed: kc_exec_seg (../hw/arm/xnu_patch.c: kc_uses_mte: 102)`. The payload is `MH_FILESET` (filetype 12) with m1n1-style segments `_HDR/TEXT/RODA/DATA/PYLD` — no `__TEXT_EXEC`, so the XNU-oriented loader rejects it before any guest instruction. Post-iBoot handoff was therefore not reached; pre-iBoot bypass vs Aura execution cannot be distinguished on this loader, and no DT fixups were applied to force entry.
- `aura-boot.macho` (extra probe, not a frozen ID): passes `kc_uses_mte` (has `__TEXT_EXEC`) then aborts `Assertion failed: !info->has_mte (../hw/arm/xnuboot_sptm.c: arm_load_xnu_nosptm: 469)` because the no-SPTM loader path asserts MTE is unused while the payload contains LDG-pattern instructions. Proceeding would require the SPTM loader path with real SPTM/TXM firmware (excluded).
- Aurora Linux `Image` (7.4.0-aurora26 payload, sha256 verified; `CONFIG_ARM64_16K_PAGES=y` confirmed in payload `config`): same `kc_exec_seg` assert. `Image` is a PE/COFF EFI image (`MZ`), not Mach-O; the `darwin` machine has no ELF/PE/FDT boot path at all. Direct Linux boot, Aura→kernel, U-Boot chaining and full Laputa generation on this machine are therefore blocked at loader level, before any driver probe. No DT nodes were deleted and no drivers disabled to manufacture closure.

### 4. Bounded models decision

No new device models added. Evidence does not justify DART/RTKit-mailbox modeling inside this tranche: the loader block (item 3) prevents reaching real driver probes, and UART/AIC/timer contracts already pass. Per the stop rule, expansion stops here; receipts and harness are preserved for narrower contract tests if a future tranche targets specific driver-probe paths (e.g. AIC variants, tunnel UARTs) through the synthetic-ADT loader. Any future qemu-sptm patch should be minimal and sent upstream first (candidate: none identified in M0; the EL2 HCR finding is guest-side, not a patch).

### 5. Mesa AGX drm-shim (command-generation coverage only)

Pinned `mesa-aurora 6e98bc6` (AURORA tree; tarball sha256 verified against manifest). Findings:

- The shim lives at `src/aurora/drm-shim` (`libasahi_noop_drm_shim.so`, LD_PRELOAD, Linux-only per `docs/drivers/asahi.rst`), with a Meson `asahi` test suite (`run-shim.py` driven kick/vm-limits/g15-gate tests). It mocks the DRM UAPI: shader-command generation and CPU synchronization behavior only, explicitly not rendered pixels or kernel DRM coverage.
- Honeykrisp: no Honeykrisp-specific shim device/config exists in the Aurora shim at this pin (grep finds only AGX library mentions). The shim presents the Gallium Asahi device side; Honeykrisp support must not be claimed. A future tranche could test whether Honeykrisp’s probe path accepts the same noop UAPI, but that is unproven.
- Build attempt on threadripper (Alpine/musl): Meson configure succeeds after installing `spirv-llvm-translator-dev` (LLVMSPIRVLib gate via CLC). The shim library then fails to compile on musl, two ways depending on feature macros: without `_LARGEFILE64_SOURCE`, `src/drm-shim/drm_shim.h` uses unknown `off64_t`; with it, `src/drm-shim/drm_shim.c` redefines `fopen/open/stat/fstat/readdir` (musl LFS redirects collide with shim interposition). M0-MESA-001 = failed with log preserved. This is a small, well-scoped musl fix for lane C (conditional `off64_t`/LFS handling), not an M0 blocker.
- Generic fallbacks in the pinned kernel payload config: `CONFIG_DRM_VKMS` is not set, `CONFIG_DRM_VIRTIO_GPU=m`, `CONFIG_DRM_ASAHI=m`. VKMS would need a kernel config change (upstream-generic, belongs to lane A/C); virtio-gpu exists but the `darwin` machine has no virtio either. Apple DCP + AGX zero-copy remains native-only, unproven by M0.
- m1n1 DCP/RTKit trace exploration and Asahi AVD (Cortex-M3) firmware emulation were not started: without a Linux-bootable emulator or hardware traces, there is no endpoint to validate against in this tranche. Deferred with the proxy hardware-trace block below.

### 6. m1n1/Aura proxy and replay

Protocol (pinned m1n1 `90426cc`, `src/proxy.h`, `src/uartproxy.c`): framed requests (`0x01AA55FF` + `ProxyRequest{opcode,args[6]}` + rolling checksum `sum*31337 + (byte^0x5A)`, init `0xDEADBEEF`, final xor `0xADDEDBAD`), replies echo opcode with `status` (`0` OK, `-1` S_BADCMD for unknown ops, `proxy.c` default case). Host side is `proxyclient/` (Python).

Delivered: `qualification/replay/` — strict-order replay device, wire-frame checksum port, semantic virtual proxy, synthetic versioned fixture (`synthetic-t8103-v1.jsonl`, hand-authored lawful data; no hardware capture), and 9 checks covering happy path, recorded-error propagation, out-of-order rejection, args-mismatch rejection, unknown-opcode rejection (both harnesses), fault-injected read error, wire checksum corruption, and args-length bounds. M0-PROXY-001 = pass_replay on both hosts. This proves the harness mechanics only.

Blocked honestly: recording real traces requires m1n1/Aura running bare-metal on a dedicated Apple Silicon Mac under USB tether. The m1-max host here is a macOS development machine, not a bare-metal target, so no trace was recorded and no replay receipt claims hardware coverage. Replay remains `pass_replay`, never `pass_hardware`.

### 7. Capability matrix, costs, runner proof

This doc + receipts are the matrix. Runner proof: candidate (qemu-sptm + harness) executed to sentinel on hosted x86-64 Linux (TCG) and hosted arm64 macOS (TCG, HVF explicitly unsupported for this machine). No case was marked passed on unavailable hardware; unavailable-acceleration is `unsupported`, loader rejects are `failed`, not-run configurations are `untested` (Mesa on m1-max).

## Coherent lock derivation

`sources.lock` (schema 1) freezes the Aurora matched set from `aurora-silicon/alarm-aurora@e751ec18` `sources.json` (manifest sha256 `15bdb28c…98a35c4a`, 40 entries) plus emulator/oracle donors (qemu-sptm, darwin-vm, m1n1, laputa canonical pin). Core BSP entries — `kernel-aurora` (source + `7.4.0-aurora26` payload), `aura` (source + stage1 source/zip/members), `uboot-aurora`, `mesa-aurora` — were hash-verified by `tools/gen_sources_lock.py --verify-core` (all match manifest). Remaining manifest entries carry manifest sha256 with `source_verified=false`. J313 installer identity was located in `aurora-distributions` signed catalogs (`apple,j313`, `arch-gnome`, asahiInstallerTag `v0.9.2`); per-device firmware manifest derivation is an M2 gate and was not claimed in M0. Roadmap discovery pins superseded where the manifest differs (kernel `19fb5b8`, aura `f9939cd`, mesa `6e98bc6`, uboot `e421014`); mesa roadmap pin `23605536` is the `aurora-wip` branch superseded by the manifest’s `6e98bc6`.

## Measured costs (this tranche)

From committed receipts (per-case `duration_s`): full emulator happy path ≈ 2.1 s (threadripper) / 1.4 s (m1-max) guest-run wall clocks under TCG; negative bad-UART window 13.1 s / 12.7 s (harness deadline-dominated); AURA/LINUX loader rejects ≈ 1.3–2.0 s; replay suite 0.54 s / 0.20 s; Mesa attempt 7.7 s to compile failure (configure excluded, run separately). QEMU builds completed in minutes (parallel ninja; exact build wall-clock not receipted — build is M0-BUILD-001 artifact proof only). Donor downloads for hash verification: kernel payload tarball 82 MB, Mesa tarball and kernel source streamed for hashing. No performance claims are made from these numbers beyond “TCG sentinel-class workloads are seconds, not minutes.”

## Next investment decision

1. Do not expand the SoC emulator in M1. The loader mismatch is structural; adding DART/RTKit models cannot be exercised until a Linux-capable boot path exists, which is a loader project, not a device-model project.
2. M1 (virtual ARM64 desktop on generic `virt`, EL1 guests) is unblocked by M0: HVF/KVM acceleration is viable there, and the lock + harness patterns (receipts, negative controls, synthetic fixtures) transfer directly.
3. M2 can consume `sources.lock` core set as-is.
4. Lane C owns the small musl drm-shim patch; re-run `qualification/emulated/run-mesa.sh` after it.
5. Hardware proxy traces wait for a dedicated tethered M1 (M3 infrastructure, lane F). Until then replay stays synthetic-only.
6. Revisit a Linux-bootable Apple machine only with a separate owner decision scoped as “ELF/FDT loader + AIC/DART/PMGR minimal set,” estimated as its own tranche, not an M0 continuation.

## Reproduce

Prereqs: clang, python3 (+`mako`/`packaging` only for the Mesa case), meson/ninja (Mesa case) must be on `PATH`; harness scripts prepend only `$HOME/.local/bin` and the sbin directories. Clone donors into `.work/src/` (ignored scratch):

```sh
git clone --filter=blob:none https://github.com/jprx/qemu-sptm .work/src/qemu-sptm
git -C .work/src/qemu-sptm checkout bad6336fb24211f8c4e8e946c259bd5b12417340
# Linux x86-64:  PYTHON=/usr/bin/python3 ../configure --target-list=aarch64-softmmu --disable-werror --disable-docs --disable-gtk --disable-sdl --disable-vnc --disable-spice --disable-curses --disable-slirp && ninja -j$(nproc) qemu-system-aarch64
# macOS arm64:  PKG_CONFIG_PATH=/opt/homebrew/lib/pkgconfig ../configure ... --disable-pvg && ninja -j$(sysctl -n hw.ncpu) qemu-system-aarch64
sh qualification/emulated/run-m0.sh            # EMU + HVF probe + vendor attempts (blocked receipts without env artifacts)
sh qualification/replay/run-m0-replay.sh       # replay suite
sh qualification/emulated/run-mesa.sh          # Mesa shim attempt (needs .work/src/mesa-check, meson, ninja)
python3 tools/gen_sources_lock.py --verify-core --out sources.lock
```

Vendor attempts: download `aura-1.0.0b23-stage1.zip` and `kernel-dist-7.4.0-aurora26.tar.xz` per `sources.lock`, verify sha256, then run the harness with `AURA_MACHO=<aura.macho> LINUX_IMAGE=<Image>`.
