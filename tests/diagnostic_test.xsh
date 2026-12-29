use qualification.hardware.boot_record as boot_record

test boot_record_requires_exact_tether_shape [error] {
  let raw = "{\"image\":\"a\",\"initrd\":\"b\",\"uboot\":\"c\",\"identity\":{\"generation_sha256\":\"d\",\"receipt_sha256\":\"e\"}}"
  assert boot_record.decode_boot(raw)?.identity.receipt_sha256 == "e"
  assert boot_record.decode_boot("{\"image\":\"a\"}") is Err(_)
  assert boot_record.decode_boot(raw + " ")?.identity.receipt_sha256 == "e"
  assert boot_record.decode_boot("{\"image\":\"a\",\"initrd\":\"b\",\"uboot\":\"c\",\"identity\":{\"generation_sha256\":\"d\",\"receipt_sha256\":\"e\"},\"extra\":1}") is Err(_)
  assert boot_record.decode_boot("{\"image\":\"a\",\"initrd\":\"b\",\"uboot\":\"c\",\"identity\":{\"generation_sha256\":\"d\"}}") is Err(_)
}
