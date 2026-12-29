#!/xsh
proc probe(expected: Int) {
  guard process.current_pid()? == 1 else { fail "requires guest PID 1" }
  linux.mount(b"proc", p"/proc", fstype: "proc")
  let auxv = p"/proc/self/auxv".read_bytes()?
  for i in range(auxv.len() / 16) {
    let offset = i * 16
    let tag = bytes.unpack_le(auxv, 8, offset:)?
    break when tag == 0
    if tag == 6 {
      let size = bytes.unpack_le(auxv, 8, offset: offset + 8)?
      let report = json.encode({at_pagesz: size, expected, accepted: size == expected})?
      p"/dev/console".write("XSH " + report + " END\n")
      linux.poweroff()
    }
  }
  fail "AT_PAGESZ missing"
}

probe(args[0] as Int)
