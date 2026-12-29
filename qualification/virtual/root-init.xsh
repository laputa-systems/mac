#!/xsh
const console = p"/dev/console"
const interpreter = p"/root/usr/bin/xsh"
type Scanner = {pid: Int, start_time_ms: Int}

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

proc mount_generation() {
  if p"/virtio_mmio.ko".exists() {
    guard !p"/root.ext4".exists() and !p"/loop.ko".exists() else { fail "ambiguous root" }
    linux.insmod(p"/virtio_mmio.ko")
    let deadline = time.monotonic()? + 10000000000
    while !p"/dev/vda1".exists() {
      guard time.monotonic()? < deadline else { fail "no terminal partition" }
      time.sleep(100ms)
    }
    guard p"/sys/module/virtio_mmio/initstate".read_text()?.trim() == "live" and
        p"/sys/block/vda/ro".read_text()?.trim() == "1" and
        p"/sys/block/vda/vda1/start".read_text()?.trim() == "2048" and
        p"/sys/block/vda/vda1/size".read_text()?.trim() == "968704" else { fail "wrong terminal disk" }
    linux.mount(b"/dev/vda1", p"/root", fstype: "ext4", options: ["ro", "noload"])
  } else {
    linux.insmod(p"/loop.ko")
    guard p"/sys/module/loop/initstate".read_text()?.trim() == "live" else { fail "loop not live" }
    let device = linux.loop_attach(p"/root.ext4")?
    linux.mount(device.bytes(), p"/root", fstype: "ext4", options: ["ro", "noload"])
  }
}

proc start() {
  linux.mount(b"proc", p"/proc", fstype: "proc")
  linux.mount(b"sysfs", p"/sys", fstype: "sysfs")
  linux.mount(b"devtmpfs", p"/dev", fstype: "devtmpfs")
  guard page_size()? == 16384 else { fail "expected 16 KiB pages" }
  let enforce = p"/sys/module/module/parameters/sig_enforce"
  enforce.write("1\n")
  guard enforce.read_text()?.trim() == "Y" else { fail "module signatures optional" }
  mount_generation()
  let receipt = hash.digest_file(p"/root/var/lib/laputa/generation.json", "sha256")?.hex()
  guard receipt == p"/receipt.sha256".read_text()?.trim() else { fail "generation receipt mismatch" }
  guard p"/root/init".readlink()? == p"usr/bin/xinit" and p"/root/usr/bin/xinit".executable() and
      interpreter.executable() else { fail "missing generation xinit or interpreter" }
  linux.mount(b"devtmpfs", p"/root/dev", fstype: "devtmpfs")
  linux.mount(b"tmpfs", p"/root/var/log", fstype: "tmpfs", options: ["nosuid", "nodev", "noexec"])
  let _ = process.spawn(process.command_argv("/xsh", ["/xsh", "/init", "--", "observe", receipt], stderr: console))?
  linux.chroot(p"/root")
  unix.exec(process.command_argv("/init", ["/init"], cwd: p"/"))
}

proc wait_for_status() {
  let fd = unix.open_fd(console)?
  defer unix.close_fd(fd)
  console.write("XINIT READY\n")
  let deadline = time.monotonic()? + 8000000000
  let expected = b"status\n"
  var line = b""
  while line != expected {
    let remaining = (deadline - time.monotonic()?) / 1000000
    guard remaining > 0 and "readable" in unix.poll_fd(fd, ["readable"], timeout_ms: remaining)? else {
      fail "serial status timeout"
    }
    let part = unix.read_fd(fd, expected.len() - line.len())?
    guard !part.is_empty() else { fail "serial console closed" }
    line = bytes.concat([line, part])
    guard expected.starts_with(line) else { fail "unexpected serial request" }
  }
}

proc login() {
  linux.mount(b"/root/usr", p"/session/usr", options: ["bind"])
  linux.mount(b"devtmpfs", p"/session/dev", fstype: "devtmpfs")
  linux.mount(b"proc", p"/session/proc", fstype: "proc")
  linux.chroot(p"/session")
  p"/home/serial".mkdir()
  fs.chown(p"/home/serial", user.lookup("serial")?, false)
  getty(1)
  console.write("SERIAL REJECTED\n")
  getty(0)
  console.write("SERIAL LOGOUT\n")
}

