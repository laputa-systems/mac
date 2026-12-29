use fidelity

type Apfs = {commit: Str, sha256: Str}

cli main(source: Path, payload: Path, stage: Path, release: Str, installed = false) {
  let config = (payload / "config").read_text()?
  fidelity.check_config((source / ".config").read_text()?, config)
  if !installed {
    let clang = run.text clang --version
    let rust = run.text rustc --version
    let generator = run.text bindgen --version
    let pahole = run.text pahole --version
    let toolchain = clang.split("\n")[0] + "\n" + rust + generator + pahole
    fail f"toolchain mismatch: {toolchain}" unless toolchain == (payload / "toolchain").read_text()?
    let header = source / "scripts/rust_is_available_bindgen_libclang.h"
    let probe = run.capture --text bindgen $header
    fail "libclang probe failed" unless probe.status.ok
    fidelity.check_libclang(probe.stderr, clang.split("\n")[0])
    (stage / "toolchain").write_atomic(toolchain + "lib" + clang.split("\n")[0] + "\n")
    let pin = json.decode((source / ".github/kernel-dist/apfs.json").read_text()?)?.require(Apfs)?
    fail "APFS commit mismatch" unless pin.commit == (payload / "apfs.commit").read_text()?.trim()
    print $pin.sha256
    return
  }
  let cert = (source / "certs/signing_key.x509").read_bytes()?
  fidelity.check_image((source / "arch/arm64/boot/Image").read_bytes()?, bytes.from_text(config), cert)
  let dir = fp"lib/modules/{release}"
  let modules = stage / dir
  let order = (payload / dir / "modules.order").read_text()?
  fail "module list differs from payload" unless (modules / "modules.order").read_text()? == order
  for row in order.trim().split("\n") {
    let file = modules / row
    let data = file.read_bytes()?
    fidelity.check_module(data, file, release)
    print f"{data.sha256().hex()}  {row}"
  }
}
