#!/xsh
const policy = p"/sys/devices/system/cpu/cpufreq/policy0"

proc expect(file: Path, value: Str) {
  let actual = file.read_text()?.trim()
  guard actual == value else { fail f"{file}: expected {value}, got {actual}" }
}

proc live_modules() -> Result[List[Str]] {
  [line.fields()[0] for line in p"/proc/modules".read_lines()? if line.fields()[4] == "Live"]
}

proc cooling_probe(rates: List[Int]) -> Result[List[Int]] {
  let thermal = p"/sys/class/thermal"
  let devices = [entry.path for entry in fs.children(thermal)? if entry.name.starts_with("cooling_device") and fp"{entry.path}/type".read_text()?.trim() == "cpufreq-cpu0"]
  guard devices.len() == 1 else { fail "expected one CPU0 cooling device" }
  let device = devices[0]
  let control = fp"{device}/cur_state"
  expect(fp"{device}/max_state", "4")
  expect(control, "0")
  var limits = []
  for state in [2, 4, 0] {
    control.write(f"{state}\n")
    expect(control, f"{state}")
    let target = rates[4 - state]
    let maximum = fp"{policy}/scaling_max_freq"
    let deadline = time.monotonic()? + 2000000000
    while maximum.read_text()?.trim() != f"{target}" {
      guard time.monotonic()? < deadline else { fail f"cooling state {state} did not set limit {target}" }
      time.sleep(10ms)
    }
    let current = fp"{policy}/cpuinfo_cur_freq".read_text()?.trim() as Int
    guard current == target else { fail f"cooling state {state}: expected {target}, got {current}" }
    limits = [@limits, current]
  }
  limits
}

enum Mode: Str { Domain = "domain", NoDomain = "no-domain", NoOpp = "no-opp" }
type Report = {mode: Mode, live: List[Str], khz: List[Int], cooling: List[Int]}

proc probe() -> Result[Report] {
  linux.mount(b"proc", p"/proc", fstype: "proc")
  linux.mount(b"sysfs", p"/sys", fstype: "sysfs")
  expect(p"/sys/module/module/parameters/sig_enforce", "Y")
  let modes = [word[4..] for word in p"/proc/cmdline".read_text()?.fields() if word.starts_with("m02=")]
  guard modes.len() == 1 else { fail "expected one CPU domain case" }
  let mode = modes[0].require(Mode)?
  let cpufreq = p"/modules/apple-soc-cpufreq.ko"
  if mode != .Domain {
    if let Err(problem) = linux.insmod(cpufreq) {
      guard problem.errno == 19 else { fail f"expected ENODEV: {problem.message}" }
    } else { fail "cpufreq accepted incomplete topology" }
    guard !policy.exists() and !p"/sys/module/apple_soc_cpufreq".exists() else { fail "failed driver still active" }
    return Ok(Report(mode:, live: live_modules()?, khz: [], cooling: []))
  }
  linux.insmod(cpufreq)
  expect(fp"{policy}/scaling_driver", "apple-cpufreq")
  expect(fp"{policy}/affected_cpus", "0")
  expect(fp"{policy}/related_cpus", "0")
  fp"{policy}/scaling_governor".write("userspace\n")
  expect(fp"{policy}/scaling_governor", "userspace")
  let rates = [freq as Int for freq in fp"{policy}/scaling_available_frequencies".read_text()?.fields()]
  guard rates.len() == 5 else { fail "expected five CPU0 frequencies" }
  var khz = []
  for freq in rates {
    fp"{policy}/scaling_setspeed".write(f"{freq}\n")
    khz = [@khz, fp"{policy}/cpuinfo_cur_freq".read_text()?.trim() as Int]
  }
  let cooling = cooling_probe(rates)?
  for file in p"/plan".read_lines()? {
    if let Err(problem) = linux.insmod(fp"/modules/{file}") { fail f"{file}: {problem.message}" }
  }
  guard p"/sys/module/apple_soc_cpufreq/holders/macsmc_hwmon".exists() else { fail "missing thermal owner dependency" }
  for driver in ["aurora", "drm_aurora"] {
    guard fp"/sys/module/macsmc_hwmon/holders/{driver}".exists() else { fail f"{driver} missing fan dependency" }
    guard fp"/sys/bus/platform/drivers/{driver}".exists() else { fail f"{driver} did not register" }
  }
  Report(mode:, live: live_modules()?, khz:, cooling:)
}

guard process.current_pid()? == 1 else { exit 1 }
match probe() {
  Ok(report) => { p"/dev/console".write("XSH " + json.encode(report)? + " END\n") }
  Err(err) => { p"/dev/console".write(f"CPU domain failure {err.message}\n") }
}
linux.poweroff()
