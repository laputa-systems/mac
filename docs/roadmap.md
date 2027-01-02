# Apple Silicon Laputa — roadmap

This file holds the plan and the only handoff. "Resume the roadmap"
means continue from **Status**. The [backlog](../TODO.md) owns tickets.

## Status

- **State:** paused 2027-01-02 by the owner. The fleet catalog has `mac`
  as Tier 2, demand-driven. Resume when a fleet consumer needs it or the
  owner asks. No physical installation, internal disk or boot-policy
  change is authorized.
- **Accepted:** `main` at `c315a5d`, with CI green. It covers M0.2, the
  XTTY matrix and the isolated collector test.
- **Parked, MAC-2:** Laputa branch `feat/arm64-generations` at `0bda5ec6`.
  The hang, stall, loader-cut, update and x86_64 proofs have not passed.
  Retry after merging Laputa `master`, which conflicts in
  `tests/system/graphics_closure.xsh`.
- **Parked, MAC-3:** branch `feat/j313-maintained-oxish` at `885822d`.
  `run-ssh.xsh` has not passed beyond its first boot. Its state reader
  lacked modules that the last commit adds. Retry needs no upstream change.
- **Not started:** MAC-1 waits for Buildlib. MAC-4 waits for MAC-2, MAC-3
  and the owner's choice of J313 and recovery disk.
- **Next:** finish MAC-3, then MAC-2. First command:
  `git switch feat/j313-maintained-oxish`, then follow MAC-3.

## Architecture and boundaries

Canonical Laputa owns the desktop, packages, init, PM, generation/activation and generic OS behavior. This repository owns Apple-specific source locks, BSP recipes, firmware provisioning, boot handoff, platform profiles, recovery-safe installer adapters and qualification. Upstream Aurora/Asahi remain the hardware donors. Buildlib owns shared VM/test orchestration; Darling action owns Darwin ABI compatibility. Reuse the canonical generation and proof harness, never clone the OS or fork the desktop. Fix generic failures upstream. Initially use Aura + U-Boot/UEFI and the coherent Aurora Linux/Mesa/firmware contract; retain macOS/recovery. Alpine/musl-compatible Linux ABI, XSH-first glue, XFS state as in canonical Laputa, Wayland-only, ALSA-only, no systemd/D-Bus/X11 runtime. Preserve safety services, not desktop baggage.

## Existing evidence and source candidates (2026-12-28)

These immutable revisions are discovery snapshots, not an asserted coherent release lock. In M0 derive and freeze a tested matched release set from Aurora packaging and device manifests (kernel/DTB/bootloader/Mesa/UAPI/firmware version/installer/U-Boot), with source and artifact SHA256, licensing and provenance. No floating production inputs.

