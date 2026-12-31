##! Classified failures the diagnostic init reports before poweroff.
## Why the diagnostic init stopped.
export enum DiagnosticFailure: Str {
  FirmwareArchiveChanged = "firmware-archive-changed",
  UnboundFirmwareArchive = "unbound-firmware-archive",
  MissingGenerationReceipt = "missing-generation-receipt",
}
type Notice = {reason: DiagnosticFailure}
const prefix = "LAPUTA_DIAGNOSTIC_FAILURE"

## Read every classified failure line from the guest console.
export proc parse_failures(console: Str) -> Result[List[DiagnosticFailure], Error] {
  collect {
    for line in console.lines() {
      let parts = line.trim().split(" ", 1)
      if parts.len() == 2 and parts[0] == prefix {
        let notice = json.decode(parts[1])?.require_exact(Notice)?
        yield notice.reason
      }
    }
  }
}
