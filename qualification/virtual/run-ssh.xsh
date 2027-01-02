##! Replay the collector's SSH contract against the unmodified maintained generation.
use admission
use aurora
use qualification.hardware.boot_record
use qualification.hardware.tether
use vmlib.vm

type Artifacts = {image: Str, initrd: Str, disk: Str}
type Manifest = {format: Str, generation_id: Str, receipt_sha256: Str, accounts_sha256: Str, artifacts: Artifacts}
type State = {host_key: Str, files: List[Str], home: List[Str]}
type Session = {status: Status, stdout: Str, stderr: Str}
type Denial = {name: Str, options: List[Str], request: List[Str], reason: Str}

# The board name makes Linux use Apple idle-state registers that QEMU does not have.
const guest_cmdline = "panic=1 cpuidle.off=1 module.sig_enforce=1 XSH_MODULE_PATH=/"
const tether_marker = "LAPUTA_J313_INIT_VERIFIED"

pure drive(disk: Path, options = "") -> List[Str] {
  ["-drive", f"file={disk},if=none,id=disk,format=raw{options}", "-device", "virtio-blk-pci,drive=disk"]
}

pure be32(data: Bytes, offset: Int) -> Result[Int, Error] { bytes.unpack_be(data, 4, offset:)? }

# The collector accepts only this board. Everything else in the tree stays QEMU's.
pure rename_board(tree: Bytes) -> Result[Bytes, Error] {
  let old = b"linux,dummy-virt\x00\x00\x00\x00"
  let new = b"apple,j313\x00apple,t8103\x00apple,arm-platform\x00"
  let strings = be32(tree, 12)?
  let compatible = b"compatible\x00"
  var at = be32(tree, 8)?
  loop {
    guard let found = tree.find(old, at) else { fail "QEMU board has no compatible property" }
    at = found
    let label = strings + be32(tree, at - 4)?
    break when tree[label..label + compatible.len()] == compatible
    at += 1
  }
  let padded = bytes.concat([new, b"\x00\x00"])
  let grown = padded.len() - old.len()
  var out = tree
  # QEMU pads a dumped tree to 1 MiB and doubles a tree it loads. Linux refuses one over 2 MiB, so the padding after the strings has to go.
  let end = strings + be32(tree, 32)? + grown
  for {at: field, value} in [{at: 4, value: end}, {at: 12, value: strings + grown}, {at: 36, value: be32(tree, 36)? + grown}] {
    out = bytes.concat([out[..field], bytes.pack_be(value, 4)?, out[field + 4..]])
  }
  bytes.concat([out[..at - 8], bytes.pack_be(new.len(), 4)?, out[at - 4..at], padded, out[at + old.len()..end - grown]])
}

proc board(work: Path) -> Result[Path, Error] {
  let raw = work / "virt.dtb"
  run --timeout=30s qemu-system-aarch64 -machine f"virt,dumpdtb={raw}" -cpu max -m 1024 -nographic -nic none
  let dtb = work / "j313.dtb"
  dtb.write(rename_board(raw.read_bytes()?)?)
  dtb
}

proc read_state(work: Path, name: Str, image: Path, initrd: Path, disk: Path) -> Result[State, Error] {
  let dir = work / name
  dir.mkdir()
  let frame = aurora.boot(dir, image, initrd, guest_cmdline, drives: drive(disk, ",snapshot=on"))?
  json.decode(frame)?.require_exact(State)?
}

proc wait_tether(guest: ProcessHandle, log: Path) {
  let deadline = time.monotonic()? + 180000000000
  loop {
    guard process.wait_timeout([guest], timeout: 200ms)? == null else { fail "guest exited before collection" }
    guard time.monotonic()? < deadline else { fail "tether timeout" }
    break when log.exists() and tether_marker in log.read_text()?
  }
}

proc free_port() -> Result[Int, Error] {
  for port in range(22022, 22122) {
    return port when (process.port(port)? |> collect()).is_empty()
  }
  fail "no free forwarding port"
}

