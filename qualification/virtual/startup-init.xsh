#!/xsh
proc check() {
  guard process.current_pid()? == 1 else { fail "requires guest PID 1" }
  linux.mount(b"proc", p"/proc", fstype: "proc")
  let auxv = p"/proc/self/auxv".read_bytes()?
  for i in range(auxv.len() / 16) {
    let tag = bytes.unpack_le(auxv, 8, offset: i * 16)?
    break when tag == 0
    continue unless tag == 6
    let pages = bytes.unpack_le(auxv, 8, offset: i * 16 + 8)?
    let result = run.capture --text /candidate --version
    let report = json.encode({pages, success: result.status.ok, exited_127: result.status.exited_with(127), version: result.stdout.trim(), diagnostics: result.stderr.trim()})?
    p"/dev/console".write(f"XSH {report} END\n")
    return
  }
  fail "missing page size"
}
if let Err(err) = check() { p"/dev/console".write(f"STARTUP_FAILED {err.message}\n") }
linux.poweroff()
