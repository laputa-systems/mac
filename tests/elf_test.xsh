test packaged_loads_require_both_page_sizes_and_the_right_bytes [fs, process, error] {
  tempdir root {
    let proof = root / "var/lib/laputa"
    proof.mkdir()
    let source = root / "start.S"
    source.write(".global _start\n_start: b _start\n.section .data.rel.ro,\"aw\"\n.quad _start\n")
    let program = root / "start"
    let receipt = json.encode({root_sha256: "fixture", replacements: []})?
    (proof / "generation.json").write(receipt)
    let digest = bytes.from_text(receipt).sha256().hex()
    for pages in ["65536", "4096"] {
      let flags = f"-Wl,-z,max-page-size={pages}"
      run clang -target aarch64-linux-musl -fuse-ld=lld -nostdlib -static -Wl,-z,relro $flags $source -o $program
      let file = {path: "start", kind: "file", sha256: program.read_bytes()?.sha256().hex()}
      let manifest = json.encode({root_sha256: "fixture", entries: [file]})?
      (proof / "root.json").write(manifest)
      let expected = bytes.from_text(manifest).sha256().hex()
      let check = run.capture --text xsh qualification/virtual/run-elf.xsh -- $root $expected $digest
      if pages == "65536" {
        assert check.status.ok and "objects=1" in check.stdout
      } else {
        assert !check.status.ok and "incompatible" in check.stderr
      }
      program.write("corrupt")
      let damaged = run.capture --text xsh qualification/virtual/run-elf.xsh -- $root $expected $digest
      assert !damaged.status.ok and "changed package file" in damaged.stderr
    }
  }
}
