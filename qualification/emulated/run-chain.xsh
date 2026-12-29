use qualification.ci.hosted
use qualification.emulated.darwin
use qualification.virtual.signature

type Report = {at_pagesz: Int, expected: Int, accepted: Bool}
type RootReport = {
  at_pagesz: Int, uart_irqs: Int, loop_live: Bool, root_readonly: Bool, sig_enforce: Str, receipt_sha256: Str,
  pid1_argv: List[Str], pid1_exe: Str, scanner_pid: Int, scanner_argv: List[Str],
}
const terminal_receipt = "c76b1a10cacc34e1883aa4ccd34207da841ecadadfbc1b5c0e2cc402a33c215c"
const terminal_ext4 = "f852371022b450d8860e8124958eb17275bb32d34c973c941043463f33d97a73"

proc result_frame(log: Path, uboot: Str) -> Result[Str] {
  let transcript = log.read_text()?
  var pending = transcript
  for token in [
    "aura 1.0.0b23-gf9939cd4", "Initialization complete.", "Found a devicetree for apple,j274",
    "cpufreq: Initializing clusters", "secboot: kernel measured", f"sha256 {uboot[..16]}...",
    "FDT prepared at", "Valid payload found", "Preparing to run next stage", "U-Boot 2026.07",
    "=> setenv bootargs", "booti 807a08000 80ba08000:", "Starting kernel ...",
    "Linux version 7.4.0-aurora26", "Machine model: qemu-sptm synthetic T8103",
    "irq_apple_aic: Initialized", "Run /init as init process",
  ] {
    let parts = pending.split(token)
    guard parts.len() >= 2 else { fail f"{log}: missing or out of order {token}" }
    pending = parts[1..].join(token)
  }
  guard !("Kernel panic" in transcript) and !("Exception: SYNC" in transcript) else { fail f"fault in {log}" }
  let frames = pending.lines() |> where .starts_with("XSH ")
  guard frames.len() == 1 else { fail f"expected one XSH report in {log}" }
  let parts = frames[0][4..].split(" END")
  guard parts.len() == 2 else { fail f"truncated report in {log}" }
  parts[0]
}

proc verify_boot(log: Path, uboot: Str, expected: Int) {
  let frame = result_frame(log, uboot)?
  let report = json.decode(frame)?.require_exact(Report)?
  guard report.at_pagesz == 16384 and report.expected == expected and report.accepted == (expected == 16384) else {
    fail f"unexpected XSH page-size decision in {log}"
  }
  print f"pass_emulated Aura -> U-Boot -> Aurora -> XSH {frame}"
}

proc verify_terminal(log: Path, uboot: Str) {
  let frame = result_frame(log, uboot)?
  let report = json.decode(frame)?.require_exact(RootReport)?
  guard report.at_pagesz == 16384 and report.uart_irqs > 0 and report.sig_enforce == "Y" and report.loop_live and report.root_readonly and
      report.receipt_sha256 == terminal_receipt and report.pid1_exe == "/root/usr/bin/xsh" and
      report.pid1_argv == ["/bin/xsh", "--", "/init"] and report.scanner_pid > 1 and
      report.scanner_argv == ["/bin/xsh", "--", "/usr/bin/xinit", "scan", "boot"] else {
    fail f"wrong generation or xinit handoff {frame}"
  }
  print f"pass_emulated read-only Laputa terminal {frame}"
}

cli main(work: Path, qemu: Path, aura: Path, uboot: Path, payload: Path, xsh: Path, terminal_root = "") {
  guard !work.exists() else { fail "expected a fresh chain directory" }
  let base = signature.payload_root(payload)?
  hosted.uboot_layout(uboot.read_bytes()?)
  let kernel = work / "kernel"
  let board = p"dtb/apple/t8103-j274.dtb"
  archive.extract(payload, kernel, .Tar, members: [fp"{base}/Image", fp"{base}/{board}"], strip_components: 1)
  let root = work / "root"
  (root / "proc").mkdir()
  xsh.copy(to: root / "xsh")
  if terminal_root == "" {
    p"qualification/virtual/page-size-init.xsh".copy(to: root / "init")
  } else {
    (root / "sys").mkdir()
    (root / "root").mkdir()
    fp"{terminal_root}".copy(to: root / "root.ext4")
    hosted.verify(root / "root.ext4", terminal_ext4)
    (root / "receipt.sha256").write(terminal_receipt)
    let driver = p"lib/modules/7.4.0-aurora26/kernel/drivers/block/loop.ko"
    archive.extract(payload, work / "modules", .Tar, members: [fp"{base}/{driver}"], strip_components: 1)
    (work / "modules" / driver).copy(to: root / "loop.ko")
    p"qualification/virtual/root-init.xsh".copy(to: root / "init")
  }
  archive.create(work / "initrd", root, [p"."], .Cpio)
  let digest = hosted.digest(uboot)?
  let dtb = kernel / board
  let adt = work / "chain.adt"
  let kc = work / "chain.kc"
  let image = kernel / "Image"
  let ramdisk = work / "ramdisk"
  let tc = work / "tc"
  let initrd = work / "initrd"
  let size = initrd.metadata()?.size
  run python3 qualification/emulated/tools/make_adt.py $adt --profile chain
  # Darwin places boot_args at 0x807a00000, then the ADT and RAMDisk on
  # 16 KiB boundaries. booti rounds Image up to the next 2 MiB boundary.
  guard adt.metadata()?.size < 16384 and image.metadata()?.size <= 65011712 and size > 0 and size <= 1073741824 else {
    fail "chain payload exceeds its RAM slot"
  }
  let control = work / "control.dtb"
  run python3 qualification/emulated/tools/fdt_edit.py $dtb $control "" 0x80ba08000 $size --cpu-domain
  let entry = work / "entry"
  let object = work / "entry.o"
  run clang -target aarch64-none-elf -c qualification/emulated/linux-trampoline/aura.S -o $object
  run llvm-objcopy -O binary $object $entry
  let blob = work / "payload"
  run cat $aura $control > $blob
  run gzip -nc $uboot >> $blob
  run python3 qualification/emulated/tools/make_macho_trampoline.py $entry 0 $blob $kc --aura
  run head -c 4096 /dev/zero > $tc
  image.copy(to: ramdisk)
  ramdisk.truncate(67108864)
  run cat $initrd >> $ramdisk
  let machine = darwin.Machine(qemu:, kc:, adt:, tc:, ramdisk:)
  if terminal_root != "" {
    let log = work / "terminal.log"
    let args = "XSH_LINUX_REAL=1 XSH_UNIX_REAL=1 LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL=1"
    darwin.boot(machine, .Booti(args, size), log, serial_status: true)
    verify_terminal(log, digest)
    return
  }
  darwin.boot(machine, .MissingVector, work / "no-vector.log")
  darwin.boot(machine, .Booti("-- 16384", size), work / "accept.log")
  darwin.boot(machine, .Booti("-- 4096", size), work / "reject.log")
  for file in [qemu, aura, uboot, xsh, dtb, kernel / "Image", work / "chain.adt", work / "chain.kc", work / "initrd", work / "no-vector.log", work / "accept.log", work / "reject.log"] {
    print f"{hosted.digest(file)?}  {file}"
  }
  verify_boot(work / "accept.log", digest, 16384)
  verify_boot(work / "reject.log", digest, 4096)
}
