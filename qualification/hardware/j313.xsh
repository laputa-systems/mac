##! Read-only first-boot observations for the J313 MacBook Air.
enum Format: Str { GenerationV1 = "laputa-generation-1" }
enum Target: Str { Arm64Musl = "aarch64-linux-musl" }
type Receipt = {format: Format, target: Target, generation_sha256: Str}

## Canonical ARM64 generation identity inside the verified receipt.
export type Generation = {sha256: Str}

## Decode the generation digest carried inside an ARM64 receipt.
export proc decode_generation(receipt: Bytes) -> Result[Generation, Error] {
  let wire = json.decode(receipt as Str)?.require(Receipt)?
  guard rx"^[0-9a-f]{64}$".matches(wire.generation_sha256) else { fail "invalid generation digest" }
  {sha256: wire.generation_sha256}
}

## Read the Linux ARM64 auxiliary vector, including its terminating entry.
export proc page_size(auxv: Bytes) -> Result[Int, Error] {
  guard auxv.len() % 16 == 0 else { fail "truncated auxv" }
  var size = 0
  for index in range(auxv.len() / 16) {
    let offset = index * 16
    let tag = bytes.unpack_le(auxv, 8, offset:)?
    if tag == 0 {
      guard size > 0 else { fail "missing AT_PAGESZ" }
      return size
    }
    if tag == 6 {
      guard size == 0 else { fail "repeated AT_PAGESZ" }
      size = bytes.unpack_le(auxv, 8, offset: offset + 8)?
      guard size > 0 else { fail "bad AT_PAGESZ" }
    }
  }
  fail "unterminated auxv"
}

## Check a capture against the independently supplied SHA-256 of generation.json.
export proc check(compatible: Bytes, pages: Int, release: Str, mounts: List[Str], receipt: Bytes, expected: Str) -> Result[Generation, Error] {
  guard compatible == b"apple,j313\x00apple,t8103\x00apple,arm-platform\x00" else { fail "wrong J313 compatible list" }
  guard pages == 16384 and release == "7.4.0-aurora26" else { fail "unexpected Aurora kernel or page size" }
  let roots = [row.fields() for row in mounts if row.fields().len() == 6 and row.fields()[1] == "/"]
  guard roots.len() == 1 and roots[0][2] == "ext4" and "ro" in roots[0][3].split(",") else { fail "expected one read-only ext4 root" }
  guard receipt.sha256().hex() == expected else { fail "wrong generation receipt" }
  decode_generation(receipt)?
}
