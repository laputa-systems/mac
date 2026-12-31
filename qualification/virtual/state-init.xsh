#!/xsh
use system.installed_state
use installer.state_seed

proc check() {
  linux.mount(b"proc", p"/proc", fstype: "proc")
  linux.mount(b"sysfs", p"/sys", fstype: "sysfs")
  linux.mount(b"devtmpfs", p"/dev", fstype: "devtmpfs")
  guard p"/sys/module/module/parameters/sig_enforce".read_text()?.trim() == "Y" else { fail "unsigned modules allowed" }
  for file in p"/plan".read_lines()? { linux.insmod(fp"/{file}") }
  let deadline = time.monotonic()? + 20000000000
  while !p"/sys/block/vdb/ro".exists() {
    guard time.monotonic()? < deadline else { fail "missing state" }
    time.sleep(50ms)
  }
  guard p"/sys/block/vda/ro".read_text()?.trim() == "1" and p"/sys/block/vdb/ro".read_text()?.trim() == "0" else { fail "wrong drive roles" }
  let root = p"/root"
  let state = p"/state"
  linux.mount(b"/dev/vda", root, fstype: "ext4", options: ["ro", "noload"])
  p"/run".mkdir()
  p"/var".mkdir()
  linux.mount(b"/root/var", p"/var", options: ["bind"])
  let partitioned = p"/state-label".exists()?
  if partitioned {
    let label = p"/state-label".read_text()?
    guard f"PARTNAME={label}" in p"/sys/block/vdb/vdb3/uevent".read_lines()? else { fail "wrong GPT state partition" }
  }
  let device = if partitioned { b"/dev/vdb3" } else { b"/dev/vdb" }
  linux.mount(device, state, fstype: "xfs", options: ["nosuid", "nodev"])
  let expected = p"/receipt".read_text()?
  let receipt = root / "var/lib/laputa/generation.json"
  guard json.get(json.read(receipt)?, ["generation_sha256"], "").require(Str)? == expected else { fail "wrong generation" }
  let prior = p"/prior".read_text()?
  if prior == "" {
    assert installed_state.check_state_trees(state) is Err(_)
    state_seed.seed_state(root, state, null)
  }
  installed_state.check_state_trees(state)
  guard installed_state.bind_state(state, p"/")?.is_empty() else { fail "incomplete state" }
  guard json.get(json.read(p"/var/lib/laputa/generation.json")?, ["generation_sha256"], "").require(Str)? == expected else { fail "state hid receipt" }
  let saved = p"/home/sequence"
  if prior == "" {
    guard !saved.exists() else { fail "stale state" }
  } else {
    guard saved.read_text()? == prior else { fail "lost writes" }
  }
  saved.write(prior + expected)
  guard (state / "home/sequence").read_text()? == prior + expected else { fail "missing bind" }
  for target in [p"/var/lib/laputa/root.json", p"/var/lib/laputa/generation.json", p"/var/lib/xsh-pm",
    p"/var", p"/home", p"/etc", state, p"/var", root] {
    if let Err(problem) = linux.umount(target) { fail f"unmount {target}: {problem.message}" }
  }
  p"/dev/console".write(f"XSH {expected} END\n")
}

guard process.current_pid()? == 1 else { exit 1 }
if let Err(problem) = check() { p"/dev/console".write(f"STATE_FAILED {problem.message}\n") }
linux.poweroff()
