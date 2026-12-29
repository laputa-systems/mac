##! Tether boot record shared by the diagnostic builder, supervisor and tests.

type Identity = {generation_sha256: Str, receipt_sha256: Str}

## Digest-bound boot inputs and generation identity for one RAM boot.
export type Boot = {image: Str, initrd: Str, uboot: Str, identity: Identity}

## Decode a tether boot record exactly as the hardware supervisor consumes it.
export pure decode_boot(raw: Str) -> Result[Boot, Error] {
  json.decode(raw)?.require_exact(Boot)?
}
