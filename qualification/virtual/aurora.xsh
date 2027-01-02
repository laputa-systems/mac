##! Run a trusted Laputa seed as PID 1 on the locked ARM64 virtual board.
use signature
use vmlib.vm

type SeedFiles = {xsh: Str}
type Seed = {arch: Str, files: SeedFiles}

## Check the archive against the single locked Aurora payload and return its root.
export proc payload_root(payload: Path) -> Result[Str, Error] {
  signature.payload_root(payload)?
}

## The locked donor or a trusted build with the same configuration and inventory.
export type Bundle = {image: Path, modules: Path}

## Verify platform signatures against the Image that will boot.
export proc bundle(dir: Path, payload: Path, build: Str) -> Result[Bundle, Error] {
  let base = payload_root(payload)?
  let kernel = dir / "kernel"
  let version = "7.4.0-aurora26"
  let modules = kernel / f"lib/modules/{version}"
  if build == "" {
    archive.extract(payload, kernel, .Tar, strip_components: 1)
  } else {
    archive.extract(payload, dir / "reference", .Tar, members: [fp"{base}/config", fp"{base}/lib/modules/{version}/modules.order"], strip_components: 1)
    signature.stage_source(fp"{build}", kernel, dir / "reference")
  }
  let image = kernel / "Image"
  signature.platform(image, kernel / "module-signing-cert.der", modules)
  let digest = hash.digest_file(image, "sha256")?.hex()
  print f"Image={digest}"
  {image, modules}
}

## Stage the arm64 seed and executable init script.
export proc stage(seed: Path, root: Path, init: Path) -> Result[Unit, Error] {
  let manifest = json.read(seed / "manifest.json")?.require(Seed)?
  guard manifest.arch == "aarch64" else { fail "expected aarch64 seed" }
  (root / "proc").mkdir()
  (root / "sys").mkdir()
  (seed / "xsh").copy(to: root / "xsh")
  guard hash.digest_file(root / "xsh", "sha256")?.hex() == manifest.files.xsh else { fail "wrong seed XSH" }
  init.copy(to: root / "init")
  print f"xsh={manifest.files.xsh}"
}

## Require a single serial result and clean QEMU exit.
export proc boot(dir: Path, image: Path, initrd: Path, cmdline: Str, drives: List[Str] = [],
    network: List[Str] = ["-nic", "none"]) -> Result[Str, Error] {
  let guest = start_guest(dir, image, initrd, cmdline, drives, network)?
  defer { vm.stop(guest) }
  let exited = vm.wait_exit(guest, time.monotonic()? + 180000000000)
  if exited is Err(_) { eprint (vm.qemu_log_text(guest.console_log, guest.qemu_log)?) }
  let status = exited?
  guard status.ok else {
    eprint (vm.qemu_log_text(guest.console_log, guest.qemu_log)?)
    fail "expected clean guest exit"
  }
  let report = serial_report(guest.console_log)
  if report is Err(_) {
    if let Ok(log) = vm.qemu_log_text(guest.console_log, guest.qemu_log) { eprint $log }
  }
  report?
}

## Require a clean guest exit whose console carries EXPECTED and no success frame.
export proc boot_failure(dir: Path, image: Path, initrd: Path, cmdline: Str, expected: Str, drives: List[Str] = [],
    network: List[Str] = ["-nic", "none"]) -> Result[Str, Error] {
  let guest = start_guest(dir, image, initrd, cmdline, drives, network)?
  defer { vm.stop(guest) }
  let exited = vm.wait_exit(guest, time.monotonic()? + 180000000000)
  if exited is Err(_) { eprint (vm.qemu_log_text(guest.console_log, guest.qemu_log)?) }
  let status = exited?
  let console = guest.console_log.read_text()?
  guard status.ok else {
    eprint (vm.qemu_log_text(guest.console_log, guest.qemu_log)?)
    fail "expected clean guest exit"
  }
  guard console.find(expected) != null else {
    eprint (vm.qemu_log_text(guest.console_log, guest.qemu_log)?)
    fail f"missing expected guest failure: {expected}"
  }
  guard serial_report(guest.console_log) is Err(_) else { fail "guest reported success after failure" }
  console
}

## Start a supervised guest. The caller stops it.
export proc start_guest(dir: Path, image: Path, initrd: Path, cmdline: Str, drives: List[Str], network: List[Str]) -> Result[vm.Guest, Error] {
  let qemu = process.which("qemu-system-aarch64")?
  let argv = [qemu.display(), "-machine", "virt", "-cpu", "max", "-accel", "tcg", "-m", "1024",
    "-nographic", @network, "-no-reboot", @drives, "-kernel", image.display(),
    "-initrd", initrd.display(), "-append", f"console=ttyAMA0 quiet {cmdline}"]
  vm.start(qemu, argv, dir / "serial", dir / "stderr")
}

## Both machines frame the PID 1 result before requesting poweroff.
export proc serial_report(log: Path) -> Result[Str, Error] {
  let markers = log.read_lines()? |> where .starts_with("XSH ")
  guard markers.len() == 1 else { fail "expected one guest report" }
  let frame = markers[0][4..].split(" END")
  guard frame.len() == 2 else { fail "incomplete serial report" }
  frame[0]
}
