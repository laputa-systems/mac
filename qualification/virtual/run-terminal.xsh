use admission
use aurora
use profiles.qemu-tinyland-ghostty as ghostty
use profiles.qemu-tinyland-terminal as terminal
use profiles.qemu-workstation as workstation_profile
use system.build
use system.profile as system_profile
use system.qemu
use system.workstation_proof
use vmlib.vm

type Generation = {profile: Str, target: Str, generation_sha256: Str, artifacts: List[Package]}
type Package = {package_name: Str}

proc prepare(dir: Path, modules: Path, seed: Path) -> Result[Path] {
  let stage = dir / "stage"
  aurora.stage(seed, stage, p"qualification/virtual/terminal-init.xsh")
  (stage / "root").mkdir()
  let dest = stage / "modules"
  dest.mkdir()
  let drivers = [
    "virtio/virtio_pci_legacy_dev", "virtio/virtio_pci_modern_dev", "virtio/virtio_pci",
    "virtio/virtio_mmio", "virtio/virtio_input", "virtio/virtio_dma_buf", "gpu/drm/virtio/virtio-gpu",
  ]
  for name in drivers {
    let module = modules / f"kernel/drivers/{name}.ko"
    module.copy(to: dest / module.name())
  }
  (stage / "plan").write_lines([fp"{name}.ko".name() for name in drivers])
  let initrd = dir / "initrd"
  archive.create(initrd, stage, [p"."], .Cpio)
  initrd
}

cli main(root: Path, payload = "", seed = "", build_dir = "", kiosk = false, workstation = "", xtty = "", waive_xtty_glyphs = false) {
  let desktop = !workstation.is_empty()
  let candidate = !xtty.is_empty()
  guard !candidate or (!desktop and !kiosk) else { fail "select only one desktop profile" }
  guard !waive_xtty_glyphs or candidate else { fail "only the XTTY profile accepts the missing-glyph waiver" }
  guard !desktop or (!kiosk and payload.is_empty() and seed.is_empty() and build_dir.is_empty()) else {
    fail "Workstation requires its own Laputa kernel and profile"
  }
  guard payload.is_empty() == seed.is_empty() and (build_dir.is_empty() or !payload.is_empty()) else {
    fail "Aurora requires both the locked payload and the ARM64 seed"
  }
  let lock = admission.acquire()?
  let current = root / "current"
  let sums = (current / "SHA256SUMS").read_lines()?
  for file in ["build-plan.json", "generation.json", "disk.img", "vmlinuz"] {
    let digest = hash.digest_file(current / file, "sha256")?.hex()
    guard [line for line in sums if line.ends_with(f"  {file}")] == [f"{digest}  {file}"] else { fail f"wrong {file}" }
    print f"{digest}  {file}"
  }
  let generation = json.read(current / "generation.json")?.require(Generation)?
  let profile = if candidate {
    system_profile.load_system_profile("qemu-xtty", fp"{xtty}/profiles")?
  } else if desktop { workstation_profile.profile } else if kiosk { ghostty.profile } else { terminal.profile }
  guard generation.profile == profile.name and generation.target == "aarch64-linux-musl" else {
    fail f"expected ARM64 {profile.name}"
  }
  let packages = [pkg.package_name for pkg in generation.artifacts]
  if desktop or candidate {
    for app in system_profile.runtime_roots(profile, "aarch64") {
      guard app in packages else { fail f"missing {profile.name} root {app}" }
    }
  }
  if candidate {
    guard system_profile.forbidden_runtime_packages(profile, packages).is_empty() else { fail "forbidden candidate package" }
  } else {
    for app in ["tinyland", "ghostty-custom", "font-ttf-dejavu-sans"] {
      guard app in packages else { fail f"missing {app}" }
    }
    guard desktop or "chromium" not in packages else { fail "unexpected browser dependency" }
  }
  if kiosk or desktop {
    guard "play" in packages and "ffmpeg" in packages else { fail "missing kiosk media packages" }
  } else if !candidate {
    guard "play" not in packages else { fail "unexpected terminal dependency on Play" }
  }
  let arm = vm.qemu_target("Linux", "aarch64")?
  let target = {...arm, machine: "virt,accel=tcg,highmem=on", cpu: "max"}
  let sock = fp"{e"HOME"?}/.s/mac-terminal-{process.current_pid()?}.sock"
  sock.parent().mkdir()
  let outputs = {...build.outputs(root), qmp_socket: sock}
  if desktop {
    let proof = workstation_proof.proof_disk(profile, fp"{workstation}", outputs.root)?
    guard proof != null else { fail "missing Workstation proof disk" }
    qemu.run_test(vm.qemu_config(target)?, profile, outputs, proof)
    let windows = hash.digest_file(qemu.capture_path(outputs, "desktop-windows"), "sha256")?.hex()
    print f"{windows}  screenshot-desktop-windows.ppm"
  } else if payload == "" {
    qemu.run_test(vm.qemu_config(target)?, profile, outputs, allow_missing_glyphs: waive_xtty_glyphs)
  } else {
    tempdir dir {
      let {image, modules} = aurora.bundle(dir, fp"{payload}", build_dir)?
      let initrd = prepare(dir, modules, fp"{seed}")?
      let board = {...target, machine_args: ["-initrd", initrd.display()]}
      qemu.run_test(vm.qemu_config(board)?, profile, {...outputs, kernel: image}, allow_missing_glyphs: waive_xtty_glyphs)
      guard "AURORA_TERMINAL AT_PAGESZ=16384 sig_enforce=Y" in outputs.console_log.read_lines()? else {
        fail "missing 16 KiB initrd report"
      }
    }
  }
  if waive_xtty_glyphs {
    print "WAIVED LAP-230 XTTY missing-glyph rows"
  }
  if candidate {
    let expected = if payload == "" { 4096 } else { 16384 }
    let reports = outputs.console_log.read_lines()? |> where .starts_with("LAPUTA_XTTY ")
    guard reports == [f"LAPUTA_XTTY AT_PAGESZ={expected}"] else { fail "wrong candidate page size" }
  }
  if kiosk {
    let console = outputs.console_log.read_lines()?
    for marker in [
      "LAPUTA_TINYLAND_GHOSTTY_GL43", "LAPUTA_TINYLAND_UNPLUG", "LAPUTA_TINYLAND_REPLUG",
      "LAPUTA_TINYLAND_T broker-recovered", "LAPUTA_TINYLAND_APPLICATION_EXIT_RECOVERED",
      "LAPUTA_TINYLAND_SCANNER_SHUTDOWN_REAPED", "LAPUTA_TINYLAND_PLAY_GPU_NEXT_OK",
    ] {
      guard console |> any { . == marker or .starts_with(f"{marker} ") } else { fail f"missing {marker}" }
    }
    for name in ["ghostty-text", "play-text"] {
      let digest = hash.digest_file(qemu.capture_path(outputs, name), "sha256")?.hex()
      print f"{digest}  screenshot-{name}.ppm"
    }
  }
  let pixels = hash.digest_file(outputs.screenshot, "sha256")?.hex()
  print f"TCG {profile.name} passed generation={generation.generation_sha256} screenshot={pixels}"
}
