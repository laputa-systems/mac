##! Only in the loopback guest. Board and mounts are synthetic.
use j313

cli main(expected: Str, observed = false) {
  guard observed and user.current()?.uid == 1000 else { fail "wrong login identity or arguments" }
  j313.verify_observer(expected)
  guard p"/proc/1/cmdline".read_bytes()?.len() > 0 else { fail "PID 1 arguments unavailable" }
  guard p"/sys/module/module/parameters/sig_enforce".read_text()?.trim() == "Y" else { fail "module signatures optional" }
  let pages = j313.page_size(p"/proc/self/auxv".read_bytes()?)?
  let release = p"/proc/sys/kernel/osrelease".read_text()?.trim()
  let generation = j313.check(b"apple,j313\x00apple,t8103\x00apple,arm-platform\x00", pages, release,
    ["/dev/fixture / ext4 ro 0 0"], p"/var/lib/laputa/generation.json".read_bytes()?, expected)?
  print (json.encode({board: "j313", release, at_pagesz: pages, generation_sha256: generation.sha256,
    receipt_sha256: expected, root_readonly: true, sig_enforce: true})?)
}
