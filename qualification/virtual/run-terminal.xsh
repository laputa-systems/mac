use profiles.qemu-tinyland-terminal as terminal
use system.build
use system.qemu
use vmlib.vm

type Generation = {profile: Str, target: Str, generation_sha256: Str, artifacts: List[Package]}
type Package = {package_name: Str}

cli main(root: Path) {
  let current = root / "current"
  let sums = (current / "SHA256SUMS").read_lines()?
  for file in ["build-plan.json", "generation.json", "disk.img", "vmlinuz"] {
    let digest = hash.digest_file(current / file, "sha256")?.hex()
    guard f"{digest}  {file}" in sums else { fail f"wrong {file}" }
    print f"{digest}  {file}"
  }
  let generation = json.read(current / "generation.json")?.require(Generation)?
  guard generation.profile == terminal.profile.name and generation.target == "aarch64-linux-musl" else {
    fail "expected ARM64 qemu-tinyland-terminal"
  }
  let packages = [pkg.package_name for pkg in generation.artifacts]
  for app in ["tinyland", "ghostty-custom", "font-ttf-dejavu-sans"] {
    guard app in packages else { fail f"missing {app}" }
  }
  guard "play" not in packages and "chromium" not in packages else { fail "unexpected desktop dependency" }
  let arm = vm.qemu_target("Linux", "aarch64")?
  let target = {...arm, machine: "virt,accel=tcg,highmem=on", cpu: "max"}
  let sock = fp"{e"HOME"?}/.s/mac-terminal-{process.current_pid()?}.sock"
  sock.parent().mkdir()
  let outputs = {...build.outputs(root), qmp_socket: sock}
  qemu.run_test(vm.qemu_config(target)?, terminal.profile, outputs)
  let pixels = hash.digest_file(outputs.screenshot, "sha256")?.hex()
  print f"TCG terminal passed generation={generation.generation_sha256} screenshot={pixels}"
}
