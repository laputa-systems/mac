##! Single-CPU T8103 launch with the opt-in cluster registers.
## The post-iBoot entry used by this probe.
export enum Entry { Direct, MissingVector, Booti(Str, Int) }

## Inputs stay local to this boot and are never taken from the baseline receipt directory.
export type Machine = {qemu: Path, kc: Path, adt: Path, tc: Path, ramdisk: Path}

proc send_boot(fd: Int, cmdline: Str, size: Int) {
  let length = bytes.pack_be(size, 4)?.hex()
  let args = f"console=ttySAC0,115200n8 earlycon loglevel=7 module.sig_enforce=1 {cmdline}"
  let line = f"setenv bootargs {args}; booti 807a08000 80ba08000:{length} " + r"${fdtcontroladdr}" + "\r"
  let data = bytes.from_text(line)
  guard unix.write_fd(fd, data)? == data.len() else { fail "short U-Boot command" }
}

## Require the requested UART response from a fresh process before teardown.
export proc boot(machine: Machine, entry: Entry, log: Path, serial_status = false) -> Result[Unit, Error] {
  let diagnostics = fp"{log}.stderr"
  let socket = fp"{e"HOME"?}/.s/mac-chain-{process.current_pid()?}.sock"
  socket.parent().mkdir()
  guard !log.exists() and !socket.exists() else { fail "expected fresh console paths" }
  let {qemu, kc, adt, tc, ramdisk} = machine
  let uart = if serial_status { ",t8103-uart=on" } else { "" }
  let board = f"darwin,t8103-dvfs=on{uart},bootkc={kc},dtree={adt},tc={tc},ramdisk={ramdisk},args=aura-console serial=0"
  let serial = f"socket,id=uart,path={socket},server=on,wait=off,logfile={log}"
  let loader = match entry {
    Booti(_, _) => ["-device", "loader,addr=0x201000000,data=0x804200000,data-len=8"]
    else => []
  }
  let guest = spawn process.command_argv(
    qemu,
    [qemu, "-machine", board, @loader, "-accel", "tcg", "-display", "none",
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
  var sent = false
  var requested = false
  loop {
    let output = if log.exists() { log.read_bytes()? } else { b"" }
    if entry == MissingVector and output.find(b"SMP: boot CPU RVBAR check failed") != null {
      guard output.find(b"Valid payload found") == null and output.find(b"U-Boot 20") == null else { fail "invalid reset vector passed" }
      break
    }
    if let Booti(cmdline, size) = entry {
      if !sent and output.find(b"\n=> ") != null {
        send_boot(fd, cmdline, size)
        sent = true
      }
      if serial_status and sent and !requested and output.find(b"\nXINIT READY") != null {
        guard unix.write_fd(fd, b"status\n")? == 7 else { fail "short serial request" }
        requested = true
      }
    }
    let faults = [b"Kernel panic", b"Exception: SYNC", b"Failed to prepare FDT", b"Bad Linux ARM64 Image",
      b"CPU domain failure", b"ROOT_INIT_FAILED", b"ROOT_OBSERVE_FAILED"]
    guard !(faults |> any { |fault| output.find(fault) != null }) else { fail f"guest fault in {log}" }
    break when output.find(b"\nXSH ") != null and output.find(b" END") != null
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
  guard !("T8103 DVFS invalid request" in diagnostics.read_text()?) else { fail "unexpected cluster command" }
}
