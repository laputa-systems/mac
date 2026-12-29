use fidelity as verify
use packaging
use qualification.virtual.signature

test release_libclang_must_match {
  let clang = "clang version 22.1.6 (upstream)"
  assert verify.check_libclang("clang diag: probe.h:2:9: warning: clang version 22.1.6 (upstream) [-Wpragma]", clang) is Ok(_)
  assert verify.check_libclang("warning: clang version 22.1.8 (upstream) ", clang) is Err(_)
}

test platform_config_and_payload_agreement {
  let config = "CONFIG_ARM64_16K_PAGES=y\nCONFIG_RUST=y\nCONFIG_RUST_APPLE_RTKIT=y\nCONFIG_DRM_ASAHI=m\nCONFIG_DRM_AURORA=m\nCONFIG_DRM_APPLE=m\nCONFIG_NVME_APPLE=m\nCONFIG_BRCMFMAC=m\nCONFIG_SPI_HID_APPLE_OF=m\nCONFIG_SND_SOC_APPLE_MACAUDIO=m\n"
  assert verify.check_config(config, config) is Ok(_)
  for key in ["RUST=y", "DRM_ASAHI=m", "DRM_APPLE=m", "NVME_APPLE=m", "ARM64_16K_PAGES=y"] {
    let missing = config.replace(key, with: "")
    assert verify.check_config(missing, missing) is Err(_)
  }
  assert verify.check_config(config, config + "CONFIG_OTHER=y\n") is Err(_)
}

test embedded_config_is_checked {
  let config = b"CONFIG_RUST=y\n"
  let cert = b"\x30\x82fixture"
  let image = bytes.concat([b"\0".repeat(56)?, b"ARM\x64IKCFG_ST", compression.compress(config, .Gzip)?, b"IKCFG_ED", cert])
  assert verify.check_image(image, config, cert) is Ok(_)
  assert verify.check_image(image, b"CONFIG_RUST=n\n", cert) is Err(_)
  assert verify.check_image(image, config, b"\x30\x82other") is Err(_)
  assert verify.check_image(image, config, b"") is Err(_)
}

test wrong_module_or_release_is_rejected {
  let header = bytes.concat([b"\x7fELF\x02\x01", b"\0".repeat(10)?, b"\x01\x00\xb7\x00"])
  let unsigned = bytes.concat([header, b"name=aurora\0vermagic=7.4.0-aurora26 SMP"])
  let module = bytes.concat([unsigned, b"~Module signature appended~\n"])
  assert verify.check_module(module, p"aurora.ko", "7.4.0-aurora26") is Ok(_)
  assert verify.check_module(module, p"appledrm.ko", "7.4.0-aurora26") is Err(_)
  assert verify.check_module(module, p"aurora.ko", "7.4.0") is Err(_)
  assert verify.check_module(unsigned, p"aurora.ko", "7.4.0-aurora26") is Err(_)
}

test reject_unlisted_or_linked_modules [fs, error] { |ctx|
  let root = ctx.temp_root
  let modules = root / "lib/modules/test"
  modules.mkdir()
  let file = modules / "aurora.ko"
  file.write("fixture")
  packaging.inventory(root, "test", ["aurora.ko"])
  assert packaging.inventory(root, "test", []) is Err(_)
  assert packaging.inventory(root, "test", ["aurora.ko", "aurora.ko"]) is Err(_)
  (modules / ".unlisted.ko").write("fixture")
  assert packaging.inventory(root, "test", ["aurora.ko"]) is Err(_)
  (modules / ".unlisted.ko").remove()
  (modules / "alias.ko").symlink(to: p"aurora.ko")
  assert packaging.inventory(root, "test", ["aurora.ko", "alias.ko"]) is Err(_)
}

test canonical_module_tar [fs, error] { |ctx|
  let root = ctx.temp_root
  let modules = root / "lib/modules/test"
  modules.mkdir()
  let file = modules / "aurora.ko"
  file.write("fixture", mode: 0o700)
  packaging.pack(root, root / "a.tar")
  file.chmod(0o600)
  modules.chmod(0o700)
  packaging.pack(root, root / "b.tar")
  assert (root / "a.tar").read_bytes()? == (root / "b.tar").read_bytes()?
  file.write("changed")
  packaging.pack(root, root / "c.tar")
  assert (root / "a.tar").read_bytes()? != (root / "c.tar").read_bytes()?
}

test signature_marker_alone_is_insufficient [fs, process, env, error] { |ctx|
  let marker = b"~Module signature appended~\n"
  let fake = bytes.concat([b"fixture", b"\x00\x00\x02\x00\x00\x00\x00\x00\x00\x00\x00\x00", marker])
  assert signature.verify(fake, ctx.temp_root / "missing", ctx.temp_root) is Err(_)
  assert !(ctx.temp_root / "signature.der").exists()?
}

proc prepare_runner(root: Path) -> Result[Path, Error] {
  let runner = root / "qualification/bsp/run-m2-bsp.sh"
  runner.parent().mkdir()
  runner.write(p"../../qualification/bsp/run-m2-bsp.sh".read_text()?)
  let receipt = root / "qualification/emulated/tools/receipt.py"
  receipt.parent().mkdir()
  receipt.write(p"../../qualification/emulated/tools/receipt.py".read_text()?)
  for component in ["aura", "u-boot", "kernel"] {
    let script = root / "bsp" / component / "build.sh"
    script.parent().mkdir()
    script.write("printf '%s\\n' \"$OUT\"\n")
  }
  Ok(runner)
}

test failed_bootloaders_fail_the_run_after_recording_all_results [fs, process, env, error] { |ctx|
  for failed in ["aura", "u-boot"] {
    let root = ctx.temp_root / failed
    let runner = prepare_runner(root)?
    (root / "bsp" / failed / "build.sh").write("printf '%s\\n' \"$OUT\"\nexit 1\n")
    let result = run.capture --text env BSP_FULL_KERNEL=0 f"OUT_ROOT={root}" f"RECEIPTS={root}" sh $runner
    assert !result.status.ok
    assert (root / "aura.log").read_text()?.trim() == f"{root}/aura"
    assert (root / "uboot.log").read_text()?.trim() == f"{root}/u-boot"
    assert (root / "kernel.log").read_text()?.trim() == f"{root}/kernel"
    assert (root / "M2-BSP-003.json").exists()?
  }
}

test stale_image_cannot_mask_rust_disabled [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  let runner = prepare_runner(root)?
  (root / "bsp/kernel/build.sh").write(p"build.sh".read_text()?)
  (root / "kernel").mkdir()
  (root / "kernel/Image").write("stale")
  let result = run.capture --text env BSP_FULL_KERNEL=1 BSP_KERNEL_RUST=0 f"OUT_ROOT={root}" f"RECEIPTS={root}" sh $runner
  assert !result.status.ok
  assert "CONFIG_RUST=y" in (root / "kernel.log").read_text()?
  let record = json.decode((root / "M2-BSP-004.json").read_text()?)?.require(Map[Any])?
  assert record.get("outcome")?.require(Str)? == "failed"
}
