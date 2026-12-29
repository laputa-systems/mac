use qualification.ci.hosted

test uart_controls [error, fs] {
  let logs = p"qualification/emulated/receipts/threadripper/logs"
  hosted.uart(logs)
  tempdir work {
    for tag in ["good-inject", "badfw", "baduart", "noinject"] {
      for kind in ["uart0", "stderr"] {
        let file = f"{tag}.{kind}.log"
        (logs / file).copy(to: work / file)
      }
    }
    hosted.uart(work)
    let wrong: Map[Str] = {"good-inject.uart0.log": "M0-SENTINEL-PASS\n", "noinject.uart0.log": "",
      "badfw.stderr.log": "unrelated startup failure", "baduart.stderr.log": ""}
    for {key, value} in wrong {
      (work / key).write_atomic(value)
      assert hosted.uart(work) is Err(_)
      (work / key).write_atomic((logs / key).read_text()?)
    }
  }
}

test wrong_archive [error, fs] {
  tempdir work {
    let file = work / "archive"
    file.write("original")
    let expected = hosted.digest(file)?
    hosted.verify(file, expected)
    file.write_atomic("corrupt")
    assert hosted.verify(file, expected) is Err(_)
  }
}

test bsp_receipt [error, fs] {
  let dir = p"qualification/emulated/receipts/threadripper"
  let id = "M2-BSP-002"
  let artifact: Map[Str] = {uboot_bin: "586b94c196c18b92eda1a65403d7ca7fe25fb9f76b7c2d4d2f071572f240a25d"}
  hosted.receipt(dir, id, "x86_64", "pass_build", "native-build", artifact)
  assert hosted.receipt(dir, id, "x86_64", "pass_build", "native-build", {uboot_bin: "bad"}) is Err(_)
  assert hosted.receipt(dir, id, "x86_64", "pass_emulated", "tcg", artifact) is Err(_)
  assert hosted.receipt(dir, "M2-BSP-000", "x86_64", "pass_build", "native-build", artifact) is Err(_)
}
