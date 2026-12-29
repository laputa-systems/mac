use runtime

const report = """[{
  "FileSummary":{"Format":"elf64-littleaarch64","LoadName":"libgbm.so.1"},
  "ProgramHeaders":[{"ProgramHeader":{"Type":{"Name":"PT_LOAD"},"Offset":8192,"VirtualAddress":24576,"Alignment":16384}}],
  "DynamicSection":[{"Tag":1,"Library":"libdrm.so.2"}]
}]"""

test reject_incompatible_runtime {
  let deps = ["libdrm.so.2"]
  assert runtime.verify(report, "libgbm.so.1", deps) is Ok(_)
  assert runtime.verify(report, "libEGL.so.1", deps) is Err(_)
  assert runtime.verify(report, "libgbm.so.1", []) is Err(_)
  for broken in [
    report.replace("littleaarch64", with: "x86-64"),
    report.replace("PT_LOAD", with: "PT_NOTE"),
    report.replace("16384", with: "4096"),
    report.replace("24576", with: "20480"),
    report.replace("Tag\":1", with: "Tag\":29"),
    report.replace("Tag\":1", with: "Tag\":15"),
  ] {
    assert runtime.verify(broken, "libgbm.so.1", deps) is Err(_)
  }
}

test reject_malformed_readelf {
  for broken in [
    "{", "[]", report.replace("Format", with: "Other"),
    report.replace("PT_LOAD", with: "PT_UNKNOWN"),
    report.replace("VirtualAddress", with: "Address"),
    report.replace("8192", with: "-1"),
    report.replace("16384", with: "null"),
    report.replace("Tag", with: "Type"),
    report.replace("Library", with: "Other"),
  ] {
    assert runtime.verify(broken, "libgbm.so.1", ["libdrm.so.2"]) is Err(_)
  }
}
