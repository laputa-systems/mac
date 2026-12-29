proc exchange(qemu: ProcessHandle, request: Str) -> Result[Str] {
  let input = bytes.from_text(request + "\n")
  var sent = 0
  while sent < input.len() {
    sent += qemu.write_stdin(input[sent..])?
  }
  let reply = qemu.read_stdout_line(128)?
  guard reply != null else { fail f"{request}: QEMU closed qtest" }
  reply as Str
}

proc check(qemu: ProcessHandle, request: Str, hex = "") {
  let expected = if hex == "" { "OK" } else { "OK 0x" + "0000000000000000"[hex.byte_len()..] + hex }
  let actual = exchange(qemu, request)?
  guard actual == expected else { fail f"{request}: expected {expected}, got {actual}" }
}

proc fill(q: ProcessHandle, fd: Int, data: Bytes, count: Int) {
  guard unix.write_fd(fd, data)? == data.len() else { fail "short UART write" }
  let deadline = time.monotonic()? + 5000000000
  while exchange(q, "readl 0x235200018")? != f"OK 0x000000000000000{count}" {
    guard time.monotonic()? < deadline else { fail f"expected {count} bytes in UART FIFO" }
    time.sleep(10ms)
  }
}

proc uart(q: ProcessHandle, socket: Path, enabled: Bool) {
  let fd = unix.connect_stream(socket, timeout: 5s)?
  defer unix.close_fd(fd)
  check(q, "writel 0x235200004 0x0")
  check(q, "writel 0x235200008 0x23")
  check(q, "readl 0x235200010", "6")
  fill(q, fd, b"abcdefg", 7)
  check(q, "readl 0x235200010", "7")
  fill(q, fd, b"h", 8)
  check(q, "readl 0x235200010", if enabled { "17" } else { "7" })
  # T8103 UART0 is AIC IRQ 605, word 18 bit 29.
  check(q, "writel 0x23b1041c8 0x20000000")
  check(q, "readl 0x23b102004", "0")
  check(q, "writel 0x235200004 0x1000")
  check(q, "readl 0x23b102004", if enabled { "1025d" } else { "0" })
  check(q, "readl 0x23b102004", "0")
  check(q, "writel 0x23b1041c8 0x20000000")
  check(q, "readl 0x23b102004", if enabled { "1025d" } else { "0" })
  check(q, "writel 0x235200010 0x10")
  check(q, "readl 0x235200010", "7")
  check(q, "writel 0x23b1041c8 0x20000000")
  check(q, "readl 0x23b102004", "0")
  for byte in ["61", "62", "63", "64", "65", "66", "67", "68"] {
    check(q, "readl 0x235200024", byte)
  }
  check(q, "readl 0x235200018", "0")
  check(q, "readl 0x235200010", "6")
}

proc exercise(m: Path, enabled: Bool, disk: Bool) {
  let binary = e"QEMU_SPTM"?
  let storage = if disk and enabled { ",laputa-disk=on" } else { "" }
  let machine = if enabled { f"darwin,t8103-dvfs=on,t8103-uart=on{storage}" } else { "darwin" }
  let socket = fp"{e"HOME"?}/.s/mac-uart-{process.current_pid()?}-{enabled}.sock"
  socket.parent().mkdir()
  guard !socket.exists() else { fail "expected a fresh UART socket" }
  let files = f"bootkc={m}/bootkc-trampoline.macho,dtree={m}/linux.adt,tc={m}/../tc.bin,ramdisk={m}/../ramdisk.bin"
  let argv = [binary, "-machine", f"{machine},{files},args=m01=1 serial=0", "-accel", "tcg", "-S",
    "-display", "none", "-qtest", "stdio", "-qtest-log", "/dev/null",
    "-chardev", f"socket,id=uart,path={socket},server=on,wait=off", "-serial", "chardev:uart",
    "-serial", "null", "-serial", "null", "-serial", "null", "-serial", "null"]
  let q = process.spawn_duplex(process.command_argv(binary, argv), 15s)?
  defer { q.cancel(signal: "TERM", kill_after: 2s) }
  if disk {
    check(q, "readl 0x400000000", if enabled { "74726976" } else { "0" })
    check(q, "readl 0x400000008", "0")
  }
  for cluster in ["210e", "211e"] {
    check(q, f"readq 0x{cluster}20020", if enabled { "1001" } else { "0" })
    check(q, f"readl 0x{cluster}20050", if enabled { "11" } else { "0" })
  }
  check(q, "writeq 0x210e20020 0x2005005")
  check(q, "readl 0x210e20020", if enabled { "5005" } else { "0" })
  check(q, "readl 0x210e20050", if enabled { "55" } else { "0" })
  uart(q, socket, enabled)
  return unless enabled

  check(q, "readl 0x211e20050", "11")
  check(q, "writeq 0x211e20020 0x2001007")
  check(q, "readq 0x211e20020", "1007")
  check(q, "readl 0x211e20050", "77")
  check(q, "readq 0x210e20020", "5005")
  for invalid in ["2001007", "2006001", "2001000", "1001", "82001001"] {
    check(q, f"writeq 0x210e20020 0x{invalid}")
    check(q, "readq 0x210e20020", "5005")
  }
  check(q, "writel 0x210e20020 0x2001001")
  check(q, "writel 0x210e20050 0x11")
  check(q, "readq 0x210e20050", "0")
  check(q, "readw 0x210e20020", "0")
  check(q, "readq 0x210e20020", "5005")
  check(q, "readl 0x210e20050", "55")
  check(q, "writeq 0x210e20020 0x40000505005")
  check(q, "readq 0x210e20020", "40000505005")
  check(q, "readl 0x210e20020", "505005")

  let offsets = ["200f8", "40240", "40250", "440f8", "48400", "70210", "70218"]
  for offset in offsets {
    check(q, f"readq 0x210e{offset}", "0")
    check(q, f"writeq 0x210e{offset} 0x80000000000{offset}")
    check(q, f"writel 0x210e{offset} 0x1234")
  }
  for offset in offsets {
    check(q, f"readq 0x210e{offset}", f"80000000000{offset}")
    check(q, f"readl 0x210e{offset}", "0")
    check(q, f"readq 0x211e{offset}", "0")
  }
  for offset in ["20028", "70020", "70028"] {
    check(q, f"writeq 0x210e{offset} 0xdead")
    check(q, f"readq 0x210e{offset}", "0")
  }
  check(q, "readq 0x211e20020", "1007")
}

cli main(control: Path, disk = false) {
  exercise(control, false, disk)
  exercise(control, true, disk)
  print "T8103 DVFS and UART register checks passed"
}
