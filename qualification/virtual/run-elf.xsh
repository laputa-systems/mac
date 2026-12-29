##! Verify packaged ELF bytes and inspect ARM64 loads in a trusted extracted root.
enum Entry: Str { Regular = "file", Link = "symlink", Tree = "tree" }
enum Format: Str { Arm64 = "elf64-littleaarch64" }
enum HeaderKind: Str {
  Load = "PT_LOAD", Dynamic = "PT_DYNAMIC", Note = "PT_NOTE", Table = "PT_PHDR", Tls = "PT_TLS",
  Frame = "PT_GNU_EH_FRAME", Relro = "PT_GNU_RELRO", Stack = "PT_GNU_STACK",
  Interpreter = "PT_INTERP", Property = "PT_GNU_PROPERTY",
}
type File = {kind: Entry, path: Str, sha256: Str}
type Root = {entries: List[File], root_sha256: Str}
type Receipt = {root_sha256: Str, replacements: List[Str]}
type Kind = {Name: HeaderKind}
type Flags = {Value: UInt}
type Segment = {Type: Kind, Offset: UInt, VirtualAddress: UInt, Alignment: UInt, MemSize: UInt, Flags: Flags}
type Header = {ProgramHeader: Segment}
type Summary = {Format: Format, File: Str}
type Elf = {FileSummary: Summary, ProgramHeaders: List[Header]}

cli main(root: Path, expected: Str, receipt_sha256: Str) {
  let manifest = (root / "var/lib/laputa/root.json").read_bytes()?
  guard manifest.sha256().hex() == expected else { fail "unexpected root manifest" }
  let receipt = (root / "var/lib/laputa/generation.json").read_bytes()?
  guard receipt.sha256().hex() == receipt_sha256 else { fail "unexpected generation" }
  let generation = json.decode(receipt as Str)?.require(Receipt)?
  let catalog = json.decode(manifest as Str)?.require(Root)?
  guard generation.root_sha256 == catalog.root_sha256 else { fail "root and generation disagree" }
  let files = collect {
    for entry in catalog.entries {
      continue unless entry.kind == .Regular
      let path = root / entry.path
      let binary = path.metadata()?.size >= 4 and bytes.read_at(path, 0, 4)? == b"\x7fELF"
      if entry.path in generation.replacements {
        guard !binary else { fail f"unqualified ELF overlay {path}" }
        continue
      }
      guard hash.digest_file(path, "sha256")?.hex() == entry.sha256 else { fail f"changed package file {path}" }
      yield path when binary
    }
  }
  guard !files.is_empty() else { fail "no ELF files" }
  let raw = run.text llvm-readelf --elf-output-style=JSON -l @files
  let objects = json.decode(raw)?.require(List[Elf])?
  guard objects.len() == files.len() else { fail "incomplete ELF inspection" }
  var count = 0
  var segments = 0
  var partial = 0
  for elf in objects {
    guard elf.FileSummary.Format == .Arm64 else { fail "unexpected ELF architecture" }
    continue when elf.ProgramHeaders.is_empty()
    let loads = [h.ProgramHeader for h in elf.ProgramHeaders if h.ProgramHeader.Type.Name == .Load]
    let relro = [h.ProgramHeader for h in elf.ProgramHeaders if h.ProgramHeader.Type.Name == .Relro]
    guard !loads.is_empty() and relro.len() == 1 else { fail "missing loads or ambiguous RELRO" }
    for load in loads {
      guard load.Alignment >= 16384 and load.Alignment % 16384 == 0 and
        load.Offset % 16384 == load.VirtualAddress % 16384 and ! (load.Flags.Value % 8 in [3, 7]) else {
        fail f"incompatible or writable executable load in {elf.FileSummary.File}"
      }
    }
    if (relro[0].VirtualAddress + relro[0].MemSize) % 16384 != 0 { partial += 1 }
    segments += loads.len()
    count += 1
  }
  guard count > 0 else { fail "no loadable objects" }
  print f"objects={count} loads={segments} relro_partial_end={partial}"
}
