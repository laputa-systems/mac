#!/xsh
proc probe() -> Result[List[Str]] {
  linux.mount(b"proc", p"/proc", fstype: "proc")
  linux.mount(b"sysfs", p"/sys", fstype: "sysfs")
  guard p"/sys/module/module/parameters/sig_enforce".read_text()?.trim() == "Y" else { fail "module signatures optional" }
  if let Err(err) = linux.insmod(p"/modules/apple-soc-cpufreq.ko") {
    guard err.errno == 19 else { fail f"expected ENODEV, got {err.message}" }
  } else {
    fail "unexpected Apple CPU frequency driver on virt"
  }
  var loaded = []
  for file in p"/plan".read_lines()? {
    if let Err(problem) = linux.insmod(fp"/modules/{file}") { fail f"{file}: {problem.message}" }
    loaded = [@loaded, file.replace(".ko", with: "").replace("-", with: "_")]
  }
  let live = [line.fields()[0] for line in p"/proc/modules".read_lines()? if line.fields()[4] == "Live"]
  for name in loaded {
    guard name in live else { fail f"{name} missing from live modules" }
  }
  loaded
}

guard process.current_pid()? == 1 else { exit 1 }
match probe() {
  Ok(loaded) => { p"/dev/console".write("XSH " + json.encode(loaded)? + " END\n") }
  Err(err) => { p"/dev/console".write(f"module load failure {err.message}\n") }
}
linux.poweroff()
