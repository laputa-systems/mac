test pinned_manifest_rejects_changed_bytes [fs, process, error] {
  tempdir dir {
    let manifest = dir / "sources.json"
    let output = dir / "output"
    manifest.write("{}")
    let result = run.capture --text python3 tools/gen_sources_lock.py --manifest $manifest --out $output
    assert !result.status.ok and !output.exists()?
  }
}

test release_archive_requires_one_matching_member [fs, process, error] {
  tempdir dir {
    let file = dir / "aura.bin"
    let archive_file = dir / "release.zip"
    let duplicate = dir / "duplicate.zip"
    file.write("stage1")
    run python3 -m zipfile -c $archive_file $file
    run python3 -m zipfile -c $duplicate $file $file
    let digest = archive_file.read_bytes()?.sha256().hex()
    let member = file.read_bytes()?.sha256().hex()
    let twice = duplicate.read_bytes()?.sha256().hex()
    run python3 tools/gen_sources_lock.py --check-archive $archive_file $digest aura.bin $member
    for args in [
      [archive_file.display(), member, "aura.bin", member],
      [archive_file.display(), digest, "aura.bin", digest],
      [archive_file.display(), digest, "aura.macho", member],
      [duplicate.display(), twice, "aura.bin", member],
    ] {
      let result = run.capture --text python3 tools/gen_sources_lock.py --check-archive @args
      assert !result.status.ok
    }
  }
}