proc getty(expected: Int) {
  # This generation prints the password prompt before disabling terminal echo.
  let fd = unix.open_fd(p"/dev/ttySAC0", true)?
  defer unix.close_fd(fd)
  let attrs = unix.tty_attrs(fd)?
  let echo = unix.tty_table().flags |> where .name == "echo"
  guard echo.len() == 1 else { fail "missing echo setting" }
  unix.set_tty_attrs({...attrs, lflag: attrs.lflag.clear_bits(echo[0].mask)}, fd)
  # Linux hangs up pre-login UART descriptors when the session leader exits.
  defer {
    let restored = unix.open_fd(p"/dev/ttySAC0", true)?
    defer unix.close_fd(restored)
    unix.set_tty_attrs(attrs, restored)
  }
  guard !unix.tty_attrs(fd)?.echo else { fail "serial echo still enabled" }
  let argv = ["getty", "-i", "-L", "-l", "/usr/lib/xsh/core/login", "115200", "ttySAC0", "xterm"]
  let child = unix.spawn_with_tty(process.command_argv(p"/usr/bin/getty", argv, cwd: p"/"), tty: "/dev/ttySAC0")?
  loop {
    for event in unix.reap_child_events()? {
      continue unless event.pid == child.pid
      guard event.status.exited_with(expected) else { fail "unexpected login result" }
      return
    }
    time.sleep(50ms)
  }
}

proc observe(receipt: Str) {
  let deadline = time.monotonic()? + 60000000000
  let marker = p"/root/run/xinit/scanner.json"
  while time.monotonic()? < deadline {
    time.sleep(100ms)
    continue unless marker.exists()
    let scanner = json.decode(marker.read_text()?)?.require_exact(Scanner)?
    let pid = scanner.pid
    guard p"/proc/1/exe".readlink()? == interpreter else { fail "wrong PID 1 interpreter" }
    guard p"/proc/1/root".readlink()? == p"/root" else { fail "wrong PID 1 root" }
    let init = p"/proc/1/cmdline".read_text()?.split("\x00")
    guard init == ["/bin/xsh", "--", "/init", ""] else { fail f"wrong PID 1 argv {json.encode(init)?}" }
    let argv = fp"/proc/{pid}/cmdline".read_text()?.split("\x00")
    guard argv == ["/bin/xsh", "--", "/usr/bin/xinit", "scan", "boot", ""] else { fail f"wrong scanner argv {json.encode(argv)?}" }
    guard fp"/proc/{pid}/exe".readlink()? == interpreter and
      fp"/proc/{pid}/root".readlink()? == p"/root" else { fail "wrong scanner interpreter or root" }
    let status = fp"/proc/{pid}/status".read_lines()?
    guard ["PPid:", "1"] in [line.fields() for line in status] else { fail "wrong scanner parent" }
    let roots = [line.fields() for line in p"/proc/self/mounts".read_lines()? if line.fields()[1] == "/root"]
    guard roots.len() == 1 and roots[0][2] == "ext4" and "ro" in roots[0][3].split(",") else { fail "expected read-only ext4" }
    wait_for_status()
    let interrupts = p"/proc/interrupts".read_lines()?
    let rows = [line.fields() for line in interrupts if line.trim().ends_with("235200000.serial")]
    guard rows.len() == 1 and rows[0][2..] == ["AIC", "66141", "Level", "235200000.serial"] else {
      fail "missing T8103 UART0 interrupt"
    }
    let uart_irqs = rows[0][1] as Int
    let loop_live = p"/sys/module/loop".exists()?
    var disk_irqs = 0
    if p"/virtio_mmio.ko".exists() {
      let block = [line.fields() for line in interrupts if line.fields().len() >= 6 and line.fields()[2..5] == ["AIC", "66142", "Level"]]
      guard roots[0][0] == "/dev/vda1" and block.len() == 1 and !loop_live else { fail "missing VirtIO disk or interrupt" }
      disk_irqs = block[0][1] as Int
    }
    let report = json.encode({at_pagesz: page_size()?, uart_irqs, receipt_sha256: receipt, pid1_exe: interpreter.display(),
      pid1_argv: init[..3], scanner_pid: pid, scanner_argv: argv[..5], sig_enforce: "Y", loop_live, disk_irqs, root_readonly: true})?
    if p"/session".exists() { login() }
    console.write(f"XSH {report} END\n")
    return
  }
  fail "xinit scanner timeout"
}

if process.current_pid()? == 1 {
  if let Err(err) = start() {
    console.write(f"ROOT_INIT_FAILED {err.message}\n")
    linux.poweroff()
  }
} else {
  guard args.len() == 2 and args[0] == "observe" and process.parent_pid()? == 1 and
      p"/proc/self/exe".readlink()? == p"/xsh" else { exit 1 }
  if let Err(err) = observe(args[1]) { console.write(f"ROOT_OBSERVE_FAILED {err.message}\n") }
  linux.poweroff()
}
