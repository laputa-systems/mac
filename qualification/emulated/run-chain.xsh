use qualification.ci.hosted
use qualification.emulated.darwin
use qualification.virtual.admission
use qualification.virtual.signature

type Report = {at_pagesz: Int, expected: Int, accepted: Bool}
type RootReport = {
  at_pagesz: Int, uart_irqs: Int, loop_live: Bool, disk_irqs: Int, root_readonly: Bool, sig_enforce: Str, receipt_sha256: Str,
  pid1_argv: List[Str], pid1_exe: Str, scanner_pid: Int, scanner_argv: List[Str],
}
const terminal_receipt = "c7fff7385f23005e89da8174723d070fb3bb285edcc01f3ade76f90c920c559b"
const terminal_ext4 = "fd5d16ffb1a491b4c08fc4a5279a9260c164ce7744962e94368914a017dedbd1"
const terminal_image = "2eaed74a4075683d801b3e52affc262d0f3dccd4668aae813a3b1995126fa2f2"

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

proc verify_terminal(log: Path, uboot: Str, from_disk: Bool) {
  let frame = result_frame(log, uboot)?
  let report = json.decode(frame)?.require_exact(RootReport)?
  let storage_ok = if from_disk { !report.loop_live and report.disk_irqs > 0 } else { report.loop_live and report.disk_irqs == 0 }
  guard report.at_pagesz == 16384 and report.uart_irqs > 0 and report.sig_enforce == "Y" and storage_ok and report.root_readonly and
      report.receipt_sha256 == terminal_receipt and report.pid1_exe == "/root/usr/bin/xsh" and
      report.pid1_argv == ["/bin/xsh", "--", "/init"] and report.scanner_pid > 1 and
      report.scanner_argv == ["/bin/xsh", "--", "/usr/bin/xinit", "scan", "boot"] else {
    fail f"wrong generation or xinit handoff {frame}"
  }
  print f"pass_emulated read-only Laputa terminal {frame}"
}

proc login_fixture(root: Path) -> Result[Str] {
  let password = random.secure_bytes(12)?.hex()
  let hash = applet.hash_password(password, "sha512")?
  let session = root / "session"
  for dir in ["dev", "proc", "usr", "etc", "home", "tmp"] { (session / dir).mkdir() }
  (session / "bin").symlink(to: p"usr/bin")
  (session / "tmp").chmod(0o1777)
  (session / "etc/passwd").write("root:x:0:0:root:/:/bin/false\nserial:x:1000:1000:Serial test:/home/serial:/bin/xshi\n")
  (session / "etc/group").write("root:x:0:\nserial:x:1000:\n")
  (session / "etc/shadow").write(f"root:*:0:0:99999:7:::\nserial:{hash}:20000:0:99999:7:::\n", mode: 0o600)
  p"qualification/virtual/serial-check.xsh".copy(to: session / "check.xsh")
  password
}

