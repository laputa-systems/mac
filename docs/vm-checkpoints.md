# Shared VM checkpoints for virtual desktop qualification

This note scopes how `mac` would consume Buildlib's shared content-addressed,
immutable, prebooted VM checkpoints for eligible virtual desktop qualification.
Buildlib owns the checkpoint store, identity and restore mechanism. This
repository owns the test runs, assertions and evidence labels. No runner
changes behaviour by default; adopting the opt-in is tracked in
[TODO.md](../TODO.md).

Upstream Tabphone reports a 1.91 s checkpoint restore against an 86.72 s cold
boot (45.4x) on an M4 Max. That number is upstream-reported and not reproduced
here. No speedup is claimed for `mac` until it is measured on the hosts and
workloads below. Buildlib's design is in
[laputa-systems/buildlib#204](https://github.com/laputa-systems/buildlib/pull/204)
(`docs/vm-checkpoints.md`, docs only; no module exists yet). The planned names
below are from that PR at `9c6559e` and may change before implementation.

## Eligible runs

The checkpoint barrier for a desktop proof is the profile's ready marker
(`LAPUTA_TINYLAND_TERMINAL_PROOF_READY`, `LAPUTA_TINYLAND_GHOSTTY_PROOF_READY`,
`LAPUTA_WORKSTATION_READY`). The guest emits it when the session accepts input
(`system/types.xsh`). Kernel boot, init, seatd, compositor and session startup
are complete at the barrier; the proof program waits for host input.

What the barrier skips depends on where each profile emits its marker. The
Terminal and XTTY proofs emit it after the reader, session and device-denial
checks and before host input, the `ghostty-text` screenshot and its pixel
checks. The Workstation proof emits it before typed input, browser windows,
layouts, workspaces, browser close, state, idle and session checks; terminal
open and compile come before it. The kiosk proof emits it after keyboard
removal and return, broker kill and recovery, application termination and
restart, scanner shutdown and GL checks. A restore at the kiosk marker would
skip those checks, so kiosk is not eligible at its current barrier even if
virgl restored. Cold runs keep covering every pre-barrier check.

All four desktop runs use `-machine virt,accel=tcg,highmem=on`, `-cpu max`
and the whole argv built by Laputa's `system/qemu.xsh`; `run-terminal.xsh`
calls that `run_test` and also performs the bundle digest and profile checks.

| Run | Profile | Guest GPU | CPU, memory | Eligibility |
| --- | --- | --- | --- | --- |
| Terminal (`run-terminal.xsh`, with the Laputa kernel or `--payload` 16 KiB kernels) | `qemu-tinyland-terminal` | `virtio-gpu-pci` (2D), 1280x800 | 2, 1536M | Candidate. The barrier skips only the reader, session and device-denial checks; input and pixel checks follow it. |
| XTTY candidate (`--xtty`) | `qemu-xtty` | `virtio-gpu-pci` (2D) | 2, 1536M | Candidate, same generation on the 4 KiB and both 16 KiB kernels. Page size is keyed; the pre-barrier page-size report must be preserved. |
| Kiosk (`--kiosk`) | `qemu-tinyland-ghostty` | `virtio-gpu-pci` and `virtio-gpu-gl-pci` (virgl) | 2, 1536M | Not eligible at the current marker: it follows the keyboard, broker, application and scanner checks. It needs a new pre-check barrier in Laputa's proof and a virgl restore prototype. |
| Workstation (`--workstation`) | `qemu-workstation` | virgl; read-only qcow2 proof disk | 4, 4096M | Candidate under the virgl condition; most proof checks follow its marker. It needs its own Laputa kernel and profile. |

In QEMU master at `a8576ec53c3204c6335270e7b71270da272bf56a` (read
2026-12-30), a migration-stream snapshot's virtio-gpu code saves scanout state
and only resources with a 2D `image`; `hw/display/virtio-gpu-virgl.c`
registers no vmstate, and the large-blob path adds a migration blocker.
Terminal and XTTY use the 2D device. Kiosk and Workstation use the virgl
device, so their eligibility is unproven until a prototype restores one and
passes its proof. The shared store must refuse unsupported device state rather
than restore a broken guest. Kiosk has the separate barrier problem above.

## Runs that stay cold

These tests treat the boot, kernel, page size, activation or image integrity as
the subject under test. They must not take a checkpoint shortcut, and the
runner must reject a checkpoint option for them.

| Run | Why it stays cold |
| --- | --- |
| `run-page-size.xsh`, including `--soc` | Measures the kernel's AT_PAGESZ on generic `virt` and on the Darwin machine. |
| `run-startup.xsh` | Runs one executable on the generic and both Aurora kernels. The kernel and its page size are the variables. |
| `run-modules.xsh`, `run-cpu-domain.xsh` | Probe module signatures, driver load order and CPU frequency registration at boot. |
| `run-state.xsh` | Four fresh boots sharing an XFS volume, with generation selection, unconfirmed launches and fallback. |
| `run-diagnostic.xsh` | Positive and tampered receipts on a cold diagnostic boot. |
| `run-m0.sh`, `run-m0.1.sh`, `run-chain.xsh`, replay | qemu-sptm boot-chain and driver contracts on a different machine. |
| `run-m1-plan.sh`, `run-elf.xsh`, installer and activation fixtures, firmware, J313 and tether tests | Host-only or non-guest checks. No VM run exists to checkpoint. |

Fresh-boot, installer and boot-chain coverage remain separate pass categories;
a restored desktop pass never counts toward them.

## What identifies a checkpoint

The store key must cover every input that changes the prebooted guest or the
configuration QEMU requires on restore. `mac` can supply these values from the
verified bundles and the runner's target, which it already checks.

| Field | `mac` input |
| --- | --- |
| Kernel | `current/vmlinuz` SHA-256 from `SHA256SUMS`, or the Aurora `Image` digest: `2c594f8178a1ad9ca4b30b94fe5ec306170229e24782dfbd9794bbc6d42f1551` distributed, `93d669c88e13511bb0efd6bd68c24a88507c59fc6cb0f0d4a0f6daa0d8845e54` source-built. |
| Generation | `current/generation.json` bytes verified against `SHA256SUMS`, then its `generation_sha256`; profile name and `aarch64-linux-musl` target. For a payload boot it identifies the original Laputa inputs; the substituted `Image` digest is recorded separately. |
| Machine model | `virt,accel=tcg,highmem=on` and the stable device graph from `qemu_command_argv`; `-initrd` for payload boots. |
| CPU configuration | `-cpu max`, `-smp` 2 or 4, `-m` 1536M or 4096M, and the GPU device (2D or virgl). |
| Emulator version | The QEMU binary `vm.qemu_config` resolves from `QEMU_SYSTEM_AARCH64` or `PATH`: resolved path SHA-256 and `--version`. A version string alone does not identify distro patches or build options, and each host resolves QEMU on its own. |
| Page size | Guest page size: 4096 for the Laputa kernels, 16384 for the Aurora 16 KiB kernels. It is proven in the guest by AT_PAGESZ. |

Four further inputs change the prebooted memory or argv even when the six above
match, so the key needs them too: the initrd digest, the complete kernel command
line (it carries the profile's proof flag and `root=PARTUUID`), the digests of
the root, state and proof disks, and the checkpoint format or Buildlib revision
that produced the image. The stable device graph and machine options belong in
the key because QEMU incoming migration requires a matching configuration. A
missing or unknown value is refused, not defaulted. A checkpoint is consumed
only on the host that created it unless the key also records the host
architecture, accelerator and emulator build.

## What `mac` needs from Buildlib

1. **A typed restore path that Laputa can call.** Every eligible desktop proof
   runs inside Laputa's `system/qemu.xsh run_test`, which builds the argv and
   starts QEMU with `vm.start`; `mac` has no QEMU start of its own to replace.
   Buildlib should expose checkpoint creation at a ready barrier and restore
   through the same `vm` module, using the caller's QEMU argv, or Laputa must
   opt `run_test` into it. Restoring a guest must return the same supervised
   handle kind so `vm.watch`, `vm.wait_exit`, `vm.stop`, QMP input and
   screenshot calls apply unchanged.
2. **A barrier and freshness contract.** Buildlib must define how the host
   stops the guest at the ready marker, saves the image and resumes it, and
   must guarantee that no host input or test action happens before the
   barrier. `mac`'s proof programs wait for input after printing the marker, so
   the resumed guest must continue that program at the same instruction. The
   restoring host also must deliver a fresh seed, clock and nonce, and the
   proof must consume them before its normal input wait. Buildlib's planned
   handshake sends one console line, `RESUME <64-hex seed> <unix seconds>
   <nonce>`, after `cont`, and requires `RESUMED <nonce>` before the proof
   waits for test input. A proof that reads the console for typed input right
   after the marker would otherwise take the `RESUME` line as input. This is a
   one-line protocol change in Laputa's terminal, XTTY and Workstation proofs;
   a proof without it stays cold.
3. **Identity and fail-closed refusal.** Pass and return the canonical key and
   its digest. Restoring with a missing, mismatched or unknown field must fail
   before the guest runs and name the field. A mismatched kernel, generation,
   page size or emulator must not silently fall back to a cold boot.
4. **Per-test isolation.** Each restore gets a fresh writable qcow2 overlay of
   the immutable barrier disk, a fresh QMP socket, console log and screenshot
   paths, and no writable open of checkpoint files. Concurrent restores from
   one checkpoint must not share writable state. `stop` and crashes must leave
   QEMU dead with `exit-with-parent` and publish nothing partial.
5. **Pre-barrier evidence.** Several checks read serial lines emitted before
   the ready marker: `LAPUTA_XTTY AT_PAGESZ=...` from the XTTY proof program and
   `AURORA_TERMINAL AT_PAGESZ=16384 sig_enforce=Y` from `terminal-init.xsh`.
   A restored run must still make these available. Buildlib plans a
   `prebarrier.log` copied into the run directory beside the manifest digest,
   not appended to the fresh console log, so marker counting in `vm.watch`
   sees only the fresh log and does not duplicate or drop markers. `mac` reads
   the page-size lines from `prebarrier.log` or the manifest.
6. **Fresh guest identity.** Buildlib's design must state what resets on restore
   (machine id, hostname, entropy, clock, network seed) and what the host passes
   per test. The Workstation check tolerates a varying clock, but no restored
   run may pass because of stale first-boot state.
7. **Storage and lifetime.** A configured host-local cache path, atomic
   publication after verification, read-only files, retention and pruning
   policy, locking between create, restore and prune, and a cold-boot path on a
   miss. An updated checkpoint format or Buildlib module invalidates old keys.
8. **Evidence labels.** Restored runs must report that they were restored, the
   checkpoint key and the barrier marker. `mac` records a distinct backend in
   its receipts and keeps cold-boot results separate from restored results.
   Restored desktop passes do not enter the fresh-boot, installer or boot-chain
   denominators.
9. **A device-support statement.** Which QEMU devices and options can be
   saved and restored, with an explicit refusal for virgl, blob and any other
   device state that cannot. This decides whether kiosk and Workstation can
   ever use the store.
10. **Timing boundary.** `mac` measures wall time from before QEMU starts to the
    ready marker. The interface should make it unambiguous when a restore is
    complete so the same boundary applies to cold and restored runs.

Buildlib's planned surface matches these needs. The new opt-in module
`vm_checkpoint.xsh` adds `checkpoint_key`, `checkpoint_acquire`,
`checkpoint_capture`, `checkpoint_restore`, `checkpoint_publish`,
`checkpoint_evict`, `checkpoint_prune` and `checkpoint_release`. Its
`CheckpointInputs` carries the fields `mac` can supply: `schema`, buildlib
module digests, `qemu_sha256`, `qemu_version`, `machine`, `accelerator`,
`cpu`, `smp`, `memory_mib`, `page_size_bytes`, generation (`generation_sha256`,
profile and target), `kernel_sha256`, `initrd_sha256`, `cmdline`, normalized
`argv`, `disks` with base digests and formats, `barrier`, `freshness` protocol
version and host CPU, kernel and page size. `checkpoint_restore` returns a
`Restored` whose `guest` is the same `vm.Guest` that `vm.start` returns, so
`vm.watch`, `vm.wait_exit`, `vm.stop` and QMP calls apply unchanged, and its
`resume_ms` measures spawn to the guest's `RESUMED` line. That is comparable
to `mac`'s cold spawn-to-ready-marker measurement. The store is configured
only through `BUILDLIB_VM_CHECKPOINT_STORE`; when unset, lookup and capture do
nothing and every run boots fresh. Retention uses `BUILDLIB_VM_CHECKPOINT_KEEP`
(proposed 4) with per-key leases. `mac` leaves both unset by default.

## Risks and measurements

- **Virgl state.** QEMU's virtio-gpu migration stream carries 2D resources and
  scanouts; the virgl backend adds no vmstate. A kiosk or Workstation checkpoint
  may be impossible through QEMU migration. Test it with a prototype and record
  a refusal if so; do not substitute a software GPU for the profile's device.
- **Host shader and pipeline caches.** Reims measured a first boot with a cold
  cache against a warm one at 45.8 s to 12.8 s to the first IOSurface on an M3
  Max, and 12.5 s to 3.7 s for summed pipeline creation on an RTX 2080 (see the
  [reims review](reims-vgpu-review.md)). `mac`'s TCG desktop renders through
  Mesa and virgl on the host, so its cache state can also change cold-boot
  time. Record or fix that cache state when comparing cold and restored runs,
  or the measurement will mix cache warming with checkpoint restore.
- **Upstream number.** Tabphone's 45.4x is one report on an M4 Max. Measure on
  Threadripper and `sentry` with each profile's own workload. Report elapsed
  seconds, profile, generation, kernel and host, and keep the existing 180 s
  proof deadline and admission lock until evidence supports a change.
- **Buildlib's probe results.** Buildlib reported from one M5 Max with macOS
  27.3.1 and QEMU 11.2.0 a trivial 512 MiB, one-vCPU Alpine guest: TCG cold
  boot to `BARRIER_READY` 1558.6 ms against 351.3 ms from spawn to the first
  guest output after restore (4.4x). HVF showed no gain on that guest, 276.5 ms
  against 274.6 ms. The snapshot was 64.9 MiB for 512 MiB of guest RAM and took
  542.2 ms to create, using QMP `stop` and `migrate` to a file; restore used
  `-incoming defer`, `migrate-incoming` and `cont`. Disk writes were not in the
  migration stream. Two restores produced identical `/dev/urandom` bytes and a
  clock frozen at the snapshot moment, which is why the freshness handshake is
  mandatory. That probe had no GPU, no firmware and no desktop session. These
  numbers are Buildlib-reported, not reproduced for `mac`'s profiles, and they
  do not establish the desktop gain.
- **Parity.** A restored run must pass the same profile checks as a cold run on
  the same generation and kernel: terminal text and screenshot checks; kiosk
  keyboard removal and return, recovery and Play checks; Workstation window
  and pixel checks; XTTY page-size report. The terminal frame is the documented
  1280x800 PPM with SHA-256
  `520597a18d29251e80360ddd8e16355fafd6f80df662cb46f1674fa33c493316`
  for generation `c552eb1b352c356183709b031bf116c2c0dafb7a7f42810be886353722a0e3fd`;
  checks that tolerate a varying clock or cursor keep that tolerance.

## Adoption path

1. Buildlib publishes the checkpoint interface and its own synthetic tests.
2. `mac` prototypes terminal and XTTY (2D) first, on Threadripper and `sentry`,
   through an opt-in path with a disposable store and per-test overlays. Record
   restored against cold time and the negative controls below. No qualification
   result or default changes in this step.
3. Prototype Workstation for virgl restore. Kiosk waits for a pre-check barrier
   in Laputa's proof as well as that result. If virgl cannot be restored, keep
   both cold and record the refusal in this document.
4. Add the one-line freshness handshake to Laputa's terminal, XTTY and
   Workstation proofs and have Laputa's `run_test` consume the restored guest
   through an explicit opt-in. Then add the explicit checkpoint option to
   `qualification/virtual/run-terminal.xsh`, default off. Receipts label the
   backend. Each eligible proof keeps a required cold-boot arm in CI; the
   restored arm is added evidence, not a replacement gate. Update
   [m1-m2.md](m1-m2.md) and [roadmap.md](roadmap.md) with the measured cold and
   restored times.

Acceptance for the opt-in:

- Restored terminal and XTTY runs pass the same checks as cold runs and report
  the same generations on both hosts. Restored Workstation runs pass the
  post-barrier checks if virgl restore is proven. Each proof consumes the
  `RESUME` line and replies `RESUMED` before waiting for test input.
- A wrong kernel, generation, page size or emulator binary, a missing
  checkpoint, a tampered checkpoint and a missing or mismatched `RESUMED` each
  refuse before the guest runs test actions.
- Two concurrent restores from one checkpoint pass independently; the
  immutable checkpoint and base disk digests are unchanged; stopping the
  supervisor leaves no QEMU process and no partial publication.
- The cold-only runs above reject the option and still boot cold.
- Cold and restored elapsed times are recorded on both hosts, with host cache
  state noted. No speedup is reported before those numbers exist.