| Source | Starting revision | Use |
|---|---|---|
| [Laputa](https://github.com/laputa-systems/laputa/tree/da2008572ae499ae26b98cb016296a5a27863647) | da2008572ae499ae26b98cb016296a5a27863647 | canonical generation/QMP proof |
| [Aura](https://github.com/aurora-silicon/aura/tree/ecbbee14a49d85ec666b3f0e86707a012b05c930) | ecbbee14a49d85ec666b3f0e86707a012b05c930 | boot, proxy |
| [Aurora Linux](https://github.com/aurora-silicon/linux/tree/7c2a49d8ac1d83b06cc109d49b35351461136626) | 7c2a49d8ac1d83b06cc109d49b35351461136626 | Apple drivers |
| [Aurora Mesa](https://github.com/aurora-silicon/mesa/tree/23605536fbee3ca36c306a9ccc1a4a3029dd099c) | 23605536fbee3ca36c306a9ccc1a4a3029dd099c | AGX, DRM shim |
| [m1n1](https://github.com/AsahiLinux/m1n1/tree/90426ccbd32c8b1b734a3f51fb1acb5187c971f1) | 90426ccbd32c8b1b734a3f51fb1acb5187c971f1 | development proxy/trace oracle |
| [qemu-sptm](https://github.com/jprx/qemu-sptm/tree/bad6336fb24211f8c4e8e946c259bd5b12417340) | bad6336fb24211f8c4e8e946c259bd5b12417340 | primary machine-emulation donor to evaluate |
| [darwin-vm](https://github.com/jprx/darwin-vm/tree/edfc19433da8d04d5927a7b1932acce4034f307c) | edfc19433da8d04d5927a7b1932acce4034f307c | donor boot/ADT tooling; verify actual submodule pin too |
| [Darling action](https://github.com/laputa-systems/action-macos-27-emulated/tree/8819e6078b238c6871c0435528e074a67dda0bc9) | 8819e6078b238c6871c0435528e074a67dda0bc9 | optional qualified Darwin provisioning CLI only. Keep it outside the BSP and Linux desktop graphs |

## M0: headless BSP feasibility (first-class, not deferred)

Status 2026-12-28: executed. Capability matrix, device inventory, recorded vendor attempts and next-investment decision: [m0-feasibility.md](m0-feasibility.md). Machine-readable receipts: `qualification/emulated/receipts/<host>/`. Coherent lock: `sources.lock`. Verdict: qemu-sptm `darwin` machine proven under TCG on Linux x86-64 and macOS arm64 for UART/AIC/timer/ADT contracts; HVF unsupported for this EL2 machine; Aura/Linux payloads blocked at the XNU-oriented loader (exact assertions in the matrix). No full-SoC investment recommended without a separate owner decision.

Do not assume a full Apple SoC emulator is impossible. qemu-sptm has a Darwin machine, Apple CPU registers, SPRR/GXF, UART/FIQ and simplified AIC/AMCC/SEP models. darwin-vm reports M1 Mac mini T8103 root shell; no graphics/peripherals, no multicore in qemu-sptm README, no DART, no faithful PAC/lockdown. It is XNU-oriented and not established to run Aura/Linux. PureDarwin [T8103](https://puredarwin.org/handbook/targets/t8103-m1.html) reports an external emulator boot, not independently verified or assumed same implementation. Survey its emulator provenance and related iPhone/Apple QEMU forks; select reusable device models by real driver-contract fit and licensing, not README boot claims. Do not conflate QEMU virt/vmapple, Darling, and SoC models.

Execute a bounded feasibility tranche (initially at most 10 engineering days; no open-ended fork):
1. Inspect pinned qemu-sptm machine/device/CPU/reset/boot implementations and actual Linux T8103 driver register/IRQ requirements; inventory exact missing devices and semantics. Compare upstream QEMU and older Apple SoC donors; select qemu-sptm as first experiment, not permanent fork by default. Record TCG vs KVM availability; no assumed acceleration.
2. Build emulator from source on Linux; boot an original freestanding ARM64 payload and emit serial sentinel using the Apple UART and CPU exception paths. Then exercise AIC interrupts/timers, boot arguments/ADT and memory map with positive and deliberate negative controls. Use lawful synthetic ADT and public Linux DTs; no proprietary firmware prerequisite. Start J274/T8103 if donor is already wired for it; J313 board profile is separate.
3. Attempt unmodified pinned Aura open payload with synthetic post-iBoot handoff; distinguish pre-iBoot bypass from Aura execution. Test DT selection/fixups and handoff. Attempt direct pinned Aurora Linux + 16 KiB kernel + minimal Laputa initramfs with serial proof separately. Then attempt Aura -> kernel, optionally U-Boot, and actual Laputa generation. Record exact kernel probes and driver bind paths; do not delete nodes or disable failures and call it native closure. Explicitly mark modeled vs bypassed devices, single CPU, virtio substitute I/O. Full Apple secure boot is not tested.
4. Add only bounded high-value models as evidence justifies (AIC, timers, UART, DART/RTKit mailbox if tractable). Exercise real driver probe/timeout/error paths using synthetic endpoints and captured lawful traces; validate against reference hardware when available. Avoid GPU/firmware full simulation as an initial requirement. Stop expansion if serial/boot or meaningful driver coverage cannot be reached within budget; preserve receipts and use narrower contract harnesses rather than silently substitute generic virt. Bring promising patches upstream or keep minimal reviewed downstream diff.
5. Independently assess Mesa's documented [Asahi drm-shim](https://docs.mesa3d.org/drivers/asahi.html#drm-shim-linux-only): run AGX shader compiler/unit/shader-db tests on Linux using the no-op DRM UAPI. This is command-generation coverage, NOT rendered GPU pixels or kernel DRM coverage. Check Honeykrisp shim support at selected pin before claiming it. Evaluate VKMS and virtio/virgl/llvmpipe for generic KMS, screen and Wayland tests; actual Apple DCP + AGX zero-copy is native-only until independently proven. Explore m1n1 DCP/RTKit traces and Asahi AVD Cortex-M3 firmware emulation ([report](https://asahilinux.org/2026/06/progress-report-7-1/)) for narrow protocol/firmware tests, not full SoC parity.
6. m1n1/Aura proxy is the physical oracle: [user guide](https://asahilinux.org/docs/sw/m1n1-user-guide/), [tethered boot](https://asahilinux.org/docs/sw/tethered-boot/), [hypervisor](https://asahilinux.org/docs/sw/m1n1-hypervisor/). It runs on the Mac, passes through real hardware, traps/emulates selected operations and traces MMIO/firmware messages over USB. Host can be Linux on any architecture. Use traces to seed deterministic, versioned offline protocol fixtures; replay is a new harness, not an existing complete simulator. Require strict order, bounds, error injection, unknown-op rejection, no hardware claims from replay.
7. Produce capability matrix with source/evidence, exact test IDs, measured runtime/cost, gaps and next investment decision. Prove candidate on actual hosted ARM64 runner (TCG fallback explicit, not hidden); hardware unavailable is blocked, not failed or passed. M0 can conclude with useful partial BSP coverage. No full SoC rewrite without a separate owner decision.

## Historical implementation lanes

These describe ownership during development. Resume only from the
[backlog](../TODO.md). Leave desktop, browser, installer and checkpoint
development upstream. Keep Chromium builds and broader SoC modeling paused.

Coordinator owns artifact/receipt schemas, locks, profile interface, dependency graph and integration. One writer per shared module; use usr orchestration/worktrees; small tested merges and independent verifier. Bootstrap shared interfaces once, then parallelize. No mandatory M0 emulator success for other lanes.
- A: canonical ARM64 workstation. Start from Laputa docs/QEMU.md, system/qemu.xsh, Buildlib vm.xsh, existing qemu-maintained and tinyland/ghostty/browser/audio/venus/workstation profiles. Resolve x86-only Play in canonical graph without weakening existing gates; implement ARM64 workstation equivalent, including 16 KiB kernel test profile, exact generation, xinit, seatd, input, terminal/browser, screenshots, clipboard, keyboard/gestures, audio virtual sinks, restart and privilege denials. Probe KVM/render-node availability; use separate software/TCG fallback labels. Real 16 KiB page size verified at runtime; exercise XSH/crabc/JITs and other consumers.
- B: BSP package recipes and source lock. Build Aura stage1/2, U-Boot, kernel+DTBs, modules, firmware manifests and boot bundle on Linux ARM64; verify DT bindings, config and dependencies, checksums/reproducibility and signed provenance. No independent distro.
- C: Mesa musl packaging, AGX shader/compiler and DRM shim, DMA-BUF/modifier contracts and generic headless visual tests. Native AGX/DCP required for graphics execution and direct scanout claims. Reuse Tinyland; damage/idle/no needless polling, direct scanout and overlays later measured natively.
- D: installer/provisioner. Adopt verified Aurora/Asahi installer and UEFI-only chain initially; adapter for canonical Laputa root/state generation. Model APFS/GPT plans on disposable fixtures, test idempotence, failure/rollback, refusal of destructive writes. Optional qualified Darling CLI on exact pin; APFS, kmutil, boot policy, firmware extraction and recovery remain authorized native checks. Never run standard destructive whole-disk Laputa installer against real Apple disk.
- E: input/peripheral contracts, ALSA and safe DSP, firmware/calibration inventory, power policies. Use recorded/synthetic evdev, HID, sysfs, ALSA loopback and protocol fixtures. Internal speakers disabled until physical calibrated protection qualified, fail closed if missing daemon/calibration. No premature replacement of safety-critical donor code.
- F: qualification infrastructure. Canonical case manifest, differential and negative tests, immutable receipts, cross-runner CI and native hardware-in-loop contract. Develop isolated Linux host + USB tether + SSH/Tailscale supervisor for a dedicated M1; no real device access on untrusted PRs, no secret leakage, physical recovery and hard hangs explicit. A remotely controlled physical target is headless operation, not emulation.

## Milestones and gates

M0 donor/contract preflight as above. M1 virtual ARM64 desktop: immutable generation, screenshot/input proof, services, browser, audio fixture, 16 KiB portability, recovery and negative tests; upstream generic fixes. M2 reproducible Apple bundle + emulated/replay proof as feasible: tested matched donor lock, DT/config verification, per-device firmware manifest, installer dry-run and rollback, no hardware-only claim. M3 first physical J313 boot via proven boot chain: console/SSH, disk, Wi-Fi, input, correct generation, safe rollback; tethered logs. M4 native desktop: AGX hardware render + DCP scanout, qualified canonical terminal and browser, multi-touch, USB-C, brightness, battery, audio protection, sleep/wake; actual native test IDs and results. M5 automated native qualification: power and idle comparisons on same device with stock Aurora and macOS, crash/recovery, upgrades and repeatability; distribution only after recovery and release gates. Extend J274 and M1 Max only after explicit board profiles; other SoCs not inferred from M1.

## Executable policy and acceptance

Adopt fleet Buildlib/Kache/Forge/crabc for every applicable build/ABI, with structured narrow exceptions (kernel/freestanding/foreign libc/host tooling where genuinely inapplicable) plus rationale and executable CI enforcement; never force crabc into unsupported kernel or macOS ABI. XSH first-party glue, retain donor implementation languages initially. Reuse fleet tools/actions locks and registries. Pin every source and artifact, verify hashes, record licenses/SBOM/source offers; no proprietary Apple firmware/SDK/macOS content published or cached publicly. Fixture collection must be lawful and redacted. Darling license and compatibility gates remain separate.

Canonical test IDs freeze at each epoch; per-case receipt includes exact source revisions, artifact hashes, backend, hardware model or virtual machine, kernel config/page size, fixture digest, outcome and logs. Distinct pass_build, pass_virtual, pass_emulated, pass_replay, pass_hardware, blocked, unsupported, failed, untested; no cross-credit or hidden fallback. Missing/duplicate IDs, wrong artifact, unexpected skip, fake sentinel and negative controls must fail CI. New evidence expands coverage rather than silently changing denominator. All admitted applicable cases must pass in their own environment before promotion, with independent review and no accepted regression. Performance exploratory until correctness; no arbitrary completion percentages. Do not promote production Laputa until M5.

Initial layout: docs/roadmap.md, sources.lock (after coherent M0 lock), policy/, bsp/{aura,u-boot,kernel,mesa,firmware}/, devices/j313/, profiles/, installer/, qualification/{virtual,emulated,replay,darwin,hardware}/, fixtures/, build.xsh, CI. Add only as implemented; no empty scaffolding for its own sake.

## Current qualification and open work

- The unmodified [Darwin TCG experiment](m0-1-trampoline.md) boots
  locked Aurora to PID 1 on both development hosts. AIC timer counts
  are nonzero. The separate Aura handoff reaches Stage 1 payload
  discovery. Development and Stage 2 both stop on the ECPU P-state
  register. The opt-in [M0.2 chain](m0-2-chain.md) runs Stage 2 through
  U-Boot to Aurora and XSH. The immutable terminal root reaches the
  xinit scanner and answers a fixed serial request via its initramfs
  observer. The separate [disk and login test](m0-2-chain.md#disk-backed-boot-and-interactive-serial-login)
  boots the unmodified GPT image read-only over synthetic VirtIO on both
  16 KiB kernels. A disposable account runs an interactive serial command
  and logs out. The [emulator-only U-Boot](m0-2-chain.md#discover-the-disk-from-u-boot)
  can also read Image and initrd from a generated FAT partition on both
  kernels. Adopt [XSH's prompt fix](https://github.com/laputa-systems/xsh/pull/1814)
  in a verified generation before retiring the fixture guard.
  [Configured Stage 1](m0-2-chain.md#stage-1-storage-boundary)
  reaches the missing ANS controller. Apple storage discovery and Stage 2
  loading from the ESP remain open. Keep device additions tied to an
  observed boot need.
- The [standalone ARM64 terminal](m1-m2.md) passes under
  HVF and TCG. Both Aurora kernels also pass the terminal on 16 KiB
  pages under TCG. Keep [the page-size negative control](virtual-page-size.md) and
  retain the original kiosk and Workstation gates. The ARM64 kiosk passes
  on three kernels. The [68-package Workstation](m1-m2.md) passes on
  Laputa's 4 KiB kernel with local Play and Chromium builds. Verify
  published Play and Crabc/XSH inputs before adoption. Preserve the
  Chromium artifacts and existing Workstation and browser checks as
  reference coverage. PDF capture and DevTools attachment under TCG
  remain open there. No new Chromium builds for Apple qualification.
- Laputa switched Workstation to XTTY in `90a9980b`. Keep the
  [experimental evidence](m1-m2.md#experimental-xtty-session) and
  independent Ghostty oracle. Crabc #161 (startup) and #162 (pthread
  stacks) are released as `82def1ec`; an XTTY built with Forge from
  that sysroot passes [startup on all three kernels](virtual-page-size.md#compare-arm64-executable-startup)
  with 16 KiB-aligned RELRO. The published ARM64 binary still predates
  the fixes and exits 127 on both Aurora kernels, as does the
  68c0a7d5-pinned XSH release. The runtime probe against `82def1ec`
  exposed hardcoded 4096-byte `sysconf`/`getpagesize` in Crabc;
  [#163](https://github.com/joshuarli/crabc/pull/163) fixes it and
  `release-9e3b3d6c` passes the probe on all three kernels. XSH
  ([#1824](https://github.com/laputa-systems/xsh/pull/1824)) and XTTY
  ([#13](https://github.com/laputa-systems/xtty/pull/13)) pins moved to
  `9e3b3d6c`. XTTY
  [release-25e73d1](https://github.com/laputa-systems/xtty/releases/tag/release-25e73d1253f199e799e541c5b35470f39484c6c9)
  is published (DMG built on the M1 Max host; Linux tarballs from the
  `9e3b3d6c` sysroots, aarch64 startup-validated 3/3) and Laputa's
  recipe pin follows in
  [#329](https://github.com/laputa-systems/laputa/pull/329). The XSH
  release `a8516f74b` on `9e3b3d6c` is cut and
  [startup-qualified 3/3](virtual-page-size.md#compare-arm64-executable-startup)
  with 16 KiB-aligned RELRO (digest `87a9094a…`); cutting it first
  needed the release-build fixes in
  [#1837](https://github.com/laputa-systems/xsh/pull/1837). Arabic pixel failure is waived by the owner;
  font distribution stays a Laputa follow-up. Verify runtime RELRO
  independently of load alignment (16 KiB common page size). The
  canonical `d394e9a9` generation ([XTTY matrix](m1-m2.md#experimental-xtty-session))
  passes 4 KiB and both 16 KiB Aurora kernels with the explicit
  missing-glyph waiver and the same screenshot hash. Follow
  canonical adoption of native Manganese/Vanadium, Play, View and img.
  Keep BSP and hardware work independent of browser readiness. Do not
  expand AGX, DCP or SMC emulation without a separate decision.
- [Shared VM checkpoints](vm-checkpoints.md) scope an opt-in restore for
  the eligible terminal, XTTY, kiosk and Workstation runs. Buildlib owns
  the content-addressed store and identity; each test gets an isolated
  writable overlay. Kiosk and Workstation wait on proof that QEMU can
  save and restore virgl state. Fresh-boot, installer and boot-chain
  tests stay cold. No checkpoint has been measured here; physical
  hardware and Apple GPU gates remain open.
- [Kernel fidelity](kernel-fidelity.md) requires the distribution's
  Rust configuration, toolchain, board DTBs and complete signed module
  inventory. Repacking identical signed files is deterministic. Fresh
  builds still generate separate signing keys. The GPU modules require
  fan control through macsmc-hwmon and CPU frequency registration. The
  stock synthetic T8103 lacks a CPU performance domain. M0.2 supplies
  one for a separate driver test. Keep thermal controls intact and
  qualify SMC ownership and GPU device behavior on hardware.
- The [Mesa musl runner](../qualification/emulated/mesa.md) checks the
  shim and AGX3 compiler. GCC and Clang pass all 3,208 cases on x86_64
  with the scalar channel patch. Retest the unpatched donor with both
  compilers before retiring the patch. The [ARM64 runtime](../bsp/mesa/README.md)
  opens a GBM-backed GLES context with a test shim. The maintained root
  now carries canonical Mesa. Native AGX rendering remains open.
- [The reims-vgpu protocol review](reims-vgpu-review.md) read the public
  design at `80f07abc2815…` (2026-12-30). It is a macOS-guest virtual
  GPU, not an AGX model, so it changes no part of the Mesa DRM shim,
  virtio graphics or physical qualification strategy. Its measured
  first-boot shader cache informs cold-boot and checkpoint timing.
- Use the [J313 rehearsal](j313.md) before physical work. Keep the
  [installer](m1-m2.md) fixture-only. Verified terminal and
  kiosk images now exercise activation and fallback. The
  [integrated diagnostic candidate](m1-m2.md#assemble-the-integrated-diagnostic-candidate)
  joins the diagnostic initrd, `boot.json`, firmware binding, ESP disk
  and XFS state into one exercised artifact set. The maintained XTTY
  profile now includes the canonical OxiSH SSH service, firewall and
  `mesa-aurora` package in Laputa #384 and #387; the guest seeds state,
  reports health and confirms a host activation upgrade in QEMU. The
  [restricted collector](j313.md#isolated-collector-regression) uses
  ssh-build #68 and Laputa #403. Requalifying the maintained image,
  the transition from diagnostic chroot to an installed root, APFS free-space discovery,
  disposable guest installation, recovery and native boot policy remain
  open. Retain all input, audio safety and physical testing gates above.
- Hosted amd64 and arm64 Linux run the emulators, qualify bootloader
  builds and DTBs, and verify the complete signed donor inventory.
  Keep Threadripper primary for full builds and compare hosted results
  against the same kernel configuration and packaging checks.
