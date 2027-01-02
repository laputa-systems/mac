Prefix: MAC
Next: 5

Open work for the Apple Silicon Laputa qualification. [Roadmap](docs/roadmap.md)
owns direction and milestone sequencing; this file owns bounded work.

### MAC-1 · P2 · Adopt Buildlib checkpoint restore for eligible virtual desktop qualification

- **Area:** Qualification · virtual desktop
- **Where:** docs/vm-checkpoints.md; qualification/virtual/run-terminal.xsh; docs/m1-m2.md; docs/roadmap.md; Laputa system/qemu.xsh run_test and guest proof handshake (external)
- **Problem:** Every eligible virtual desktop proof repeats a full cold boot, init, seatd, compositor and session startup under TCG. The terminal, kiosk, Workstation and XTTY runs each carry Laputa's 180 s proof deadline, and the kiosk once hit its 60 s Play timeout; admission also serializes TCG sessions across worktrees with ~/.s/mac-session.lock. Buildlib is designing content-addressed, immutable, prebooted VM checkpoints with an isolated writable overlay per test, and mac has no consumption path or identity, isolation and evidence contract for them. Upstream Tabphone reports 45.4x on an M4 Max, not reproduced here. All eligible proofs run inside Laputa's system/qemu.xsh run_test, so mac cannot swap in a restore from its own runner. QEMU's virtio-gpu migration state covers 2D resources and scanouts only, while kiosk and Workstation use the virgl device. The kiosk ready marker also follows its keyboard, broker, application and scanner checks, so restoring there would skip them.
- **Recommendation:** After Buildlib publishes the shared checkpoint module described in laputa-systems/buildlib#204, prototype terminal and XTTY (2D virtio-gpu) first on Threadripper and `sentry` with a disposable store. Add the one-line RESUME/RESUMED freshness handshake to Laputa's terminal, XTTY and Workstation proofs and an explicit default-off checkpoint opt-in to Laputa's run_test. Add a checkpoint option to qualification/virtual/run-terminal.xsh only after the restored run passes the same proof checks and the negative controls, and keep a required cold-boot arm in CI. Prototype Workstation for virgl restore; kiosk also needs a new pre-check barrier in Laputa's proof. Keep kiosk and Workstation cold until those are proven, or record the refusal. Keep run-page-size, run-startup, run-modules, run-cpu-domain, run-state, run-diagnostic, emulated boot-chain and installer tests cold and reject the option. Label restored receipts with a distinct backend and record cold and restored elapsed times on both hosts, including host shader cache state.
- **Acceptance:** Buildlib's interface provides identity over kernel, generation, machine model, CPU configuration, emulator binary, page size, initrd, kernel cmdline and disk digests, plus refuse-before-run checks, per-test overlay isolation, a prebarrier.log separate from the fresh console log and a RESUME/RESUMED handshake. Restored terminal and XTTY runs pass the same checks as cold runs on both hosts and report the same generation and page size; a restored Workstation run passes its post-barrier checks if virgl restore is proven. A wrong kernel, generation, page size or emulator binary, a missing checkpoint, a tampered checkpoint and a missing or mismatched RESUMED each refuse. Two concurrent restores pass independently with different RNG output and a current clock, immutable checkpoint and base disk digests stay unchanged, and stopping the supervisor leaves no QEMU process or partial publication. Cold-only runners reject the option and still boot cold. Cold and restored elapsed seconds are recorded for both hosts, with kiosk and Workstation either qualified or documented as refused, including kiosk's pre-check barrier requirement.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** external: Buildlib shared checkpoint interface, external: Laputa run_test checkpoint opt-in

### MAC-2 · P2 · Boot and recover installed ARM64 generations on one disk

