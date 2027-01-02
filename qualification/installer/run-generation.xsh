##! Rehearse activation of two trusted ARM64 profile bundles in private host files.
use pm.digest as pm_digest
use pm.generation as pm_generation
use pm.plan_json
use pm.types
use system.activation
use system.image
use system.installed_activation as installed

const terminal_pin = "4dd5efb23ee9b69699a29beabc3c1ffbbd532d2a4342e7e0a9698779e4799632"
const kiosk_pin = "07c6a9726e823dba5af00072db6f2331160062a91afcfd1da0f36aa9ca40deea"
const maintained_pin = "59eccaceaa8bee8e4b9f80ac1caef3e65736193c00f4d64f5fa01dc9fb1ba320"
const previous_pin = "86bf54323676933f7c7b3c5053eb6446a0545486415b940cdac697cf73b7bfee"
enum FixtureProfile { Terminal, Kiosk, Maintained, Previous }
type Generation = {profile: FixtureProfile, generation_sha256: Str, build_plan_sha256: Str}
error FixtureError = DamagedBsp | ExistingOutput | WrongManifest | DamagedFile | WrongReceipt | WrongFormat | WrongTarget | WrongProfile | WrongPlan

pure label(role: FixtureProfile) -> Str {
  match role {
    Terminal => "terminal"
    Kiosk => "kiosk"
    Maintained => "maintained"
    Previous => "previous"
  }
}

proc decode_generation(receipt: Record, plan: Record) -> Result[Generation] {
  guard receipt.get("format")?.require(Str)? == "laputa-generation-1" and
      plan.get("format")?.require(Str)? == "laputa-build-plan-4" else {
    return Err(FixtureError.WrongFormat("unsupported generation or build plan format"))
  }
  for document in [receipt, plan] {
    guard document.get("target")?.require(Str)? == "aarch64-linux-musl" else {
      return Err(FixtureError.WrongTarget("expected an ARM64 Linux musl generation and plan"))
    }
  }
  let profile = match receipt.get("profile")?.require(Str)? {
    "qemu-tinyland-terminal" => Terminal
    "qemu-tinyland-ghostty" => Kiosk
    "qemu-maintained-xtty" => Maintained
    "qemu-xtty" => Previous
    else => { return Err(FixtureError.WrongProfile("unsupported fixture profile")) }
  }
  let generation_sha256 = receipt.get("generation_sha256")?.require(Str)?
  let build_plan_sha256 = receipt.get("build_plan_sha256")?.require(Str)?
  guard pm_digest.digest_is_sha256(generation_sha256) and pm_digest.digest_is_sha256(build_plan_sha256) and
      build_plan_sha256 == plan.get("plan_sha256")?.require(Str)? else {
    return Err(FixtureError.WrongPlan("invalid generation digest or mismatched build plan"))
  }
  Generation(profile:, generation_sha256:, build_plan_sha256:)
}

proc snapshot(bundle: Path, expected: Str, private_dir: Path) {
  let sums = bundle / installed.bundle_sums_name
  guard sums.is_file() else { fail "expected a regular SHA256SUMS" }
  let manifest = sums.read_bytes()?
  guard manifest.sha256().hex() == expected else {
    return Err(FixtureError.WrongManifest("SHA256SUMS does not match its trusted digest"))
  }
  let lines = (manifest as Str).lines()
  let names = ["build-plan.json", @installed.bundle_file_names]
  guard lines.len() == names.len() else { return Err(FixtureError.WrongManifest("unexpected bundle inventory")) }
  private_dir.mkdir()
  for name in names {
    let source = bundle / name
    guard source.is_file() else { fail f"expected a regular {source}" }
    let copy = private_dir / name
    let _ = fs.copy_file(source, copy, sparse: "auto", reflink: "auto", overwrite: false)?
    let digest = hash.digest_file(copy, "sha256")?.hex()
    let matches = [line for line in lines if line.ends_with(f"  {name}")]
    guard matches == [f"{digest}  {name}"] else {
      return Err(FixtureError.DamagedFile(f"missing, duplicate or damaged {name}"))
    }
  }
}

proc verify_receipt(root_image: Path, digest: Str) {
  let query = f"cat /{installed.installed_receipt_path}"
  let embedded = run.capture --bytes debugfs -R $query $root_image
  guard embedded.status.ok and embedded.stdout.sha256().hex() == digest else {
    return Err(FixtureError.WrongReceipt("root filesystem receipt differs from generation.json"))
  }
}

