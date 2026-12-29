#!/xsh
proc start() {
  linux.mount(b"proc", p"/proc", fstype: "proc")
  linux.mount(b"sysfs", p"/sys", fstype: "sysfs")
  linux.mount(b"devtmpfs", p"/dev", fstype: "devtmpfs")
  let enforce = p"/sys/module/module/parameters/sig_enforce"
  enforce.write("1\n")
  guard enforce.read_text()?.trim() == "Y" else { fail "module signatures optional" }
  for file in p"/plan".read_lines()? {
    if let Err(problem) = linux.insmod(fp"/modules/{file}") { fail f"{file}: {problem.message}" }
  }
  let auxv = p"/proc/self/auxv".read_bytes()?
  var size = 0
  for index in range(auxv.len() / 16) {
    let offset = index * 16
    let tag = bytes.unpack_le(auxv, 8, offset:)?
    break when tag == 0
    if tag == 6 { size = bytes.unpack_le(auxv, 8, offset: offset + 8)? }
  }
  guard size == 16384 else { fail f"unexpected AT_PAGESZ {size}" }
  let deadline = time.monotonic()? + 30000000000
  while !p"/dev/vda1".exists() {
    guard time.monotonic()? < deadline else { fail "no root disk" }
    time.sleep(100ms)
  }
  linux.mount(b"/dev/vda1", p"/root", fstype: "ext4")
  linux.mount(b"devtmpfs", p"/root/dev", fstype: "devtmpfs")
  p"/dev/console".write(f"AURORA_TERMINAL AT_PAGESZ={size} sig_enforce=Y\n")
  linux.chroot(p"/root")
  # A logical cd can leave the inherited kernel cwd outside the new root.
  unix.exec(process.command_argv("/init", ["/init"], cwd: p"/"))
}

guard process.current_pid()? == 1 else { exit 1 }
if let Err(err) = start() {
  p"/dev/console".write(f"LAPUTA_TINYLAND_TERMINAL_PROOF_FAILED {err.message}\n")
  linux.poweroff()
}
