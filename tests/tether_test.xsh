use qualification.hardware.tether

test verified_copy_rejects_corruption [fs, error] {
  tempdir dir {
    let image = dir / "Image"
    image.write("kernel")
    let digest = image.read_bytes()?.sha256().hex()
    tether.stage(image, dir / "verified", digest)
    image.write("changed")
    assert tether.stage(image, dir / "wrong", digest) is Err(_)
    assert (dir / "verified").read_text()? == "kernel"
  }
}

test simulated_tether_requires_boot_and_verified_observation [fs, process, error, time] {
  tempdir dir {
    let expected = {generation_sha256: b"generation".sha256().hex(), receipt_sha256: b"receipt".sha256().hex()}
    let valid = {...expected, board: "j313", release: "7.4.0-aurora26", at_pagesz: 16384, root_readonly: true, sig_enforce: true}
    let loader = dir / "serial.xsh"
    loader.write("fp\"{args[0]}\".write(args[1])\ntime.sleep(5s)\n")
    let started = "LAPUTA TETHER J313\nRun /init as init process"
    let ready = started + "\nLAPUTA_J313_INIT_VERIFIED"
    for sample in [
      {serial: ready, report: valid, ok: true},
      {serial: started, report: valid, ok: false},
      {serial: "LAPUTA_J313_INIT_VERIFIED\n" + started, report: valid, ok: false},
      {serial: ready, report: {...valid, board: "j274"}, ok: false},
      {serial: ready, report: {...valid, at_pagesz: 4096}, ok: false},
      {serial: ready, report: {...valid, root_readonly: false}, ok: false},
      {serial: ready, report: {...valid, sig_enforce: false}, ok: false},
      {serial: ready, report: {...valid, receipt_sha256: expected.generation_sha256}, ok: false},
      {serial: "Run /init as init process", report: valid, ok: false},
      {serial: "Run /init as init process\nLAPUTA TETHER J313", report: valid, ok: false},
      {serial: ready + "\nKernel panic", report: valid, ok: false},
    ] {
      tempdir capture {
        let log = capture / "uart"
        let boot = process.command_argv("xsh", ["xsh", loader, "--", log, sample.serial])
        let query = process.command_argv("printf", ["printf", "%s", json.encode(sample.report)?], timeout: 1s)
        let result = tether.observe(boot, query, log, expected, 1000)
        if sample.ok { result? } else { assert result is Err(_) }
        assert log.read_text()?.trim() == sample.serial
      }
    }
    let stopped = process.command_argv("false", ["false"])
    assert tether.observe(stopped, stopped, dir / "missing", expected, 1000) is Err(_)
    let log = dir / "ready"
    let boot = process.command_argv("xsh", ["xsh", loader, "--", log, ready])
    assert tether.observe(boot, stopped, log, expected, 1000) is Err(_)
    assert log.read_text()? == ready
  }
}
