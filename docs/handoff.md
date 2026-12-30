# Wind-down handoff (2026-12-30)

The owner directed a final wind-down at 23:15Z on 2026-12-30. This file records
what this thread delivered, what remains and how to resume it without the
thread's context.

## State at wind-down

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

## What remains

**MAC-1 (P2)** in [TODO.md](../TODO.md) is the open work: adopt Buildlib
checkpoint restore for the eligible virtual desktop runs. It is blocked on
two external items:

1. Buildlib's shared checkpoint module. The design is
   [laputa-systems/buildlib#204](https://github.com/laputa-systems/buildlib/pull/204)
   (docs only at `9c6559e`): `src/buildlib/xsh/vm_checkpoint.xsh`, keyed by
   `CheckpointInputs`, returning a `Restored` whose `guest` is a `vm.Guest`,
   configured only through `BUILDLIB_VM_CHECKPOINT_STORE`. A macOS host
   (`sentry` now, `m1-max` is retired) or Linux (`threadripper` KVM) is
   needed for the prototype.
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

## How to resume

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

## Host notes

- `m1-max` was retired as a macOS host. `sentry` is the macOS host;
  `threadripper` is the Linux x86_64 host. Do not run `mac` work on `m1-max`.
- `threadripper` has no remaining output from this thread; the `.work/tmp`
  entries and the dirty checkout there belong to other lanes.
