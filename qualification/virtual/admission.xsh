##! Serialize deadline-sensitive TCG sessions across worktrees.

## Refuse a Linux host with at least one runnable or blocked task per CPU.
export proc check(loadavg: Str, cpus: Int) -> Result[Unit, Error] {
  let fields = loadavg.fields()
  guard fields.len() == 5 and cpus > 0 else { fail "invalid host load sample" }
  let load = fields[0] as Float
  guard load >= 0.0 and load < cpus.float() else {
    fail f"TCG session not admitted: one-minute load {load} on {cpus} CPUs"
  }
}

## Keep the returned exclusive lock alive until guest teardown.
export proc acquire() -> Result[FsLock, Error] {
  let path = fp"{e"HOME"?}/.s/mac-session.lock"
  path.parent().mkdir()
  let held = fs.lock(path, false, true)?
  if system.uname()?.sysname == "Linux" {
    let count = run.text nproc
    check(p"/proc/loadavg".read_text()?, count.trim() as Int)
  }
  held
}
