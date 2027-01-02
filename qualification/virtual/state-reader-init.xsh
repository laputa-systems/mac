#!/xsh
##! Read the login identity from a powered-off generation's state partition.
use system.installed_state

const login_files = ["oxish/accounts", "oxish/host_ed25519_key", "passwd", "group"]

proc device() -> Result[Path, Error] {
  let deadline = time.monotonic()? + 20000000000
  while time.monotonic()? < deadline {
    for entry in fs.children(p"/sys/class/block")? {
      let uevent = entry.path / "uevent"
      if f"PARTNAME={installed_state.state_partition_name}" in uevent.read_lines()? { return fp"/dev/{entry.name}" }
    }
    time.sleep(50ms)
  }
  fail "missing state partition"
}

proc read() {
  linux.mount(b"proc", p"/proc", fstype: "proc")
  linux.mount(b"sysfs", p"/sys", fstype: "sysfs")
  linux.mount(b"devtmpfs", p"/dev", fstype: "devtmpfs")
  for file in p"/plan".read_lines()? { linux.insmod(fp"/{file}") }
  let state = p"/state"
  linux.mount(device()?.bytes(), state, fstype: "xfs", options: ["nosuid", "nodev"])
  let etc = state / "etc"
  let files = collect {
    for name in login_files { yield f"{hash.digest_file(etc / name, "sha256")?.hex()} {name}" }
  }
  let home = collect {
    for entry in fs.walk(state / "home", gitignore: false, hidden: true)? {
      yield f"{entry.kind} {entry.mode} {entry.uid} {entry.size} {entry.modified} {entry.path.relative_to(state)}"
    }
  }
  let report = json.encode({host_key: (etc / "oxish/host_ed25519_key.pub").read_text()?.trim(), files, home: home |> sort})?
  linux.umount(state)
  p"/dev/console".write(f"XSH {report} END\n")
}

guard process.current_pid()? == 1 else { exit 1 }
if let Err(problem) = read() { p"/dev/console".write(f"STATE_READER_FAILED {problem.message}\n") }
linux.poweroff()
