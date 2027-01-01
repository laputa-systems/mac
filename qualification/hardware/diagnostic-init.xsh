#!/xsh
const console = p"/dev/console"
const interpreter = p"/newroot/usr/bin/xsh"
type Scanner = {pid: Int, start_time_ms: Int}
type Receipt = {generation_sha256: Str}
enum FirmwareStatus: Str { CatalogOnly = "catalog-only", Bound = "bound" }
type FirmwareBinding = {catalog_sha256: Str, status: FirmwareStatus, vendorfw_sha256: Str, binding: Str}
type ServiceHealth = {name: Str, state: Str}
type ServiceReady = {name: Str, boottime_ns: Int}
type BootTimings = {first_userspace_boottime_ns: Int, service_ready_boottime_ns: List[ServiceReady]}
type HealthReport = {format: Str, generation_id: Str, boot_serial: Int, root_digest: Str, profile: Str,
  services: List[ServiceHealth], timings: BootTimings}
type BootMarker = {generation_id: Str, boot_serial: Int}
enum DiagnosticFailure: Str {
  FirmwareArchiveChanged = "firmware-archive-changed",
  UnboundFirmwareArchive = "unbound-firmware-archive",
  MissingGenerationReceipt = "missing-generation-receipt",
}
type FailureNotice = {reason: DiagnosticFailure}
const firmware_runtime = p"/run/laputa-firmware"
const firmware_active = p"/run/laputa-firmware/vendorfw"

proc announce_failure(reason: DiagnosticFailure) {
  console.write(f"LAPUTA_DIAGNOSTIC_FAILURE {json.encode(FailureNotice(reason:))?}\n")
}


proc page_size() -> Result[Int] {
  let auxv = p"/proc/self/auxv".read_bytes()?
  for index in range(auxv.len() / 16) {
    let offset = index * 16
    let tag = bytes.unpack_le(auxv, 8, offset:)?
    break when tag == 0
    return bytes.unpack_le(auxv, 8, offset: offset + 8)? when tag == 6
  }
  fail "AT_PAGESZ missing"
}

proc root_override() -> Str {
  for field in p"/proc/cmdline".read_text()?.fields() {
    if field.starts_with("laputa.root=") { return field[12..] }
  }
  ""
}

proc candidates(override: Str) -> Result[List[Str]] {
  if override != "" and override != "auto" { return [override] }
  collect {
    for line in p"/proc/partitions".read_lines()? {
      let fields = line.fields()
      if fields.len() == 4 and rx"^vd[a-z][0-9]+$".matches(fields[3]) {
        yield f"/dev/{fields[3]}"
      }
    }
  } |> sort
}

proc probe_root(expected: Str) -> Result[Bool] {
  p"/newroot".mkdir()
  let override = root_override()
  var observed = ""
  let deadline = time.monotonic()? + 30000000000
  while time.monotonic()? < deadline {
    let devices = candidates(override)?
    if !devices.is_empty() {
      for device in devices {
        if let Err(_) = linux.mount(bytes.from_text(device), p"/newroot", fstype: "ext4", options: ["ro", "noload"]) {
          continue
        }
        let receipt = p"/newroot/var/lib/laputa/generation.json"
        if receipt.exists() {
          observed = hash.digest_file(receipt, "sha256")?.hex()
          return true when observed == expected
        }
        linux.umount(p"/newroot")
      }
    }
    time.sleep(100ms)
  }
  guard observed != "" else { fail "no external root supplied a generation receipt" }
  let refusal = json.encode({expected_sha256: expected, rejected_sha256: observed})?
  console.write(f"XSH {refusal} END\n")
  false
}

proc stage_firmware() {
  let binding_file = p"/firmware-binding.json"
  let catalog_file = p"/firmware-manifest.json"
  guard binding_file.is_file() and catalog_file.is_file() else { fail "missing firmware catalog or binding" }
  let binding = json.read(binding_file)?.require_exact(FirmwareBinding)?
  guard hash.sha256(catalog_file)?.hex() == binding.catalog_sha256 else { fail "firmware catalog changed" }
  match binding.status {
    CatalogOnly => {
      guard binding.vendorfw_sha256 == "" and binding.binding == "" and !p"/firmware.cpio".exists() else {
        announce_failure(.UnboundFirmwareArchive)
        fail "unbound firmware carried an archive"
      }
      console.write("LAPUTA_FIRMWARE_CATALOG_ONLY\n")
    }
    Bound => {
      guard rx"^sha256:[0-9a-f]{64}$".matches(binding.binding) and binding.binding[7..] == binding.vendorfw_sha256 else {
        fail "invalid firmware binding"
      }
      guard p"/firmware.cpio".is_file() else { fail "bound firmware archive is missing" }
      if !p"/run".exists() { p"/run".mkdir() }
      firmware_runtime.mkdir()
      linux.mount(b"tmpfs", firmware_runtime, fstype: "tmpfs", options: ["nosuid", "nodev", "mode=0700"])
      let work = p"/run/laputa-firmware/work"
      work.mkdir()
      let copy = p"/run/laputa-firmware/work/firmware.cpio"
      let _ = fs.copy_file(p"/firmware.cpio", copy, overwrite: false)?
      guard hash.digest_file(copy, "sha256")?.hex() == binding.vendorfw_sha256 else {
        announce_failure(.FirmwareArchiveChanged)
        fail "firmware archive changed"
      }
      let extracted = p"/run/laputa-firmware/work/extracted"
      archive.extract(copy, extracted, .Cpio, links: .Refuse)
      let vendor = p"/run/laputa-firmware/work/extracted/vendorfw"
      let manifest = p"/run/laputa-firmware/work/extracted/vendorfw/.vendorfw.manifest"
      guard manifest.is_file() and manifest.metadata()?.size > 0 else { fail "incomplete vendor firmware" }
      copy.remove()
      vendor.rename(to: firmware_active, overwrite: false)
      let search = p"/sys/module/firmware_class/parameters/path"
      guard search.exists() else { fail "kernel firmware search path is unavailable" }
      search.write(f"{firmware_active}")
      console.write(f"LAPUTA_FIRMWARE_BOUND {binding.vendorfw_sha256}\n")
    }
  }
}

