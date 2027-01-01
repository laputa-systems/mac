use qualification.hardware.collector
use qualification.hardware.boot_record
use system.first_boot

test reject_unpinned_archive_before_unpacking [fs, process, error] {
  tempdir work {
    let file = work / "untrusted"
    file.write("wrong archive")
    match collector.unpack(file, work / "release") {
      Err(problem) => { assert problem.message == "wrong OxiSH archive" }
      Ok(_) => fail "untrusted archive unpacked"
    }
  }
}

test dedicated_public_key_installs_only_the_tether_invocation [fs, error] {
  let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
  let receipt = b"candidate".sha256().hex()
  let input = collector.provision(f"{key} private-comment\n", receipt)?
  let command = boot_record.collector_command(receipt)?
  assert command == f"/usr/bin/xsh /usr/lib/laputa/qualification/run-j313.xsh -- {receipt} --observed"
  assert input.accounts == f"# account  key\nprobe force-exec=\"{command}\" {key}\n"
  tempdir state {
    first_boot.apply(state, input.document)
    assert (state / "etc/oxish/accounts").read_text()? == input.accounts
    assert (state / "etc/laputa/first-boot/network").read_text()? == "dhcp\n"
  }
  for bad in ["", "ssh-ed25519 bad", "-----BEGIN OPENSSH PRIVATE KEY-----", f"{key}\n{key}", f"{key}\noperator root"] {
    assert collector.provision(bad, receipt) is Err(_)
  }
  assert collector.provision(key, receipt + " extra") is Err(_)
}
