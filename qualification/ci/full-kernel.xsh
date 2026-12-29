use kernel

let tmp = fs.cwd()? / ".work/tmp"
tmp.mkdir()
env ({TMPDIR: tmp.display()}) { kernel.qualify(tmp) }
