##! Offline inputs for the dedicated J313 listener.
use qualification.hardware.boot_record
use system.first_boot
use packages.upstream_pins

## Unpack only Laputa's pinned ARM64 release for the guest and disk checks.
export proc unpack(archive_file: Path, release: Path) {
  let pins = [item.sha256 for item in upstream_pins.oxish_release_source.checksums if item.arch == "aarch64"]
  release.mkdir()
  let copy = release / "archive.tar.xz"
  archive_file.copy(to: copy)
  guard pins == [hash.digest_file(copy, "sha256")?.hex()] else { fail "wrong OxiSH archive" }
  run tar -xJf $copy -C $release
}

## First-boot document and the sole permitted login record.
export type Provision = {document: Str, accounts: Str}

## Bind one public key to this boot's trusted receipt. Private keys stay on the host.
export proc provision(public_key: Str, receipt: Str) [error] -> Result[Provision, Error] {
  let lines = public_key.lines()
  guard lines.len() == 1 else { fail "expected one collector public key" }
  let fields = lines[0].fields()
  guard fields.len() >= 2 and fields[0] == "ssh-ed25519" else { fail "expected an Ed25519 public key" }
  let user = boot_record.collector_user
  let command = boot_record.collector_command(receipt)?
  let document = ["hostname j313-candidate", f"operator {user}", f"authorized-key ssh-ed25519 {fields[1]}",
    f"force-exec {command}", "network dhcp",
    "tailscale no", "identity new", ""].join("\n")
  let parsed = first_boot.parse(document)?
  let accounts = first_boot.accounts_text(parsed)
  {document, accounts}
}
