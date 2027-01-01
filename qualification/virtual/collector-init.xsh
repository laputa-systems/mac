#!/xsh
##! Guest-only identities. The real collector must refuse the virtual board.
use qualification.hardware.collector
use qualification.hardware.boot_record
use system.first_boot

proc check() {
  # CPIO preserves the build user's UID. Match the installed package ownership.
  for dir in [p"/usr", p"/etc", p"/run", p"/home", p"/root"] {
    fs.set_owner(dir, uid: 0, gid: 0)
    for entry in fs.walk(dir, gitignore: false)? {
      fs.set_owner(entry.path, uid: 0, gid: 0)
    }
  }
  linux.mount(b"proc", p"/proc", fstype: "proc")
  linux.mount(b"sysfs", p"/sys", fstype: "sysfs")
  linux.mount(b"devtmpfs", p"/dev", fstype: "devtmpfs")
  linux.link_up("lo")
  let keygen = p"/usr/bin/oxish-keygen"
  for key in ["/host", "/client", "/other"] { run $keygen "-f" $key }
  let fingerprint = run.text $keygen "-l" "-f" "/host"
  let pin = fingerprint.words()[1]
  let id = b"virtual-collector".sha256().hex()
  let receipt = json.encode({format: "laputa-generation-1", target: "aarch64-linux-musl", generation_sha256: id})?
  p"/var/lib/laputa".mkdir()
  p"/var/lib/laputa/generation.json".write(receipt, mode: 0o644)
  let digest = bytes.from_text(receipt).sha256().hex()
  let boot_id = p"/proc/sys/kernel/random/boot_id".read_text()?.trim()
  let record = p"/run/j313-init.json"
  record.write(json.encode({boot_id, receipt_sha256: digest, pid1_exe: "/newroot/usr/bin/xsh"})?, mode: 0o644)
  let access = collector.provision(p"/client.pub".read_text()?, digest)?
  p"/state/etc".mkdir()
  p"/state/etc/group".write("root:x:0:\nxinit-admin:x:80:\n")
  first_boot.apply(p"/state", access.document)
  for name in ["passwd", "group", "oxish/accounts"] {
    fs.install(fp"/state/etc/{name}", fp"/etc/{name}", 0o644, parents: true)
  }
  guard p"/etc/oxish/accounts".read_text()? == access.accounts else { fail "wrong login policy" }
  p"/home/probe".mkdir()
  let service = spawn run /usr/bin/oxish-server "--mode" "login" "--bind" "127.0.0.1" "--port" "2222" "--host-key-file" "/host" "--accounts" "/etc/oxish/accounts" "--passwd-file" "/etc/passwd" "--group-file" "/etc/group" ?
  defer service.cancel(signal: "TERM", kill_after: 2s)
  let command = boot_record.collector_command(digest)?
  let peer = "probe@127.0.0.1"
  let client = p"/usr/bin/ssh"
  let options = ["-F", "none", "-p", "2222", "-T", "-i", "/client", "--host-key", pin, peer]
  let script = p"/usr/lib/laputa/qualification/run-j313.xsh"
  let native = script.read_text()?
  script.write(p"/fixture".read_text()?)
  let expected = json.encode({board: "j313", release: "7.4.0-aurora26", at_pagesz: 16384,
    generation_sha256: id, receipt_sha256: digest, root_readonly: true, sig_enforce: true})?
  var ready = false
  var last_error = ""
  for _ in range(30) {
    let result = run.capture --text --timeout=10s $client @options $command
    if result.status.ok {
      guard result.stdout.trim() == expected else { fail f"wrong collector report: {result.stdout}" }
      ready = true
      break
    }
    last_error = result.stderr
    time.sleep(100ms)
  }
  guard ready else { fail f"no restricted session: {last_error}" }
  for request in [[], ["unexpected"], [boot_record.collector_command(b"other".sha256().hex())?]] {
    let result = run.capture --text --timeout=10s $client @options @request
    guard !result.status.ok and result.stdout == "" else { fail "unexpected command accepted" }
  }
  for pair in [["/other", pin], ["/client", "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"]] {
    let result = run.capture --text --timeout=10s $client "-F" "none" "-p" "2222" "-T" "-i" ${pair[0]} "--host-key" ${pair[1]} $peer $command
    guard !result.status.ok and result.stdout == "" else { fail "wrong client or host key accepted" }
  }
  record.chmod(0o666)
  let untrusted = run.capture --text --timeout=10s $client @options $command
  guard !untrusted.status.ok and "untrusted init observation" in untrusted.stderr else { fail "writable observation accepted" }
  record.chmod(0o644)
  let again = run.text --timeout=10s $client @options $command
  guard again.trim() == expected else { fail "session lost after denial" }
  script.write(native)
  let rejected = run.capture --text --timeout=10s $client @options $command
  guard !rejected.status.ok and rejected.stdout == "" and "wrong J313 compatible list" in rejected.stderr else {
    fail f"expected native board refusal: {rejected.stderr}"
  }
  p"/dev/console".write("XSH restricted-collector-ok END\n")
}

guard process.current_pid()? == 1 and p"/fixture".exists() else { exit 1 }
if let Err(problem) = check() { p"/dev/console".write(f"COLLECTOR_FAILED {problem.message}\n") }
linux.poweroff()
