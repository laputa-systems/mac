##! Stage an installer-provided vendor archive in a private runtime directory.

type VendorArchive = {sha256: Str}

## Firmware inputs recorded by the diagnostic builder.
export type Binding = {catalog_sha256: Str, status: FirmwareStatus, vendorfw_sha256: Str, binding: Str}
## A catalog can be distributed without a per-machine archive.
export enum FirmwareStatus: Str { CatalogOnly = "catalog-only", Bound = "bound" }

## Require the staged firmware files to agree with both diagnostic records.
export proc verify_bundle(bundle: Path, expected: Binding) {
  let record = json.read(bundle / "firmware-binding.json")?.require_exact(Binding)?
  guard record == expected and hash.sha256(bundle / "firmware-manifest.json")?.hex() == expected.catalog_sha256 else {
    fail "diagnostic firmware metadata changed"
  }
  let vendor = bundle / "firmware.cpio"
  match expected.status {
    CatalogOnly => {
      guard expected.binding == "" and expected.vendorfw_sha256 == "" and !vendor.exists() else { fail "unbound firmware" }
    }
    Bound => {
      guard parse_binding(expected.binding)?.sha256 == expected.vendorfw_sha256 and
          hash.sha256(vendor)?.hex() == expected.vendorfw_sha256 else { fail "diagnostic firmware changed" }
    }
  }
}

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