proc prepare_state() {
  let status = process.run(process.command_argv("/xsh", ["/xsh", "/prepare-state.xsh", "--", "/newroot", "/state"],
    env: {XSH_MODULE_PATH: "/usr/lib/laputa-state"}))?
  guard status.ok else { fail "state preparation failed" }
}

enum SignaturePolicy: Str { Enforced = "Y", Optional = "N" }

proc signature_policy() -> Result[SignaturePolicy] {
  let raw = p"/sys/module/module/parameters/sig_enforce".read_text()?.trim()
  let policy = match raw {
    "Y" => Enforced
    "N" => Optional
    else => { fail f"unknown signature policy {raw}" }
  }
  guard policy == .Enforced else { fail "module signatures optional" }
  policy
}

proc start() {
  for dir in [p"/proc", p"/sys", p"/dev"] {
    if !dir.exists() { dir.mkdir() }
  }
  linux.mount(b"proc", p"/proc", fstype: "proc")
  linux.mount(b"sysfs", p"/sys", fstype: "sysfs")
  linux.mount(b"devtmpfs", p"/dev", fstype: "devtmpfs")
  let _ = signature_policy()?
  stage_firmware()
  for file in p"/plan".read_lines()? { linux.insmod(fp"/mods/{file}") }
  let receipt_path = p"/receipt.sha256"
  guard receipt_path.exists() else {
    announce_failure(.MissingGenerationReceipt)
    fail "generation receipt digest is missing"
  }
  let expected = receipt_path.read_text()?.trim()
  guard rx"^[0-9a-f]{64}$".matches(expected) else { fail "invalid baked receipt digest" }
  if !probe_root(expected)? {
    linux.poweroff()
    fail "poweroff returned after receipt rejection"
  }
  prepare_state()
  guard p"/newroot/usr/bin/xsh".executable() and p"/newroot/init".exists() else { fail "missing generation init" }
  p"/overlay".mkdir()
  linux.mount(b"tmpfs", p"/overlay", fstype: "tmpfs", options: ["nosuid", "nodev"])
  p"/overlay/upper".mkdir()
  p"/overlay/upper/qualification".mkdir()
  p"/overlay/work".mkdir()
  for name in ["run-j313.xsh", "j313.xsh"] {
    let _ = fs.copy_file(fp"/usr/lib/laputa/qualification/{name}", fp"/overlay/upper/qualification/{name}", overwrite: false)?
  }
  linux.mount(b"overlay", p"/newroot/usr/lib/laputa", fstype: "overlay",
    options: ["lowerdir=/newroot/usr/lib/laputa,upperdir=/overlay/upper,workdir=/overlay/work"])
  linux.mount(b"devtmpfs", p"/newroot/dev", fstype: "devtmpfs")
  linux.mount(b"tmpfs", p"/newroot/var/log", fstype: "tmpfs", options: ["nosuid", "nodev", "noexec"])
  let _ = process.spawn(process.command_argv("/xsh", ["/xsh", "/init", "--", "observe", expected], stderr: console))?
  linux.chroot(p"/newroot")
  unix.exec(process.command_argv("/init", ["/init"], cwd: p"/"))
}

