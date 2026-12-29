use qualification.virtual.admission

test session_admission_checks_load_and_capacity [error] {
  admission.check("12.30 20.30 14.00 4/100 15", 32)
  assert admission.check("32.00 20.30 14.00 4/100 15", 32) is Err(_)
  assert admission.check("77.08 46.79 28.90 85/2137 2626048", 32) is Err(_)
  assert admission.check("missing", 32) is Err(_)
  assert admission.check("0.00 0.00 0.00 1/10 1", 0) is Err(_)
}

test concurrent_session_cannot_acquire_the_host_lock [error, fs, process, env] {
  tempdir home {
    let lock = home / ".s/mac-session.lock"
    lock.parent().mkdir()
    let held = fs.lock(lock, false, true)?
    env ({HOME: home.display()}) {
      if let Err(failure) = admission.acquire() {
        assert failure.errno == 11 or failure.errno == 35
      } else { fail "concurrent session was admitted" }
    }
    assert held.path == lock
  }
}
