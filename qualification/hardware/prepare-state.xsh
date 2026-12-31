#!/xsh
##! Seed and verify the XFS state tree of the diagnostic disk from its read-only root.
use installer.state_seed
use system.installed_state

proc prepare(root: Path, state: Path) [fs, error] {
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
