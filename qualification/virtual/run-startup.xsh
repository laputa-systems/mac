##! Exercise one pinned static executable on the generic and both Aurora kernels.
use aurora
use vmlib.vm

type ResultFrame = {pages: Int, success: Bool, exited_127: Bool, version: Str, diagnostics: Str}

proc probe(dir: Path, image: Path, initrd: Path) -> Result[ResultFrame, Error] {
  let frame = aurora.boot(dir, image, initrd, "")?
  json.decode(frame)?.require_exact(ResultFrame)?
}

cli main(seed: Path, program: Path, digest: Str, version: Str, generic: Path, distributed: Path, source: Path) {
  tempdir work {
    let root = work / "root"
    aurora.stage(seed, root, p"qualification/virtual/startup-init.xsh")
    let candidate = root / "candidate"
    program.copy(to: candidate)
    guard hash.digest_file(candidate, "sha256")?.hex() == digest else { fail "wrong ARM64 candidate" }
    candidate.chmod(0o755)
    let initrd = work / "initrd"
    archive.create(initrd, root, [p"."], .Cpio)
    var passed = 0
    for row in [
      {image: generic, pages: 4096, sha: "4768feaea294c7124ccb5dd97161991f49e24ad3a8088c185396353eb24c013e"},
      {image: distributed, pages: 16384, sha: "2c594f8178a1ad9ca4b30b94fe5ec306170229e24782dfbd9794bbc6d42f1551"},
      {image: source, pages: 16384, sha: "93d669c88e13511bb0efd6bd68c24a88507c59fc6cb0f0d4a0f6daa0d8845e54"},
    ] {
      let dir = work / row.sha
      dir.mkdir()
      let image = dir / "Image"
      row.image.copy(to: image)
      guard hash.digest_file(image, "sha256")?.hex() == row.sha else { fail "wrong kernel" }
      let result = probe(dir, image, initrd)
      if let Err(problem) = result {
        eprint f"candidate={digest} kernel={row.sha} failed: {problem.message}"
        if let Ok(log) = vm.qemu_log_text(dir / "serial", dir / "stderr") { eprint $log }
        continue
      }
      let report = result?
      print f"candidate={digest} kernel={row.sha} {json.encode(report)?}"
      if report.pages == row.pages and report.success and !report.exited_127 and report.version == version { passed += 1 }
    }
    guard passed == 3 else { fail f"ARM64 startup passed {passed}/3" }
  }
}
