#!/xsh
##! Seed and verify the XFS state tree of the diagnostic disk from its read-only root.
use installer.state_seed
use system.first_boot
use system.installed_state

proc prepare(root: Path, state: Path) [fs, process, error] {
  let mounts = [line.fields() for line in p"/proc/self/mountinfo".read_lines()? if line.fields().len() > 4 and line.fields()[4] == root.display()]
  guard mounts.len() == 1 else { fail "expected one mounted generation root" }
  let disk = installed_state.installed_disk(p"/sys", mounts[0][2])?
  guard let device = installed_state.installed_state_device(disk)? else { fail "no state partition on generation disk" }
  state.mkdir()
  linux.mount(device.bytes(), state, fstype: "xfs", options: ["nosuid", "nodev"])
  defer linux.umount(state)
  let accounts = state / first_boot.accounts_path
  let restricted = p"/collector.accounts".read_text()?
  if ! (state / "format").exists()? {
    (state / "seed").remove()
    for name in installed_state.installed_state_trees {
      fp"{state}/{name}".remove()
    }
    let document = p"/first-boot.document".read_text()?
    state_seed.seed_state(root, state, document)?
    p"/dev/console".write("LAPUTA_STATE_SEEDED\n")
  }
  installed_state.check_state_trees(state)?
  guard accounts.read_text()? == restricted else { fail "collector account differs from this boot" }
  p"/dev/console".write("LAPUTA_STATE_READY\n")
}

proc main() {
  guard args.len() == 2 else { fail "usage: prepare-state ROOT STATE" }
  match (try { prepare(fp"{args[0]}", fp"{args[1]}")? }) {
    Ok(_) => {}
    Err(problem) => {
      p"/dev/console".write(f"LAPUTA_STATE_FAILED {problem.message}\n")
      exit 1
    }
  }
}

main()
