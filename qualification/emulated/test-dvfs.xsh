proc check(qemu: ProcessHandle, request: Str, hex = "") {
  let input = bytes.from_text(request + "\n")
  var sent = 0
  while sent < input.len() {
    sent += qemu.write_stdin(input[sent..])?
  }
  let expected = if hex == "" { "OK" } else { "OK 0x" + "0000000000000000"[hex.byte_len()..] + hex }
  let reply = qemu.read_stdout_line(128)?
  guard reply != null else { fail f"{request}: QEMU closed qtest" }
  let actual = reply as Str
  guard actual == expected else { fail f"{request}: expected {expected}, got {actual}" }
}

proc exercise(m: Path, enabled: Bool) {
  let binary = e"QEMU_SPTM"?
  let machine = if enabled { "darwin,t8103-dvfs=on" } else { "darwin" }
  let files = f"bootkc={m}/bootkc-trampoline.macho,dtree={m}/linux.adt,tc={m}/../tc.bin,ramdisk={m}/../ramdisk.bin"
  let argv = [binary, "-machine", f"{machine},{files},args=m01=1 serial=0", "-accel", "tcg", "-S",
    "-display", "none", "-qtest", "stdio", "-qtest-log", "/dev/null",
    "-serial", "null", "-serial", "null", "-serial", "null", "-serial", "null", "-serial", "null"]
  let q = process.spawn_duplex(process.command_argv(binary, argv), 15s)?
  defer { q.cancel(signal: "TERM", kill_after: 2s) }
  for cluster in ["210e", "211e"] {
    check(q, f"readq 0x{cluster}20020", if enabled { "1001" } else { "0" })
    check(q, f"readl 0x{cluster}20050", if enabled { "11" } else { "0" })
  }
  check(q, "writeq 0x210e20020 0x2005005")
  check(q, "readl 0x210e20020", if enabled { "5005" } else { "0" })
  check(q, "readl 0x210e20050", if enabled { "55" } else { "0" })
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

cli main(control: Path) {
  exercise(control, false)
  exercise(control, true)
  print "T8103 DVFS register checks passed"
}
