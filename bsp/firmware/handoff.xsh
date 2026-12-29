##! Stage an installer-provided vendor archive in a private runtime directory.

type VendorArchive = {sha256: Str}

## Decode the exact binding supplied by the trusted boot record.
export pure parse_binding(binding: Str) -> Result[VendorArchive, Error] {
  guard rx"^sha256:[0-9a-f]{64}$".matches(binding) else { fail "missing vendor firmware binding" }
  {sha256: binding[7..]}
}

## Require the exact binding supplied by the trusted boot record.
export proc stage(source: Path, binding: Str, runtime: Path) -> Result[Path, Error] {
  let expected = parse_binding(binding)?
  let private = fs.tempdir_in(runtime)?
  let dir = private.host_path()?
  let copy = dir / "firmware.cpio"
  source.copy(to: copy)
  guard hash.digest_file(copy, "sha256")?.hex() == expected.sha256 else { fail "wrong vendor firmware" }
  let extracted = dir / "extracted"
  archive.extract(copy, extracted, .Cpio, links: .Refuse)
  let vendor = extracted / "vendorfw"
  let manifest = vendor / ".vendorfw.manifest"
  guard manifest.is_file() and manifest.metadata()?.size > 0 else { fail "incomplete vendor firmware" }
  let active = runtime / "vendorfw"
  vendor.rename(to: active)
  active
}
