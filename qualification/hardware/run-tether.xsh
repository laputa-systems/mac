use qualification.hardware.boot_record
use tether

cli main(donor: Path, bundle: Path, manifest_sha256: Str, proxy: Path, uart: Path, identity_key: Path, known_hosts: Path,
    capture: Path, authorized_ram_boot = false) {
  guard authorized_ram_boot else { fail "requires an authorized tethered RAM boot" }
  guard !capture.exists() and proxy != uart else { fail "require fresh capture and separate proxy and UART" }
  guard (fs.children(p"/sys/class/net")? |> map .name |> sort) == ["j313", "lo"] else { fail "require an isolated j313 link" }
  capture.mkdir()
  capture.chmod(0o700)
  let log = capture / "serial.log"
  tempdir work {
    let record = work / "boot.json"
    tether.stage(bundle / "boot.json", record, manifest_sha256)
    let boot = boot_record.decode_boot(record.read_text()?)?
    let identity = tether.Identity(generation_sha256: boot.identity.generation_sha256, receipt_sha256: boot.identity.receipt_sha256)
    let receipt = boot.identity.receipt_sha256
    guard rx"^[0-9a-f]{64}$".matches(receipt) and rx"^[0-9a-f]{64}$".matches(boot.identity.generation_sha256) else {
      fail "invalid generation identity"
    }
    let image = work / "Image"
    let dtb = work / "t8103-j313.dtb"
    let initrd = work / "initrd"
    let uboot = work / "u-boot.bin"
    tether.stage(bundle / image.name(), image, boot.image)
    tether.stage(bundle / initrd.name(), initrd, boot.initrd)
    tether.stage(bundle / uboot.name(), uboot, boot.uboot)
    if boot.firmware_binding == "" {
      guard !(bundle / "firmware.cpio").exists()? else { fail "unbound firmware archive" }
    } else {
      tether.stage(bundle / "firmware.cpio", work / "firmware.cpio", boot.firmware_binding[7..])
    }
    tether.stage(bundle / dtb.name(), dtb, "687cf8c356dc2b801e7d8614c87d56c742e6464429b47178f89e828fe5025738")
    let script = tether.prepare(donor, work)?
    let python = process.which("python3")?.display()
    let loader = process.command_argv(python, [python, "-I", "-u", script, image, dtb,
      initrd, "--compression", "none", "--tty", uart, "--u-boot", uboot,
      "-b", "console=ttySAC0,1500000 loglevel=7 ro module.sig_enforce=1 laputa.tether=1"], env: {M1N1DEVICE: proxy},
      env_clear: true, stdin: p"/dev/null", stdout: log, stderr: capture / "proxy.log")
    let probe = process.command_argv("ssh", ["ssh", "-F", "/dev/null", "-T", "-n", "-B", "j313",
      "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=none", "-o", "StrictHostKeyChecking=yes",
      "-o", "GlobalKnownHostsFile=/dev/null", "-o", f"UserKnownHostsFile={known_hosts}", "-i", identity_key,
      "-o", "ConnectTimeout=5", "-o", "ConnectionAttempts=30", f"{boot_record.collector_user}@192.0.2.2",
      boot_record.collector_command(receipt)?], timeout: 45s)
    tether.observe(loader, probe, log, identity, 120000)
    print f"observed j313 receipt={receipt} serial={log}"
  }
}
