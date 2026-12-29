##! Check and package a privately staged Aurora module tree.
use fidelity
use qualification.virtual.signature

const indexes = [
  "modules.alias", "modules.alias.bin", "modules.builtin", "modules.builtin.alias.bin",
  "modules.builtin.bin", "modules.builtin.modinfo", "modules.dep", "modules.dep.bin",
  "modules.devname", "modules.order", "modules.softdep", "modules.symbols",
  "modules.symbols.bin", "modules.weakdep",
]

## Reject hidden additions, links and files outside the release inventory.
export proc inventory(stage: Path, release: Str, order: List[Str]) -> Result[Unit, Error] {
  let paths = set.from(order)
  guard paths.len() == order.len() else { fail "duplicate module in inventory" }
  let root = stage.resolve()?
  let modules = root / f"lib/modules/{release}"
  for entry in fs.walk(root / "lib", gitignore: false, hidden: true)? {
    continue when entry.kind == "dir"
    let name = entry.path.strip_prefix(modules)?.display()
    guard entry.kind == "file" and (name in paths or name in indexes) else { fail f"unexpected module tree entry: {entry.path}" }
  }
}

## Verify every signed module and return its digest in the locked load order.
export proc manifest(image: Path, der: Path, config: Str, order: Str, stage: Path, release: Str) -> Result[Str, Error] {
  fidelity.check_image(image.read_bytes()?, bytes.from_text(config), der.read_bytes()?)
  let modules = stage / f"lib/modules/{release}"
  guard (modules / "modules.order").read_text()? == order else { fail "module list differs from payload" }
  let rows = order.lines()
  inventory(stage, release, rows)
  var records = []
  tempdir tmp {
    let cert = tmp / "signer.pem"
    run openssl x509 -inform DER -in $der -out $cert
    records = collect {
      for row in rows {
        let file = modules / row
        let data = file.read_bytes()?
        fidelity.check_module(data, file, release)
        if let Err(problem) = signature.verify(data, cert, tmp) { fail f"{row}: {problem.message}" }
        yield f"{data.sha256().hex()}  {row}\n"
      }
    }
  }
  Ok(records.join(""))
}

## Normalize the private stage's modes. XSH sorts paths and omits owners and timestamps.
export proc pack(stage: Path, dest: Path) -> Result[Unit, Error] {
  (stage / "lib").chmod(0o755, follow_symlinks: false)
  for entry in fs.walk(stage / "lib", gitignore: false, hidden: true)? {
    entry.path.chmod(if entry.kind == "dir" { 0o755 } else { 0o644 }, follow_symlinks: false)
  }
  archive.create(dest, stage, [p"lib"], .Tar)
}
