import hashlib
import json
import os
import platform
import subprocess
import sys
import time


def sha256(path):
    if not path or not os.path.exists(path):
        return None
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


OUTCOMES = {
    "pass_build",
    "pass_virtual",
    "pass_emulated",
    "pass_replay",
    "pass_hardware",
    "blocked",
    "unsupported",
    "failed",
    "untested",
}


def uname(args):
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=5).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return ""


started = time.time()
args = {}
_env_started = os.environ.get("M0_RECEIPT_STARTED_EPOCH")
if _env_started:
    try:
        started = float(_env_started)
    except ValueError:
        pass
for a in sys.argv[1:]:
    if "=" in a:
        k, v = a.split("=", 1)
        args[k] = v

outcome = args.get("outcome", "untested")
if outcome not in OUTCOMES:
    print(f"receipt: unknown outcome {outcome!r}", file=sys.stderr)
    raise SystemExit(2)

receipt = {
    "schema": 1,
    "id": args.get("id", "unknown"),
    "outcome": outcome,
    "backend": args.get("backend", ""),
    "machine": args.get("machine", "darwin"),
    "host": {
        "hostname": platform.node(),
        "system": platform.system(),
        "machine": platform.machine(),
        "uname": uname(["uname", "-a"]),
    },
    "artifacts": {
        "qemu_sha256": sha256(args.get("qemu", "")),
        "bootkc_sha256": sha256(args.get("bootkc", "")),
        "dtree_sha256": sha256(args.get("dtree", "")),
        "log_sha256": sha256(args.get("log", "")),
    },
    "started_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(started)),
    "duration_s": round(time.time() - started, 3),
    "notes": args.get("notes", ""),
}
for key, value in args.items():
    if key.startswith("art:"):
        receipt["artifacts"][key[4:] + "_sha256"] = sha256(value)

out = args.get("out", "")
data = json.dumps(receipt, indent=2) + "\n"
if out:
    with open(out, "w") as f:
        f.write(data)
print(data)
