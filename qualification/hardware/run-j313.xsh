use j313

cli main(expected: Str, observed = false) {
  let host = system.uname()?
  guard host.sysname == "Linux" and host.machine == "aarch64" else { fail "requires ARM64 Linux" }
  let pages = j313.page_size(p"/proc/self/auxv".read_bytes()?)?
  let release = p"/proc/sys/kernel/osrelease".read_text()?.trim()
  let generation = j313.check(p"/sys/firmware/devicetree/base/compatible".read_bytes()?, pages, release,
    p"/proc/self/mounts".read_lines()?, p"/var/lib/laputa/generation.json".read_bytes()?, expected)?
  guard p"/sys/module/module/parameters/sig_enforce".read_text()?.trim() == "Y" else { fail "module signatures optional" }
  if observed {
    j313.verify_observer(expected)
  } else {
    guard p"/proc/1/exe".readlink()? == p"/usr/bin/xsh" else { fail "unexpected init interpreter" }
  }
  guard p"/proc/1/cmdline".read_bytes()? == b"/bin/xsh\x00--\x00/init\x00" else { fail "unexpected init" }
  print (json.encode({board: "j313", release, at_pagesz: pages, generation_sha256: generation.sha256, receipt_sha256: expected,
    root_readonly: true, sig_enforce: true})?)
}
