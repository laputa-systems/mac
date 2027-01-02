##! One authorized RAM boot and a read-only observation over a dedicated link.
type Observation = {board: Str, release: Str, at_pagesz: Int, generation_sha256: Str, receipt_sha256: Str,
  root_readonly: Bool, sig_enforce: Bool}

## Bind the target report to the independently verified generation.
export type Identity = {generation_sha256: Str, receipt_sha256: Str}

## Client arguments that trust only one pinned host key and one identity file.
export pure probe_options(known_hosts: Path, identity_key: Path) -> List[Str] {
  ["-F", "/dev/null", "-T", "-n", "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=none",
    "-o", "StrictHostKeyChecking=yes", "-o", "GlobalKnownHostsFile=/dev/null", "-o", f"UserKnownHostsFile={known_hosts}",
    "-i", identity_key.display(), "-o", "ConnectTimeout=5", "-o", "ConnectionAttempts=30"]
}

## Keep the serial process alive through collection and reap it on every exit.
export proc observe(loader: Command, probe: Command, log: Path, expected: Identity, limit_ms: Int) -> Result[Unit, Error] {
  guard !log.exists() else { fail "serial capture already exists" }
  let child = spawn loader?
  defer child.cancel(signal: "TERM", kill_after: 2s)
  let deadline = time.monotonic()? + limit_ms * 1000000
  loop {
    guard process.wait_timeout([child], timeout: 100ms)? == null else { fail "tether closed before collection" }
    guard time.monotonic()? < deadline else { fail "tether deadline" }
    continue unless log.exists()
    guard log.metadata()?.size < 16777216 else { fail "serial capture limit" }
    let data = log.read_bytes()?
    guard data.find(b"Kernel panic") == null else { fail "guest panic" }
    guard let board = data.find(b"LAPUTA TETHER J313") else { continue }
    guard let init = data[board..].find(b"Run /init as init process") else { continue }
    break when data[board + init..].find(b"LAPUTA_J313_INIT_VERIFIED") != null
  }
  let result = process.capture(probe, max_output: 65536)?
  guard result.status.ok else { fail "collector failed" }
  let report = json.decode(result.stdout as Str)?.require_exact(Observation)?
  guard report.board == "j313" and report.release == "7.4.0-aurora26" and report.at_pagesz == 16384 and
      report.generation_sha256 == expected.generation_sha256 and report.receipt_sha256 == expected.receipt_sha256 and
      report.root_readonly and report.sig_enforce else { fail "unexpected target observation" }
  guard process.wait_timeout([child], timeout: 0ms)? == null and log.metadata()?.size < 16777216 and
      log.read_bytes()?.find(b"Kernel panic") == null else {
    fail "lost target during collection"
  }
}

## Verify a private boot input before using it.
export proc stage(source: Path, dest: Path, sha256: Str) {
  source.copy(to: dest)
  guard hash.digest_file(dest, "sha256")?.hex() == sha256 else { fail f"unexpected {source.name()} digest" }
}

## Export the pinned donor without local edits and check the board-gated loader.
export proc prepare(donor: Path, work: Path) -> Result[Path, Error] {
  let archive_file = work / "proxy.tar"
  run git --no-replace-objects -C $donor archive --format=tar 90426ccbd32c8b1b734a3f51fb1acb5187c971f1 proxyclient > $archive_file
  let tree = work / "donor"
  archive.extract(archive_file, tree, .Tar, links: .Refuse)
  run patch -d $tree -p1 < qualification/hardware/j313-loader.patch
  let script = tree / "proxyclient/tools/linux.py"
  guard hash.digest_file(script, "sha256")?.hex() == "2728aed99fc1284d8ce8bc78d7792cff6872ac60e606fc887d80f8378e20bb18" else {
    fail "unexpected J313 loader"
  }
  script
}
