#!/bin/xsh
proc main() {
  let identity = unix.id()?
  guard identity.uid == 1000 and identity.euid == 1000 and identity.gid == 1000 and identity.egid == 1000 and
      (identity.groups |> all { .gid == 1000 }) else { fail "wrong serial identity" }
  guard e"USER"? == "serial" and e"SHELL"? == "/bin/xshi" and fs.cwd()? == p"/home/serial" else { fail "wrong login environment" }
  for fd in [0, 1, 2] {
    guard unix.ttyname(fd)? == "/dev/ttySAC0" else { fail "wrong serial terminal" }
  }
  guard unix.tty_session()? > 1 and unix.foreground_group()? > 1 else { fail "no controlling UART" }
  print "SERIAL USER 1000 ttySAC0"
}
