##! Verify the Linux module trailer with the public certificate embedded in the guest Image.

## Drivers checked for both the locked distribution and the source build.
export const drivers = [
  "kernel/drivers/gpu/drm/asahi/aurora.ko", "kernel/drivers/gpu/drm/aurora/drm_aurora.ko",
  "kernel/drivers/gpu/drm/apple/appledrm.ko", "kernel/drivers/nvme/host/nvme-apple.ko",
  "kernel/drivers/net/wireless/broadcom/brcm80211/brcmfmac/brcmfmac.ko",
  "kernel/drivers/hid/spi-hid/spi-hid-apple.ko", "kernel/sound/soc/apple/snd-soc-macaudio.ko", "extra/apfs.ko",
]

proc verify(data: Bytes, cert: Path, dir: Path) {
  let marker = b"~Module signature appended~\n"
  let end = data.len() - marker.len() - 12
  guard end > 0 and data.ends_with(marker) else { fail "missing module signature" }
  guard data[end..end + 8] == b"\x00\x00\x02\x00\x00\x00\x00\x00" else { fail "unsupported signature format" }
  let size = bytes.unpack_be(data, 4, offset: end + 8)?
  guard size > 0 and size < end else { fail "invalid module signature length" }
  let sig = dir / "signature.der"
  let body = dir / "module.elf"
  sig.write(data[end - size..end])
  body.write(data[..end - size])
  let check = run.capture --text openssl cms -verify -binary -inform DER -in $sig -content $body -nointern -certfile $cert -CAfile $cert -purpose any -out /dev/null
  guard check.status.ok else { fail check.stderr }
}

## Bind the certificate to the running image before accepting any driver.
export proc platform(image: Path, der: Path, modules: Path) -> Result[Unit, Error] {
  let key = der.read_bytes()?
  guard !key.is_empty() and image.read_bytes()?.find(key) != null else { fail "module certificate absent from Image" }
  tempdir dir {
    let cert = dir / "signer.pem"
    run openssl x509 -inform DER -in $der -out $cert
    for path in drivers {
      let data = (modules / path).read_bytes()?
      if let Err(err) = verify(data, cert, dir) { fail f"{path}: {err.message}" }
      if path.ends_with("/aurora.ko") {
        let wrong = bytes.concat([b"X", data[1..]])
        guard verify(wrong, cert, dir) is Err(_) else { fail "corrupt AGX module accepted" }
      }
      print f"signed {data.sha256().hex()}  {path}"
    }
  }
}
