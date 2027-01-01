# J313 readiness handoff (2027-01-01)

Keep the Tier 2 campaign paused at the software gates. No physical
installation, internal disk change or boot-policy change is authorized.
The [backlog](../TODO.md) owns open work in this repository.

## Evidence at main `713bd60`

- [#32](https://github.com/laputa-systems/mac/pull/32) qualified the
  [XTTY matrix](m1-m2.md#experimental-xtty-session) on generic 4 KiB
  Linux and both 16 KiB Aurora builds. All captures matched. The
  missing Arabic glyphs remain waived under LAP-230.
- [#33](https://github.com/laputa-systems/mac/pull/33) integrated
  `qemu-maintained-xtty`, Mesa, networking, OxiSH, firewall, firmware
  checks and XFS state. The guest reported health. The host confirmed
  the upgrade. The four-boot rollback test selected roots on the host
  and used a separate state drive. The [qualification](https://github.com/laputa-systems/mac/actions/runs/52880323925)
  and [fleet](https://github.com/laputa-systems/mac/actions/runs/52880323891)
  checks passed on that merge.

## Resume conditions

1. **MAC-2** depends on Laputa. The [pinned installer](https://github.com/laputa-systems/laputa/blob/da200857/docs/INSTALLER.md#L377-L379)
   installs a bare ARM64 kernel that always selects `LAPUTA_ROOT`.
   Wait for a qualified slot-aware ARM64 loader and guest activation.
   Then use the same disposable installed disk for cold boot, healthy
   update, withheld confirmation and recovery. Verify the selected
   receipt, PID 1, immutable root, persistent state and boot serial
   after each restart. The independent review found a shared-state
   constraint. Each forced command embeds its slot's receipt. The
   diagnostic state check refuses any different accounts file. Bind
   policy to the selected trusted slot before starting the listener
   and verify the same dedicated key on both upgrade and rollback.
   Never replace a mismatched key from untrusted state.
2. **MAC-3** needs a new trusted ARM64 `qemu-maintained-xtty` bundle.
   [ssh-build #68](https://github.com/laputa-systems/ssh-build/pull/68)
   released the restricted server at `561ab1dd`. [Laputa #403](https://github.com/laputa-systems/laputa/pull/403)
   pinned both Linux archives and provisions one non-admin key. The
   pre-change manifest `1eea4ec5` cannot satisfy the new binary checks.
   The canonical plan on sentry selected 44 cold package builds. The
   automatic generation publisher covers serial only. Consume the
   maintained bundle from Laputa, verify its manifest independently,
   update the staging pins and repeat the integrated SSH rehearsal.
3. **MAC-4** requires both software gates and an authorized J313.
   Follow the [native ledger](j313.md) in order. Leave speakers muted.
   Keep APFS discovery, native provisioning and recovery unqualified.
4. **MAC-1** stays optional and upstream-dependent. Keep cold boots.
   Consume qualified Laputa desktop, installer and Buildlib changes
   through their existing interfaces. Leave Chromium and speculative
   emulation out of the wind-down.

## Local regression evidence

The [isolated collector regression](j313.md#isolated-collector-regression)
passed on the 16 KiB Aurora guest. Real OxiSH sessions returned an exact
fixture report as UID 1000. A wrong host pin, foreign key, modified
command or digest, shell request and writable observer record failed.
The native collector refused the virtual board. The fork tests cover
PTY, SFTP, environment, agent, X11 and both TCP forwarding directions.
The old server rejected the restricted record at startup.

Separately, the legacy XTTY control refused a foreign state disk,
seeded and reused same-disk XFS, rejected a changed collector record
and stayed up after tether verification. No maintained-image SSH,
installed rollback or physical board result follows from either test.

At `f456e0a`, the five focused test files passed ten cases. QEMU
passed the four firmware cases and refused optional module signatures
before staging. On the earlier XTTY fixture, QEMU refused state on a
different disk, then seeded and mounted same-disk XFS and reported
16 KiB pages, read-only ext4, PID 1, scanner and live signature policy.
This replay used Laputa `1f5de6e8`. Its state modules match the pin.
The maintained bundle was unavailable for a fresh integrated replay.

On Threadripper, `~/.local/share/mac/j313/713bd60/` holds the twelve
verified BSP inputs in `bsp/`, the older synthetic-firmware fixture
in `legacy-816a934c/` and the new disk, initrd and serial logs in
`replay/`. The final typed signature policy passed the same controls.
See the local `README.md` for the parameterized replay in `final/`.
Check `sha256sum -c ../legacy.sha256` inside the legacy directory and
`sha256sum -c SHA256SUMS` inside each replay directory.
The saved locks are historical. Copy the BSP inputs privately and
replace `sources.lock` and `experimental.sha256` from this checkout when
[staging the maintained and previous bundles](m1-m2.md#m2-inst-016--immutable-generation-staging-and-rollback).
Obtain those bundles from their trusted producer and verify both
manifest digests before [building and testing](m1-m2.md#assemble-the-integrated-diagnostic-candidate).

## Checkpoint history (2026-12-30)

The owner directed a final wind-down at 23:15Z on 2026-12-30. This file records
what this thread delivered, what remains and how to resume it without the
thread's context.

### State at the checkpoint review

- `main` at `0bd8a34` (`Merge pull request #30 from
  laputa-systems/docs/checkpoint-vgpu-review`).
- [PR #30](https://github.com/laputa-systems/mac/pull/30) is merged. It carried
  three commits:
  - `50f130c` scopes [shared VM checkpoints](vm-checkpoints.md) for virtual
    desktop qualification and files MAC-1 in [TODO.md](../TODO.md).
  - `38f288c` adds the [reims-vgpu protocol review](reims-vgpu-review.md).
  - `98748d5` records Buildlib's planned `vm_checkpoint.xsh` interface from
    [laputa-systems/buildlib#204](https://github.com/laputa-systems/buildlib/pull/204).
- No `mac` runner, qualification or production path changed. All delivered
  work is documentation and one ticket.

The worktree `docs/checkpoint-vgpu-review` and its `.work/tmp` scratch are
retired. The primary checkout on sentry is `main` at `0bd8a34`.

### Checkpoint dependencies

**MAC-1 (P2)** in [TODO.md](../TODO.md) tracks adoption of Buildlib
checkpoint restore for the eligible virtual desktop runs. It is blocked on
two external items:

1. Buildlib's shared checkpoint module. The design is
   [laputa-systems/buildlib#204](https://github.com/laputa-systems/buildlib/pull/204)
   (docs only at `9c6559e`): `src/buildlib/xsh/vm_checkpoint.xsh`, keyed by
   `CheckpointInputs`, returning a `Restored` whose `guest` is a `vm.Guest`,
   configured only through `BUILDLIB_VM_CHECKPOINT_STORE`. A macOS host
   (`sentry` TCG) or Linux (`threadripper` KVM) is needed for the prototype.
2. Laputa's `system/qemu.xsh run_test` opt-in and the one-line
   `RESUME`/`RESUMED` freshness handshake in the terminal, XTTY and Workstation
   guest proofs. All eligible desktop proofs run inside `run_test`, so `mac`
   cannot add the restore from its own runner.

Eligibility and limits, with evidence, are in
[vm-checkpoints.md](vm-checkpoints.md):

- Terminal and XTTY (2D `virtio-gpu-pci`) are the first candidates.
- Workstation uses virgl; QEMU master's `virtio-gpu` migration state covers 2D
  resources and scanouts only and `virtio-gpu-virgl.c` registers no vmstate, so
  Workstation needs a virgl restore prototype first.
- Kiosk is not eligible at its current ready marker because that marker
  follows its keyboard, broker, application and scanner checks; it needs a new
  pre-check barrier in Laputa's proof.
- `run-page-size`, `run-startup`, `run-modules`, `run-cpu-domain`,
  `run-state`, `run-diagnostic`, the emulated boot chain and installer tests
  stay cold and must reject any checkpoint option.

The reims-vgpu review ([reims-vgpu-review.md](reims-vgpu-review.md)) needs no
follow-up ticket. Its one input to active work is that host shader and
pipeline cache state changes apparent boot time, so cold and restored timings
must record or fix that cache state.

### How to resume checkpoint work

1. Read [vm-checkpoints.md](vm-checkpoints.md) and MAC-1 in [TODO.md](../TODO.md).
2. When Buildlib lands `vm_checkpoint.xsh` and Laputa's `run_test` accepts an
   explicit opt-in, prototype terminal and XTTY on `sentry` (TCG) and
   `threadripper` (KVM) with a disposable checkpoint store, following the
   adoption path and acceptance list in `vm-checkpoints.md`.
3. Measure cold and restored spawn-to-ready time per host with the host
   shader cache state recorded, and keep a required cold-boot arm in CI.
4. Report elapsed seconds, profile, generation, kernel and host. Do not carry
   over the upstream Tabphone 45.4x figure or Buildlib's M5 Max probe as a
   `mac` result; neither was measured on these profiles.

### Host notes from the checkpoint review

- Use `sentry` for macOS and `threadripper` for Linux x86_64. The owner
  reserved `m1-max` for other agents.
- `threadripper` has no remaining output from this thread; the `.work/tmp`
  entries and the dirty checkout there belong to other lanes.
