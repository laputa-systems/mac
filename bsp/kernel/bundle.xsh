use fidelity
use packaging
use qualification.virtual.signature

cli main(payload: Path, build = "", output = "") {
  let base = signature.payload_root(payload)?
  let release = base.replace("kernel-dist-", with: "")
  let modules = fp"lib/modules/{release}"
  tempdir tmp {
    let reference = tmp / "reference"
    let inputs = if build == "" { [p"Image", p"module-signing-cert.der", modules] } else { [modules / "modules.order"] }
    let members = [fp"{base}/{name}" for name in [p"config", @inputs]]
    archive.extract(payload, reference, .Tar, members:, strip_components: 1, links: .Refuse)
    let files = if build == "" { reference } else { fp"{build}" }
    let stage = if build == "" { reference } else { tmp / "installed" }
    if build != "" {
      archive.extract(files / "modules.tar", stage, .Tar, links: .Refuse)
      for entry in fs.children(stage)? {
        guard entry.kind == "dir" and entry.name == "lib" else { fail f"unexpected archive member: {entry.name}" }
      }
    }
    let config = (reference / "config").read_text()?
    fidelity.check_config((files / "config").read_text()?, config)
    let order = (reference / modules / "modules.order").read_text()?
    let manifest = packaging.manifest(files / "Image", files / "module-signing-cert.der", config, order, stage, release)?
    if build != "" {
      guard (files / "modules.sha256").read_text()? == manifest else { fail "module digest mismatch" }
    }
    if output != "" {
      packaging.pack(stage, fp"{output}")
      print f"archive={hash.sha256(fp"{output}")?.hex()}"
    }
    print f"image={hash.sha256(files / "Image")?.hex()} config={bytes.from_text(config).sha256().hex()} cert={hash.sha256(files / "module-signing-cert.der")?.hex()}"
    print f"signed={order.lines().len()} manifest={bytes.from_text(manifest).sha256().hex()}"
  }
}