cli main(work: Path, qemu: Path, aura: Path, uboot: Path, payload: Path, xsh: Path, terminal_root = "", terminal_disk = "", serial_login = false, build_dir = "", discover_disk = false, esp_laputa = "") {
  guard terminal_root == "" or terminal_disk == "" else { fail "select only one terminal root" }
  let disk = if terminal_disk == "" { null } else { fp"{terminal_disk}" }
  let esp = esp_laputa != ""
  guard !(esp or discover_disk) or disk != null else { fail "U-Boot discovery requires a terminal disk" }
  guard !serial_login or disk != null else { fail "serial login requires a terminal disk" }
  guard build_dir == "" or disk != null else { fail "source kernel requires a terminal disk" }
  if disk != null { hosted.verify(disk, terminal_image) }
  guard !work.exists() else { fail "expected a fresh chain directory" }
  let base = signature.payload_root(payload)?
  hosted.uboot_layout(uboot.read_bytes()?)
  let kernel = work / "kernel"
  let board = p"dtb/apple/t8103-j274.dtb"
  let modules = p"lib/modules/7.4.0-aurora26"
  let driver = modules / "kernel/drivers" / (if disk != null { "virtio/virtio_mmio.ko" } else { "block/loop.ko" })
  let terminal = terminal_root != "" or disk != null
  let lock = if terminal { admission.acquire()? } else { null }
  if build_dir == "" {
    let drivers = if terminal { [fp"{base}/{driver}"] } else { [] }
    archive.extract(payload, kernel, .Tar, members: [fp"{base}/Image", fp"{base}/{board}", @drivers], strip_components: 1)
  } else {
    let reference = work / "reference"
    archive.extract(payload, reference, .Tar, members: [fp"{base}/config", fp"{base}/{modules}/modules.order", fp"{base}/{board}"], strip_components: 1)
    signature.stage_source(fp"{build_dir}", kernel, reference, selected: [driver])
    signature.platform(kernel / "Image", kernel / "module-signing-cert.der", kernel / modules)
  }
  print f"Image={hosted.digest(kernel / "Image")?}"
  let root = work / "root"
  (root / "proc").mkdir()
  xsh.copy(to: root / "xsh")
  if !terminal {
    p"qualification/virtual/page-size-init.xsh".copy(to: root / "init")
  } else {
    (root / "sys").mkdir()
    (root / "root").mkdir()
    if disk == null {
      fp"{terminal_root}".copy(to: root / "root.ext4")
      hosted.verify(root / "root.ext4", terminal_ext4)
    }
    (root / "receipt.sha256").write(terminal_receipt)
    (kernel / driver).copy(to: root / driver.name())
    p"qualification/virtual/root-init.xsh".copy(to: root / "init")
  }
  let password = if serial_login {
    work.chmod(0o700)
    login_fixture(root)?
  } else { null }
  archive.create(work / "initrd", root, [p"."], .Cpio)
  let digest = hosted.digest(uboot)?
  let dtb = (if build_dir == "" { kernel } else { work / "reference" }) / board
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
  let mode = if disk != null { "--virtio-disk" } else { "--cpu-domain" }
  run python3 qualification/emulated/tools/fdt_edit.py $dtb $control "" 0x80ba08000 $size $mode
  let entry = work / "entry"
  let object = work / "entry.o"
  run clang -target aarch64-none-elf -c qualification/emulated/linux-trampoline/aura.S -o $object
  run llvm-objcopy -O binary $object $entry
  let blob = work / "payload"
  run cat $aura $control > $blob
  run gzip -nc $uboot >> $blob
  run python3 qualification/emulated/tools/make_macho_trampoline.py $entry 0 $blob $kc --aura
  run head -c 4096 /dev/zero > $tc
  if esp {
    ramdisk.write(b"")
    ramdisk.truncate(67108864 + size)
  } else {
    image.copy(to: ramdisk)
    ramdisk.truncate(67108864)
    run cat $initrd >> $ramdisk
  }
  let machine = darwin.Machine(qemu:, kc:, adt:, tc:, ramdisk:)
  if terminal {
    let log = work / "terminal.log"
    let args = "XSH_LINUX_REAL=1 XSH_UNIX_REAL=1 LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL=1"
    let staged = work / "terminal.img"
    var expected = terminal_image
    let session = if disk != null {
      disk.copy(to: staged)
      hosted.verify(staged, terminal_image)
      if esp {
        let source = work / "source.img"
        staged.rename(to: source, overwrite: false)
        let revision = "4b677fcc8f7b46bff1154c05e0dfeb554f1c2cdc"
        let laputa = fp"{esp_laputa}".resolve()?
        let tools = work / "image-tools"
        let tarball = work / "image-tools.tar"
        run git --no-replace-objects -C $laputa archive --format=tar $revision system/image.xsh installer/rootfs_size.xsh packages/laputa-fs/files/mkfs.vfat.xsh packages/laputa-fs/files/fat-put.xsh > $tarball
        archive.extract(tarball, tools, .Tar, links: .Refuse)
        env ({XSH_MODULE_PATH: tools.display()}) {
          run xsh qualification/emulated/write-esp.xsh -- $source $image $initrd $staged
        }
        expected = hosted.digest(staged)?
      }
      darwin.DiskRoot(staged, password)
    } else { darwin.LoopRoot }
    darwin.boot(machine, .Booti(args, size), log, terminal: session, discover_disk: esp or discover_disk,
      esp_kernel_size: if esp { image.metadata()?.size } else { 0 })
    if disk != null {
      hosted.verify(staged, expected)
      hosted.verify(disk, terminal_image)
    }
    verify_terminal(log, digest, disk != null)
    if serial_login { print "pass_emulated interactive serial login and logout" }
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
