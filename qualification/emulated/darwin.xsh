##! Single-CPU T8103 launch with the opt-in cluster registers.
## The post-iBoot entry used by this probe.
export enum Entry { Direct, MissingVector, Booti(Str, Int) }

## Only disk-backed sessions accept a per-boot login fixture.
export enum Terminal { NoTerminal, LoopRoot, DiskRoot(Path, Str?) }

## Inputs stay local to this boot and are never taken from the baseline receipt directory.
export type Machine = {qemu: Path, kc: Path, adt: Path, tc: Path, ramdisk: Path}

proc send_boot(fd: Int, cmdline: Str, size: Int) {
  let length = bytes.pack_be(size, 4)?.hex()
  let args = f"console=ttySAC0,115200n8 earlycon loglevel=7 module.sig_enforce=1 {cmdline}"
  let line = f"setenv bootargs {args}; booti 807a08000 80ba08000:{length} " + r"${fdtcontroladdr}" + "\r"
  let data = bytes.from_text(line)
  guard unix.write_fd(fd, data)? == data.len() else { fail "short U-Boot command" }
}

type Exchange = {expect: Bytes, send: Bytes}

pure login_steps(password: Str) -> List[Exchange] {
  [
    {expect: b"login: ", send: b"serial\r"},
    {expect: b"Password: ", send: b"invalid-fixture\r"},
    {expect: b"Login incorrect", send: b""},
    {expect: b"SERIAL REJECTED", send: b""},
    {expect: b"login: ", send: b"serial\r"},
    {expect: b"Password: ", send: bytes.from_text(password + "\r")},
    {expect: b"\x1b]133;B\x07", send: b"xsh /check.xsh\r"},
    {expect: b"SERIAL USER 1000 ttySAC0", send: b""},
    {expect: b"\x1b]133;B\x07", send: b"exit\r"},
    {expect: b"SERIAL LOGOUT", send: b""},
  ]
}

## The prompt must return after listing both package records and loading both ESP files in order.
export proc verify_discovery(transcript: Str, kernel_size: Int, initrd_size: Int) {
  let lines = transcript.lines()
  let listing = lines |> map .fields()
  guard ["4974", "generation.json"] in listing and ["430431", "root.json"] in listing else {
    fail "U-Boot could not list the locked generation"
  }
  let reads = [row.fields()[0] for row in lines if " bytes read in " in row]
  let expected = if kernel_size > 0 { [f"{kernel_size}", f"{initrd_size}"] } else { [] }
  guard reads == expected else { fail "U-Boot ESP reads failed" }
}

## The synthetic machine lacks a power controller. Require the kernel fallback after logout.
export pure completed(output: Bytes, login: Bool) -> Bool {
  guard let start = output.find(b"\nXSH ") else { return false }
  guard let end = output[start..].find(b" END") else { return false }
  !login or output[start + end..].find(b"reboot: Power off not available: System halted instead") != null
}

