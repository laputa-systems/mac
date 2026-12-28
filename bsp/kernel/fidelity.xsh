##! Verify the pinned Aurora cross-build before and after Kbuild.

## Bindgen reports the loaded library through the kernel's pragma probe.
export pure check_libclang(diag: Str, clang: Str) -> Result[Unit, Error] {
  fail f"bindgen must load libclang matching {clang}" unless f"warning: {clang} " in diag
  Ok(())
}

## Preserve the payload config and require the Apple platform drivers.
export pure check_config(actual: Str, expected: Str) -> Result[Unit, Error] {
  let lines = actual.split("\n")
  for option in [
    "ARM64_16K_PAGES=y", "RUST=y", "RUST_APPLE_RTKIT=y",
    "DRM_ASAHI=m", "DRM_AURORA=m", "DRM_APPLE=m", "NVME_APPLE=m",
    "BRCMFMAC=m", "SPI_HID_APPLE_OF=m", "SND_SOC_APPLE_MACAUDIO=m",
  ] {
    fail f"missing CONFIG_{option}" unless f"CONFIG_{option}" in lines
  }
  fail "olddefconfig changed the Aurora payload configuration" unless actual == expected
  Ok(())
}

## Check the arm64 Image magic, IKCONFIG and module signing certificate.
export pure check_image(image: Bytes, config: Bytes, cert: Bytes) -> Result[Unit, Error] {
  fail "not an arm64 Image" unless image[56..60] == b"ARM\x64"
  fail "module signing certificate missing from Image" unless cert.starts_with(b"\x30\x82") and image.find(cert) != null
  let marker = image.find(b"IKCFG_ST\x1f\x8b") ?? -1
  let end = image.find(b"IKCFG_ED", start: marker + 8) ?? -1
  fail "no embedded config" unless marker >= 0 and end > marker + 8
  let embedded = compression.decompress(image[marker + 8..end], .Gzip, max_bytes: 1048576)?
  fail "Image config mismatch" unless embedded == config
  Ok(())
}

## Require a matching AArch64 object, vermagic, name and signature marker.
export pure check_module(data: Bytes, file: Path, release: Str) -> Result[Unit, Error] {
  let name = file.name().replace(".ko", with: "").replace("-", with: "_")
  fail f"invalid AArch64 module: {file}" unless data.starts_with(b"\x7fELF\x02\x01") and data[16..20] == b"\x01\x00\xb7\x00"
  fail f"wrong module name: {file}" when data.find(bytes.from_text(f"name={name}\0")) == null
  fail f"wrong module release: {file}" when data.find(bytes.from_text(f"vermagic={release} ")) == null
  fail f"unsigned module: {file}" unless data.ends_with(b"~Module signature appended~\n")
  Ok(())
}
