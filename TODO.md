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
- **Problem:** The diagnostic root is a chroot. Host activation and the separate XFS test cannot establish installed rollback. Laputa fc53169b docs/INSTALLER.md limits activation to x86_64. Its bare BOOTAA64.EFI selects only LAPUTA_ROOT.
- **Recommendation:** Consume the qualified Laputa ARM64 installed loader and activation path. Bind both root slots, ESP and state to one disposable disk. Keep the diagnostic observer out of the installed boot.
- **Acceptance:** Cold boot the installed disk and attest PID 1, immutable root and state device. Confirm a healthy update from the guest. Withhold confirmation on another update and prove automatic rollback, retained state and unchanged source images. Refuse a foreign state partition and wrong receipt.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** external: Laputa ARM64 installed generation selection and activation qualified on two slots

### MAC-3 · P2 · Restrict the tether identity to the J313 collector

- **Area:** J313 qualification
- **Where:** qualification/hardware/first-boot.document, run-tether.xsh, run-j313.xsh, docs/j313.md
- **Problem:** The fixture seeds probe over DHCP. The tether requests laputa at a fixed address. Laputa pins ssh-build 14ef69a2 whose login mode accepts shell, exec, PTY and SFTP. A client flag cannot constrain a dedicated key on the server.
- **Recommendation:** Use a qualified OxiSH forced command with a fixed receipt and no shell interpretation. Provision one matching dedicated account and public key offline, pin the host key, and prove PID 1 visibility and the isolated link. Keep fixture credentials separate.
- **Acceptance:** A real SSH session returns the exact observation. Reject a different key, command or digest, shell, PTY, SFTP, agent, X11 and both directions of port forwarding. Confirm no side effects and reject a changed host key.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** external: Laputa ships a qualified OxiSH collector restriction

### MAC-4 · P2 · Qualify an external J313 boot and recovery with the restricted collector

- **Area:** J313 qualification
- **Where:** docs/j313.md, qualification/hardware/run-tether.xsh, qualification/hardware/diagnostic-init.xsh
- **Problem:** The diagnostic observer powers off the guest after serial collection. The default probe searches VirtIO partitions. Neither the modeled board nor the desktop captures demonstrate J313 hardware or external recovery.
- **Recommendation:** Before connecting hardware, rehearse the installed boot without the poweroff observer, explicit external root selection and isolated networking. Follow the authorized RAM boot and external recovery ledger in order.
- **Acceptance:** Retain the donor baseline, board identity, hashes, fresh serial and collector evidence, login and confirmed fallback on disposable external media. Record each remaining hardware row separately. Leave internal storage and boot policy untouched.
- **Fix with:** none
- **Effort:** L
- **Blocked by:** MAC-2, MAC-3, hardware: J313 with an independently authorized development boot path and external recovery media