## Require the requested UART response from a fresh process before teardown.
export proc boot(machine: Machine, entry: Entry, log: Path, terminal: Terminal = NoTerminal, discover_disk = false, esp_kernel_size = 0) -> Result[Unit, Error] {
  let diagnostics = fp"{log}.stderr"
  let socket = fp"{e"HOME"?}/.s/mac-chain-{process.current_pid()?}.sock"
  socket.parent().mkdir()
  guard !log.exists() and !socket.exists() else { fail "expected fresh console paths" }
  let {qemu, kc, adt, tc, ramdisk} = machine
  let serial_status = terminal != NoTerminal
  let disk = match terminal { DiskRoot(path, _) => path, else => null }
  let password = match terminal { DiskRoot(_, value) => value, else => null }
  let uart = if serial_status { ",t8103-uart=on" } else { "" }
  let transport = if disk != null { ",laputa-disk=on" } else { "" }
  let drives = if disk != null {
    let path = disk.display().replace(",", with: ",,")
    ["-global", "virtio-mmio.force-legacy=false", "-drive", f"if=none,id=rootfs,format=raw,readonly=on,file={path}",
      "-device", "virtio-blk-device,drive=rootfs"]
  } else { [] }
  let board = f"darwin,t8103-dvfs=on{uart}{transport},bootkc={kc},dtree={adt},tc={tc},ramdisk={ramdisk},args=aura-console serial=0"
  let serial = f"socket,id=uart,path={socket},server=on,wait=off,logfile={log}"
  let loader = match entry {
    Booti(_, _) => ["-device", "loader,addr=0x201000000,data=0x804200000,data-len=8"]
    else => []
  }
  let guest = spawn process.command_argv(
    qemu,
    [qemu, "-machine", board, @loader, @drives, "-accel", "tcg", "-display", "none",
      "-chardev", serial, "-serial", "chardev:uart", "-serial", "null", "-serial", "null", "-serial", "null", "-serial", "null",
      "-d", "guest_errors", "-run-with", "exit-with-parent=on"],
    stderr: diagnostics,
  )?
  defer guest.cancel(signal: "TERM", kill_after: 5s)
  let deadline = time.monotonic()? + 180000000000
  while !socket.exists() {
    guard time.monotonic()? < deadline and process.wait_timeout([guest], timeout: 50ms)? == null else {
      fail f"no UART socket, inspect {diagnostics}"
    }
  }
  let fd = unix.connect_stream(socket, timeout: 5s)?
  defer unix.close_fd(fd)
  var discovery_start: Int? = null
  var sent = false
  var requested = false
  let steps = if password != null { login_steps(password) } else { [] }
  var step = 0
  var offset = 0
  loop {
    let output = if log.exists() { log.read_bytes()? } else { b"" }
    if entry == MissingVector and output.find(b"SMP: boot CPU RVBAR check failed") != null {
      guard output.find(b"Valid payload found") == null and output.find(b"U-Boot 20") == null else { fail "invalid reset vector passed" }
      break
    }
    if let Booti(cmdline, size) = entry {
      if !sent and output[(discovery_start ?? 0)..].find(b"\n=> ") != null {
        if discover_disk and discovery_start == null {
          let loads = if esp_kernel_size > 0 {
            "; fatload virtio 0:2 807a08000 EFI/BOOT/IMAGE && fatload virtio 0:2 80ba08000 EFI/BOOT/INITRD"
          } else { "" }
          let probe = bytes.from_text(f"virtio scan; virtio info; ext4ls virtio 0:1 /var/lib/laputa{loads}\r")
          discovery_start = output.len()
          guard unix.write_fd(fd, probe)? == probe.len() else { fail "short U-Boot discovery request" }
        } else {
          if let start = discovery_start {
            verify_discovery(output[start..] as Str, esp_kernel_size, size)
          }
          send_boot(fd, cmdline, size)
          sent = true
        }
      }
      if serial_status and sent and !requested and output.find(b"\nXINIT READY") != null {
        guard unix.write_fd(fd, b"status\n")? == 7 else { fail "short serial request" }
        requested = true
        offset = output.len()
      }
      while requested and step < steps.len() {
        let {expect, send} = steps[step]
        guard let pos = output[offset..].find(expect) else { break }
        offset += pos + expect.len()
        if !send.is_empty() { unix.write_all_fd(fd, send) }
        step += 1
      }
    }
    let faults = [b"Synchronous Abort", b"Kernel panic", b"Exception: SYNC", b"Failed to prepare FDT", b"Bad Linux ARM64 Image",
      b"CPU domain failure", b"ROOT_INIT_FAILED", b"ROOT_OBSERVE_FAILED"]
    guard !(faults |> any { |fault| output.find(fault) != null }) else { fail f"guest fault in {log}" }
    break when completed(output, password != null)
    guard time.monotonic()? < deadline else {
      fail f"missing UART result, inspect {log} and {diagnostics}"
    }
    let events = unix.poll_fd(fd, ["readable"], timeout_ms: 200)?
    if "readable" in events {
      guard !unix.read_fd(fd, 65536)?.is_empty() else { fail f"UART closed, inspect {log}" }
    } else if !events.is_empty() {
      fail f"UART failed, inspect {log}"
    }
  }
  guard !serial_status or requested else { fail "missing serial status request" }
  guard step == steps.len() else { fail "incomplete interactive login" }
  if password != null {
    guard log.read_bytes()?.find(bytes.from_text(password)) == null else { fail "fixture password was echoed" }
  }
  guard !("T8103 DVFS invalid request" in diagnostics.read_text()?) else { fail "unexpected cluster command" }
}