proc session(argv: List[Str], env: Record = {}) -> Result[Session, Error] {
  let result = process.capture(process.command_argv("ssh", ["ssh", @argv], env:, timeout: 60s), max_output: 1048576)?
  {status: result.status, stdout: result.stdout as Str, stderr: result.stderr as Str}
}

cli main(bundle: Path, payload: Path, seed: Path, laputa: Path, key: Path) {
  let lock = admission.acquire()?
  let manifest = json.read(bundle / "diag-manifest.json")?.require(Manifest)?
  guard manifest.format == "laputa-j313-diagnostic-2" else { fail "wrong diagnostic manifest" }
  let identity = boot_record.decode_boot((bundle / "boot.json").read_text()?)?.identity
  guard identity.receipt_sha256 == manifest.receipt_sha256 else { fail "boot.json disagrees with manifest" }
  tempdir work {
    guard !("," in work.display()) else { fail "unsupported QEMU drive path" }
    let initrd = work / "initrd"
    let disk = work / "disk.img"
    tether.stage(bundle / "initrd", initrd, manifest.artifacts.initrd)
    tether.stage(bundle / "disk.img", disk, manifest.artifacts.disk)
    let {image, modules} = aurora.bundle(work, payload, bundle.display())?
    guard hash.digest_file(image, "sha256")?.hex() == manifest.artifacts.image else { fail "wrong Aurora Image" }
    let dtb = ["-dtb", board(work)?.display()]

    let root = work / "reader"
    aurora.stage(seed, root, p"qualification/virtual/state-reader-init.xsh")
    for name in ["activation", "installed_state", "kept_files", "saved_files"] {
      fs.install(laputa / f"system/{name}.xsh", root / f"system/{name}.xsh", 0o644)
    }
    let drivers = ["drivers/virtio/virtio_pci_legacy_dev", "drivers/virtio/virtio_pci_modern_dev", "drivers/virtio/virtio_pci", "fs/xfs/xfs"]
    for driver in drivers { fs.install(modules / f"kernel/{driver}.ko", root / fp"{driver}.ko".name(), 0o644) }
    (root / "plan").write_lines([fp"{driver}.ko".name() for driver in drivers])
    let reader = work / "reader-initrd"
    archive.create(reader, root, [p"."], .Cpio)

    let first = work / "first"
    first.mkdir()
    let network = ["-netdev", "user,id=net0", "-device", "virtio-net-pci,netdev=net0"]
    let _ = aurora.boot(first, image, initrd, f"{guest_cmdline} LAPUTA_DIAGNOSTIC_HEALTH=1 LAPUTA_GENERATION_ID={manifest.generation_id} LAPUTA_BOOT_SERIAL=1", drives: [@drive(disk), @dtb], network:)?
    let before = read_state(work, "before", image, reader, disk)?
    guard f"{manifest.accounts_sha256} oxish/accounts" in before.files else { fail "seeded accounts differ from the manifest" }

    let port = free_port()?
    let live = work / "live"
    live.mkdir()
    let forwarded = ["-netdev", f"user,id=net0,hostfwd=tcp:127.0.0.1:{port}-:22", "-device", "virtio-net-pci,netdev=net0"]
    let guest = aurora.start_guest(live, image, initrd, f"{guest_cmdline} laputa.tether=1", [@drive(disk), @dtb], forwarded)?
    defer { vm.stop(guest) }
    wait_tether(guest.handle, guest.console_log)
    guard "LAPUTA_STATE_SEEDED" not in guest.console_log.read_text()? else { fail "state was reset" }

    let other = work / "other"
    run ssh-keygen -q -t ed25519 -N "" -C "" -f $other
    let hosts = work / "known_hosts"
    let changed = work / "changed_hosts"
    hosts.write(f"[127.0.0.1]:{port} {before.host_key}\n")
    changed.write(f"[127.0.0.1]:{port} {fp"{other}.pub".read_text()?.trim()}\n")
    let options = ["-p", f"{port}", @tether.probe_options(hosts, key)]
    let peer = f"{boot_record.collector_user}@127.0.0.1"
    let command = boot_record.collector_command(identity.receipt_sha256)?
    let expected = json.encode({board: "j313", release: "7.4.0-aurora26", at_pagesz: 16384,
      generation_sha256: identity.generation_sha256, receipt_sha256: identity.receipt_sha256,
      root_readonly: true, sig_enforce: true})? + "\n"
    let observed = session([@options, peer, command])?
    guard observed.status.ok and observed.stdout == expected else { fail f"wrong observation: {observed.stdout}{observed.stderr}" }
    print f"observation={expected.trim()}"

    let marker = "/home/probe/side-effect"
    let denials = [
      Denial(name: "client key", options: ["-p", f"{port}", @tether.probe_options(hosts, other)], request: [command], reason: "Permission denied"),
      Denial(name: "host key", options: ["-p", f"{port}", @tether.probe_options(changed, key)], request: [command], reason: "Host key verification failed"),
      Denial(name: "digest", options:, request: [boot_record.collector_command(identity.generation_sha256)?], reason: "exec request failed"),
      Denial(name: "command", options:, request: [f"/usr/bin/xsh -c 'p\"{marker}\".write(\"\")'"], reason: "exec request failed"),
      Denial(name: "shell", options:, request: [], reason: "shell request failed"),
      Denial(name: "pty", options: [@options, "-tt"], request: [command], reason: "PTY allocation request failed"),
      Denial(name: "sftp", options: [@options, "-s"], request: ["sftp"], reason: "subsystem request failed"),
      Denial(name: "local forward", options: [@options, "-W", "127.0.0.1:22"], request: [], reason: "open failed"),
      Denial(name: "remote forward", options: [@options, "-o", "ExitOnForwardFailure=yes", "-R", "0:127.0.0.1:9"], request: [command], reason: "remote port forwarding failed"),
    ]
    for denial in denials {
      let {options: words, request, ..} = denial
      let result = session([@words, peer, @request])?
      guard !result.status.ok and result.stdout == "" and denial.reason in result.stderr else {
        fail f"{denial.name} was not refused: {result.stdout}{result.stderr}"
      }
      print f"refused {denial.name}"
    }

    let x11 = session([@options, "-Y", peer, command], {DISPLAY: "127.0.0.1:9"})?
    guard x11.stdout in ["", expected] and "X11 forwarding request failed" in x11.stderr else { fail f"X11 was not refused: {x11.stderr}" }
    print "refused x11"
    let socket = fp"{e"HOME"?}/.s/mac-agent-{process.current_pid()?}.sock"
    let agent = spawn run ssh-agent -D -a $socket ?
    defer {
      agent.cancel(signal: "TERM", kill_after: 2s)
      socket.remove()
    }
    let agent_deadline = time.monotonic()? + 5000000000
    while !socket.exists() {
      guard time.monotonic()? < agent_deadline else { fail "ssh-agent did not start" }
      time.sleep(50ms)
    }
    let relayed = session([@options, "-v", "-o", f"ForwardAgent={socket}", peer, command])?
    guard "Requesting authentication agent forwarding" in relayed.stderr and "ctype auth-agent" not in relayed.stderr and
        relayed.stdout in ["", expected] else { fail f"agent was not refused: {relayed.stderr}" }
    print "unused agent"

    let again = session([@options, peer, command])?
    guard again.status.ok and again.stdout == expected else { fail "collector lost after refusals" }
    vm.stop(guest)
    let after = read_state(work, "after", image, reader, disk)?
    guard after == before else { fail f"login state changed: {json.encode({before, after})?}" }
    print f"PASS maintained SSH contract receipt={identity.receipt_sha256} host-key={before.host_key}"
  }
}
