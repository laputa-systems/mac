use qualification.hardware.j313

test init_observation_is_bound_to_this_boot_and_receipt [error] {
  let receipt = b"receipt".sha256().hex()
  let proof = {boot_id: "boot", receipt_sha256: receipt, pid1_exe: "/newroot/usr/bin/xsh"}
  j313.check_init(json.encode(proof)?, "boot", receipt)?
  for bad in [{...proof, boot_id: "old"}, {...proof, receipt_sha256: "changed"}, {...proof, pid1_exe: "/xsh"}] {
    assert j313.check_init(json.encode(bad)?, "boot", receipt) is Err(_)
  }
}

test j313_auxv_rejects_malformed_or_ambiguous_pages [error] {
  let pages = bytes.concat([bytes.pack_le(6, 8)?, bytes.pack_le(16384, 8)?])
  let end = bytes.concat([bytes.pack_le(0, 8)?, bytes.pack_le(0, 8)?])
  assert j313.page_size(bytes.concat([pages, end]))? == 16384
  for bad in [end, pages, bytes.concat([pages, pages, end]), bytes.concat([pages, end, b"x"])] {
    assert j313.page_size(bad) is Err(_)
  }
}

test j313_observation_requires_board_generation_and_immutable_root [error] {
  let board = b"apple,j313\x00apple,t8103\x00apple,arm-platform\x00"
  let kernel = "7.4.0-aurora26"
  let mounts = ["/dev/loop0 / ext4 ro,relatime 0 0", "proc /proc proc rw 0 0"]
  let id = b"candidate".sha256().hex()
  let receipt = bytes.from_text(json.encode({format: "laputa-generation-1", target: "aarch64-linux-musl", generation_sha256: id})?)
  let sha = receipt.sha256().hex()
  assert j313.check(board, 16384, kernel, mounts, receipt, sha)?.sha256 == id
  for invalid in [
    {format: "laputa-generation-2", target: "aarch64-linux-musl", generation_sha256: id},
    {format: "laputa-generation-1", target: "x86_64-linux-musl", generation_sha256: id},
    {format: "laputa-generation-1", target: "aarch64-linux-musl", generation_sha256: "bad"}
  ] {
    let bad = bytes.from_text(json.encode(invalid)?)
    assert j313.check(board, 16384, kernel, mounts, bad, bad.sha256().hex()) is Err(_)
  }
  assert j313.check(b"apple,j274\x00apple,t8103\x00apple,arm-platform\x00", 16384, kernel, mounts, receipt, sha) is Err(_)
  assert j313.check(board, 4096, kernel, mounts, receipt, sha) is Err(_)
  assert j313.check(board, 16384, "generic", mounts, receipt, sha) is Err(_)
  assert j313.check(board, 16384, kernel, mounts, receipt, id) is Err(_)
  assert j313.check(board, 16384, kernel, ["/dev/loop0 / ext4 rw,errors=remount-ro 0 0"], receipt, sha) is Err(_)
  assert j313.check(board, 16384, kernel, mounts + mounts, receipt, sha) is Err(_)
}