proc publish(state: Path, bundle: Path, expected: Str, role: FixtureProfile, apple: Path? = null) -> Result[activation.ImageAdmission] {
  let scratch = fs.tempdir_in(state)?
  let incoming = scratch.host_path()?
  let files = incoming / "bundle"
  snapshot(bundle, expected, files)
  let validated = pm_generation.read_generation_receipt_file(files / "generation.json")?
  let verified_plan = plan_json.read(files / "build-plan.json")?
  let generation = decode_generation(
    {format: validated.format, target: types.target_text(validated.target), profile: validated.profile.name,
      generation_sha256: validated.generation_sha256, build_plan_sha256: validated.build_plan_sha256},
    {format: verified_plan.format, target: types.target_text(verified_plan.target), plan_sha256: verified_plan.plan_sha256})?
  let receipt = (files / "generation.json").read_bytes()?
  guard generation.profile == role else {
    return Err(FixtureError.WrongProfile(f"expected {label(role)}, found {label(generation.profile)}"))
  }
  let state_format = installed.receipt_state_format(receipt, generation.generation_sha256)?
  let kernel = if apple != null { apple / "Image" } else { files / "vmlinuz" }
  if apple != null {
    let proof = apple / label(role)
    proof.mkdir()
    for name in ["generation.json", "build-plan.json"] {
      (files / name).copy(to: proof / name)
    }
  }
  guard bytes.read_at(kernel, 56, 4)? == b"ARMd" else { fail "expected an ARM64 Linux Image" }
  let kernel_sha256 = hash.digest_file(kernel, "sha256")?.hex()
  let identity: activation.GenerationReceipt = {
    id: installed.installed_generation(receipt.sha256().hex(), kernel_sha256).id,
    kernel: kernel_sha256,
    root_digest: generation.generation_sha256,
  }
  let root_image = incoming / "root.ext4"
  image.extract_root_partition(files / "disk.img", root_image)
  verify_receipt(root_image, receipt.sha256().hex())
  let admission = activation.activation_publish_image(state, identity, kernel, root_image, state_format, take_disk: true)?
  guard admission.kernel_sha256 == identity.kernel else { fail "published kernel changed" }
  print f"{label(role)} generation={generation.generation_sha256} plan={generation.build_plan_sha256} installed={identity.id} root={admission.disk_sha256}"
  admission
}

proc stage_j313(inputs: Path, output: Path, maintained: Path, previous: Path) {
  guard !output.exists() else { return Err(FixtureError.ExistingOutput("require fresh experimental output")) }
  let scratch = fs.tempdir_in(output.parent())?
  let bundle = scratch.host_path()? / "j313"
  bundle.mkdir()
  bundle.chmod(0o700)
  let pins = p"devices/j313/experimental.sha256"
  for line in pins.read_lines()? {
    let fields = line.split("  ")
    guard fields.len() == 2 and rx"^[A-Za-z0-9][A-Za-z0-9._-]*$".matches(fields[1]) else { fail "invalid BSP pin" }
    let copy = bundle / fields[1]
    let _ = fs.copy_file(inputs / fields[1], copy, overwrite: false)?
    guard hash.digest_file(copy, "sha256")?.hex() == fields[0] else {
      return Err(FixtureError.DamagedBsp(f"wrong {fields[1]} digest"))
    }
  }
  pins.copy(to: bundle / "experimental.sha256")
  let state = scratch.host_path()? / "trial"
  state.mkdir()
  let candidate = publish(state, maintained, maintained_pin, Maintained, apple: bundle)?
  let fallback = publish(state, previous, previous_pin, Previous, apple: bundle)?
  activation.activation_install(state, fallback.generation, {revision: 1, images: [candidate, fallback]})
  activation.activation_stage(state, candidate.generation)
  for attempt in range(1, activation.ACTIVATION_MAX_BOOT_ATTEMPTS + 1) {
    let launch = activation.activation_select_image(state)?
    guard launch.image.id == candidate.generation.id and launch.boot_serial == attempt else { fail "wrong trial selection" }
  }
  let restored = activation.activation_select_image(state)?
  guard restored.image.id == fallback.generation.id and restored.failed == candidate.generation else { fail "rollback failed" }
  let fresh = bundle / "generations"
  fresh.mkdir()
  (state / "images").rename(to: fresh / "images", overwrite: false)
  activation.activation_install(fresh, fallback.generation, {revision: 1, images: [candidate, fallback]})
  activation.activation_stage(fresh, candidate.generation)
  let upgrade = activation.activation_select_image(fresh)?
  guard upgrade.image.id == candidate.generation.id and upgrade.boot_serial == 1 else { fail "wrong upgrade selection" }
  activation.activation_confirm_health(fresh, candidate.generation.id)?
  let initial = activation.activation_status(fresh)?
  guard initial.current == candidate.generation and initial.fallback == fallback.generation and
    initial.pending == null and initial.failure == null and initial.boot_serial == 1 and
    initial.last_operation == "confirmed" else { fail "unexpected upgraded activation" }
  bundle.rename(to: output, overwrite: false)
  print f"experimental j313 installed={candidate.generation.id} fallback={fallback.generation.id} rollback={restored.image.id} upgrade-serial={upgrade.boot_serial}"
}

