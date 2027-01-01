##! Tether boot record shared by the diagnostic builder, supervisor and tests.

type Identity = {generation_sha256: Str, receipt_sha256: Str}

## Unprivileged account used only for the tether observation.
export const collector_user = "probe"

## The exact SSH exec request shared by the offline provisioner and host.
export pure collector_command(receipt: Str) -> Result[Str, Error] {
  guard rx"^[0-9a-f]{64}$".matches(receipt) else { fail "invalid collector receipt" }
  f"/usr/bin/xsh /usr/lib/laputa/qualification/run-j313.xsh -- {receipt} --observed"
}

## Digest-bound boot inputs and generation identity for one RAM boot.
export type Boot = {image: Str, initrd: Str, uboot: Str, firmware_binding: Str, identity: Identity}

## Decode a tether boot record exactly as the hardware supervisor consumes it.
export pure decode_boot(raw: Str) -> Result[Boot, Error] {
  let boot = json.decode(raw)?.require_exact(Boot)?
  guard boot.firmware_binding == "" or rx"^sha256:[0-9a-f]{64}$".matches(boot.firmware_binding) else {
    fail "invalid firmware binding"
  }
  boot
}
