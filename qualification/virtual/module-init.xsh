#!/xsh
proc refuse(file: Str, errno: Int) -> Result[Unit] {
  let driver = fp"/modules/{file}.ko"
  guard driver.exists() else { fail f"missing {file}" }
  if let Err(problem) = linux.insmod(driver) {
    guard problem.errno == errno else { fail f"{file}: expected errno {errno}, got {problem.message}" }
  } else {
    fail f"unexpected load of {file}"
  }
}

proc probe() -> Result[List[Str]] {
  linux.mount(b"proc", p"/proc", fstype: "proc")
  linux.mount(b"sysfs", p"/sys", fstype: "sysfs")
  guard p"/sys/module/module/parameters/sig_enforce".read_text()?.trim() == "Y" else { fail "module signatures optional" }
  refuse("unsigned", 129)
  refuse("apple-soc-cpufreq", 19)
  var loaded = []
  for file in p"/plan".read_lines()? {
    if let Err(problem) = linux.insmod(fp"/modules/{file}") { fail f"{file}: {problem.message}" }
    loaded = [@loaded, file.replace(".ko", with: "").replace("-", with: "_")]
  }
  for driver in ["macsmc-hwmon", "aurora", "drm_aurora"] {
    refuse(driver, 2)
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