cli main(terminal: Path, terminal_sums: Str, kiosk: Path, kiosk_sums: Str, j313_inputs = "", j313_output = "") {
  if j313_inputs != "" or j313_output != "" {
    guard j313_inputs != "" and j313_output != "" else { fail "require both J313 paths" }
    guard terminal_sums == maintained_pin and
      kiosk_sums == previous_pin else { fail "wrong J313 generation pins" }
    stage_j313(fp"{j313_inputs}", fp"{j313_output}", terminal, kiosk)
    return
  }
  let plan = {format: "laputa-build-plan-4", target: "aarch64-linux-musl", plan_sha256: b"plan".sha256().hex()}
  let receipt = {format: "laputa-generation-1", target: plan.target, profile: "qemu-tinyland-terminal",
    generation_sha256: b"generation".sha256().hex(), build_plan_sha256: plan.plan_sha256}
  assert decode_generation(receipt, plan)?.profile == Terminal
  assert decode_generation({...receipt, profile: "qemu-maintained-xtty"}, plan)?.profile == Maintained
  assert decode_generation({...receipt, profile: "qemu-xtty"}, plan)?.profile == Previous
  assert decode_generation({...receipt, format: "other"}, plan) is Err(FixtureError.WrongFormat {..})
  assert decode_generation(receipt, {...plan, format: "other"}) is Err(FixtureError.WrongFormat {..})
  assert decode_generation({...receipt, target: "x86_64-linux-musl"}, plan) is Err(FixtureError.WrongTarget {..})
  assert decode_generation(receipt, {...plan, target: "x86_64-linux-musl"}) is Err(FixtureError.WrongTarget {..})
  assert decode_generation({...receipt, profile: "unknown"}, plan) is Err(FixtureError.WrongProfile {..})
  assert decode_generation({...receipt, build_plan_sha256: receipt.generation_sha256}, plan) is Err(FixtureError.WrongPlan {..})
  assert decode_generation({...receipt, generation_sha256: "broken"}, plan) is Err(FixtureError.WrongPlan {..})
  tempdir fixture {
    let output = fixture / "experimental"
    (fixture / "aura-boot.macho").write("wrong board payload")
    assert stage_j313(fixture, output, terminal, kiosk) is Err(FixtureError.DamagedBsp {..})
    assert !output.exists()?
    output.mkdir()
    assert stage_j313(fixture, output, terminal, kiosk) is Err(FixtureError.ExistingOutput {..})
    let state = fixture / "generations"
    state.mkdir()
    let base = publish(state, terminal, terminal_sums, Terminal)?
    activation.activation_install(state, base.generation, {revision: 1, images: [base]})
    let initial = activation.activation_status(state)?
    assert snapshot(kiosk, terminal_sums, fixture / "wrong") is Err(FixtureError.WrongManifest {..})
    let damaged = fixture / "damaged"
    damaged.mkdir()
    (terminal / installed.bundle_sums_name).copy(to: damaged / installed.bundle_sums_name)
    (damaged / "build-plan.json").write("{}")
    assert snapshot(damaged, terminal_sums, fixture / "copy") is Err(FixtureError.DamagedFile {..})
    let sums = damaged / installed.bundle_sums_name
    sums.write(sums.read_text()? + b"extra".sha256().hex() + "  extra\n")
    assert snapshot(damaged, sums.read_bytes()?.sha256().hex(), fixture / "extra") is Err(FixtureError.WrongManifest {..})
    let plan_file = damaged / "build-plan.json"
    let original = json.read(terminal / "build-plan.json")?.require(plan_json.BuildPlanDto)?
    plan_file.write(json.encode({...original, build_epoch: original.build_epoch + 1})?)
    assert plan_json.read(plan_file) is Err(_)
    assert installed.receipt_state_format(b"{\"state_format\":\"incompatible\"}", "fixture") is Err(activation.ActivationError.Rejected {..})
    let next = publish(state, kiosk, kiosk_sums, Kiosk)?
    let candidate = activation.activation_verify_image(state, next.generation)?
    assert verify_receipt(candidate.disk_file, base.generation.root_digest) is Err(FixtureError.WrongReceipt {..})
    assert activation.activation_stage(state, next.generation) is Err(_)
    assert activation.activation_status(state)? == initial
    activation.activation_update_policy(state, {revision: 2, images: [base, next]})
    activation.activation_stage(state, next.generation)
    for attempt in range(1, activation.ACTIVATION_MAX_BOOT_ATTEMPTS + 1) {
      let launch = activation.activation_select_image(state)?
      assert launch.image == candidate and launch.boot_serial == attempt
    }
    let rollback = activation.activation_select_image(state)?
    assert rollback.image.id == base.generation.id and rollback.failed == next.generation
    let restored = activation.activation_status(state)?
    assert restored.current == base.generation and restored.fallback == base.generation and restored.pending == null
    assert restored.last_operation == activation.ACTIVATION_FELL_BACK
    assert restored.failure == {generation: next.generation, attempts: activation.ACTIVATION_MAX_BOOT_ATTEMPTS}
    candidate.kernel_file.truncate(0)
    assert activation.activation_stage(state, next.generation) is Err(_)
    assert activation.activation_status(state)? == restored
    assert activation.activation_select_image(state)?.image == rollback.image
    print f"PASS M2-INST-016 fixture-only rollback={restored.current.id} refused=manifest,plan,state-format,root-receipt,unadmitted,damaged-kernel"
  }
}