proc diagnostic_health(generation_sha256: Str) -> Result[Str] {
  let health_path = p"/newroot/run/laputa-health.json"
  let deadline = time.monotonic()? + 180000000000
  while !health_path.exists() {
    guard time.monotonic()? < deadline else { fail "maintained health report timeout" }
    time.sleep(100ms)
  }
  let health = json.decode(health_path.read_text()?)?.require_exact(HealthReport)?
  guard health.format == "laputa-guest-health-1" and health.profile == "qemu-maintained-xtty" and
    health.root_digest == generation_sha256 else { fail "maintained health report differs" }
  let oxish = [service for service in health.services if service.name == "oxish"]
  let firewall = [service for service in health.services if service.name == "firewall"]
  guard oxish.len() == 1 and oxish[0].state == "running" else { fail "oxish is not running" }
  guard firewall.len() == 1 and firewall[0].state == "running" else { fail "firewall is not running" }
  let host_key = p"/newroot/etc/oxish/host_ed25519_key"
  let accounts = p"/newroot/etc/oxish/accounts"
  guard host_key.exists() and host_key.metadata()?.size > 0 else { fail "missing oxish host key" }
  guard accounts.exists() and accounts.metadata()?.size > 0 else { fail "missing oxish accounts" }
  let markers = p"/newroot/var/log/boot-markers.log"
  let marker_deadline = time.monotonic()? + 15000000000
  var matched = false
  while time.monotonic()? < marker_deadline {
    if markers.exists() {
      for line in markers.read_text()?.lines() {
        continue when line.trim() == ""
        let marker = json.decode(line)?.require(BootMarker)?
        if marker.generation_id == health.generation_id and marker.boot_serial == health.boot_serial {
          matched = true
        }
      }
      break when matched
    }
    time.sleep(100ms)
  }
  guard markers.exists() else { fail "missing boot marker log" }
  let marker_lines = [line for line in markers.read_text()?.lines() if line.trim() != ""]
  guard matched else { fail "boot marker was not appended" }
  let summary = {health: health, host_key_sha256: hash.digest_file(host_key, "sha256")?.hex(),
    accounts_sha256: hash.digest_file(accounts, "sha256")?.hex(), boot_markers: marker_lines.len()}
  Ok(json.encode(summary)?)
}

proc observe(receipt: Str) {
  let deadline = time.monotonic()? + 60000000000
  let marker = p"/newroot/run/xinit/scanner.json"
  while time.monotonic()? < deadline {
    time.sleep(100ms)
    continue unless marker.exists()
    let scanner = json.decode(marker.read_text()?)?.require_exact(Scanner)?
    let pid = scanner.pid
    guard p"/proc/1/exe".readlink()? == interpreter else { fail "wrong PID 1 interpreter" }
    guard p"/proc/1/root".readlink()? == p"/newroot" else { fail "wrong PID 1 root" }
    let init = p"/proc/1/cmdline".read_text()?.split("\x00")
    guard init == ["/bin/xsh", "--", "/init", ""] else { fail f"wrong PID 1 argv {json.encode(init)?}" }
    let argv = fp"/proc/{pid}/cmdline".read_text()?.split("\x00")
    guard argv == ["/bin/xsh", "--", "/usr/bin/xinit", "scan", "boot", ""] else { fail f"wrong scanner argv {json.encode(argv)?}" }
    guard fp"/proc/{pid}/exe".readlink()? == interpreter and
      fp"/proc/{pid}/root".readlink()? == p"/newroot" else { fail "wrong scanner interpreter or root" }
    let roots = [line.fields() for line in p"/proc/self/mounts".read_lines()? if line.fields().len() == 6 and line.fields()[1] == "/newroot"]
    guard roots.len() == 1 and roots[0][2] == "ext4" and "ro" in roots[0][3].split(",") else { fail "expected read-only ext4 root" }
    let raw = p"/newroot/var/lib/laputa/generation.json".read_bytes()?
    guard raw.sha256().hex() == receipt else { fail "running generation receipt changed" }
    let generation = json.decode(raw as Str)?.require(Receipt)?
    if "laputa.tether=1" in p"/proc/cmdline".read_text()?.fields() {
      let boot_id = p"/proc/sys/kernel/random/boot_id".read_text()?.trim()
      let proof = p"/newroot/run/j313-init.json"
      proof.write_atomic(json.encode({boot_id, receipt_sha256: receipt, pid1_exe: interpreter.display()})?)
      proof.chmod(0o644)
      console.write("LAPUTA_J313_INIT_VERIFIED\n")
      return
    }
    if "LAPUTA_DIAGNOSTIC_HEALTH=1" in p"/proc/cmdline".read_text()?.fields() {
      let summary = diagnostic_health(generation.generation_sha256)?
      console.write(f"LAPUTA_DIAGNOSTIC_HEALTH {summary}\n")
    }
    let report = json.encode({board: "j313-diagnostic", at_pagesz: page_size()?, receipt_sha256: receipt,
      generation_sha256: generation.generation_sha256,
      root_readonly: true, sig_enforce: signature_policy()?, pid1_exe: interpreter.display(), scanner_pid: pid})?
    console.write(f"XSH {report} END\n")
    return
  }
  fail "xinit scanner timeout"
}

if process.current_pid()? == 1 {
  if let Err(err) = start() {
    console.write(f"DIAGNOSTIC_FAILED {err.message}\n")
    linux.poweroff()
  }
} else {
  guard args.len() == 2 and args[0] == "observe" and process.parent_pid()? == 1 and
      p"/proc/self/exe".readlink()? == p"/xsh" else { exit 1 }
  if let Err(err) = observe(args[1]) {
    console.write(f"DIAGNOSTIC_FAILED {err.message}\n")
  } else if "laputa.tether=1" in p"/proc/cmdline".read_text()?.fields() {
    exit 0
  }
  linux.poweroff()
}
