use qualification.hardware.boot_record as boot_record
use qualification.hardware.diagnostic_failure

test boot_record_requires_exact_tether_shape [error] {
  let raw = "{\"image\":\"a\",\"initrd\":\"b\",\"uboot\":\"c\",\"firmware_binding\":\"\",\"identity\":{\"generation_sha256\":\"d\",\"receipt_sha256\":\"e\"}}"
  assert boot_record.decode_boot(raw)?.identity.receipt_sha256 == "e"
  assert boot_record.decode_boot("{\"image\":\"a\"}") is Err(_)
  assert boot_record.decode_boot(raw + " ")?.identity.receipt_sha256 == "e"
  assert boot_record.decode_boot("{\"image\":\"a\",\"initrd\":\"b\",\"uboot\":\"c\",\"firmware_binding\":\"\",\"identity\":{\"generation_sha256\":\"d\",\"receipt_sha256\":\"e\"},\"extra\":1}") is Err(_)
  assert boot_record.decode_boot("{\"image\":\"a\",\"initrd\":\"b\",\"uboot\":\"c\",\"firmware_binding\":\"\",\"identity\":{\"generation_sha256\":\"d\"}}") is Err(_)
  let bound = raw.replace("\"firmware_binding\":\"\"", with: "\"firmware_binding\":\"sha256:" + b"fw".sha256().hex() + "\"")
  assert boot_record.decode_boot(bound)?.firmware_binding.starts_with("sha256:")
  for bad in ["none", "sha256:", "sha256:" + b"fw".sha256().hex() + "x", "sha512:" + b"fw".sha256().hex()] {
    assert boot_record.decode_boot(raw.replace("\"firmware_binding\":\"\"", with: f"\"firmware_binding\":\"{bad}\"")) is Err(_)
  }
}

test diagnostic_failure_requires_known_classified_reasons [error] {
  let console = "boot\r\nLAPUTA_DIAGNOSTIC_FAILURE {\"reason\":\"firmware-archive-changed\"}\r\nDIAGNOSTIC_FAILED firmware archive changed\r\n"
  let changed: List[diagnostic_failure.DiagnosticFailure] = [.FirmwareArchiveChanged]
  let none: List[diagnostic_failure.DiagnosticFailure] = []
  assert diagnostic_failure.parse_failures(console)? == changed
  assert diagnostic_failure.parse_failures("LAPUTA_FIRMWARE_CATALOG_ONLY\r\n")? == none
  assert diagnostic_failure.parse_failures("LAPUTA_DIAGNOSTIC_FAILURE {\"reason\":\"unknown\"}\n") is Err(_)
  assert diagnostic_failure.parse_failures("LAPUTA_DIAGNOSTIC_FAILURE malformed\n") is Err(_)
}