- **Area:** J313 qualification
- **Where:** qualification/hardware/diagnostic-init.xsh, qualification/virtual/run-diagnostic.xsh, qualification/virtual/run-state.xsh, docs/m1-m2.md
- **Problem:** The diagnostic root is a chroot. Host activation and the separate XFS test cannot establish installed rollback. Laputa da200857 docs/INSTALLER.md limits activation to x86_64. Its bare BOOTAA64.EFI selects only LAPUTA_ROOT. Laputa branch feat/arm64-generations (0bda5ec6) adds the slot-aware loader. Under HVF with edk2 its install proof passes, and so do activation, confirmation, rollback, the fallback power cut and the panic case. A hung kernel does reset, but the PL011 console loses the watchdog message, so the proof now accepts the reset itself. That version of the proof has not finished a run.
- **Recommendation:** In Laputa, merge master, build qemu-maintained for aarch64 and a second one whose kernel has another release suffix, then run make installer-qemu-test, installer-generation-test with SECOND_BUNDLE, and installer-update-test. On macOS put mkfs.ext4 from e2fsprogs on PATH and point QEMU_SYSTEM_AARCH64 at a prefix whose share/qemu holds edk2-arm-vars.fd, which Homebrew names edk2-aarch64-vars.fd. Run the x86_64 proofs too, then open the Laputa PR for the owner to review. Before native use, establish whether the Apple U-Boot keeps BootNext across a restart, give the BSP kernel the early software watchdog, and add laputa-efi-stub to the XTTY profiles. Then consume the qualified Laputa ARM64 installed loader and activation path. Bind both root slots, ESP and state to one disposable disk. Keep the diagnostic observer out of the installed boot.
- **Acceptance:** Cold boot the installed disk and attest PID 1, immutable root and state device. Confirm a healthy update from the guest. Withhold confirmation on another update and prove automatic rollback, retained state and unchanged source images. Refuse a foreign state partition and wrong receipt. Bind the dedicated collector key to the active slot receipt before SSH starts on upgrade and fallback. Refuse the inactive receipt without resetting state.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** external: Laputa feat/arm64-generations qualified and merged

### MAC-3 · P2 · Requalify the restricted collector on the maintained ARM64 generation

- **Area:** J313 qualification
- **Where:** qualification/installer/run-generation.xsh, qualification/hardware/collector.xsh, qualification/virtual/run-collector.xsh, docs/j313.md
- **Problem:** The restricted OxiSH release passed real SSH in an isolated ARM64 guest. The maintained manifest 1eea4ec5 predates the server restriction and fails the new binary identity gate. Branch feat/j313-maintained-oxish pins Laputa bd8eece8. Two stagings of its bundles were identical and run-diagnostic passes, tampering included. run-state passes with --disk-sha. Laputa da200857 cannot compose the image, because it refuses the static oxish-0.2.0-3 binary.
- **Recommendation:** Resume on that branch. The bundles are in ~/.local/share/mac/j313/bd8eece8 and the BSP inputs in ~/.local/share/mac/j313/4df25b4 on Threadripper; run-generation.xsh holds their digests. Stage them and build the diagnostic bundle as docs/m1-m2.md describes, then run run-ssh.xsh until its refusals and repeat pass. On macOS it needs a case-sensitive TMPDIR, because the kernel source has names that differ only in case. Rerun run-state without --disk-sha, with the execute bit kept on the extracted libc and mkfs.xfs, then the XTTY and collector runs. Update the pins in docs/m1-m2.md and docs/j313.md. Build with a fresh dedicated public key, replay the state and health controls and repeat the SSH contract on the unmodified maintained generation with an independently pinned host key. Coordinate receipt-specific command selection on persistent state with MAC-2. The current strict comparison refuses a slot change.
- **Acceptance:** A real SSH session returns the exact observation. Reject a different key, command or digest, shell, PTY, SFTP, agent, X11 and both directions of port forwarding. Confirm no side effects and reject a changed host key.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** none

### MAC-4 · P2 · Qualify an external J313 boot and recovery with the restricted collector

- **Area:** J313 qualification
- **Where:** docs/j313.md, qualification/hardware/run-tether.xsh, qualification/hardware/diagnostic-init.xsh
- **Problem:** Tether mode now leaves the diagnostic guest running after PID 1 verification. The default root probe still searches VirtIO partitions. Neither the isolated SSH fixture nor the modeled board demonstrates external recovery or native hardware.
- **Recommendation:** Before connecting hardware, rehearse the installed boot without the poweroff observer, explicit external root selection and isolated networking. Follow the authorized RAM boot and external recovery ledger in order.
- **Acceptance:** Retain the donor baseline, board identity, hashes, fresh serial and collector evidence, login and confirmed fallback on disposable external media. Record each remaining hardware row separately. Leave internal storage and boot policy untouched.
- **Fix with:** none
- **Effort:** L
- **Blocked by:** MAC-2, MAC-3, hardware: J313 with an independently authorized development boot path and external recovery media
