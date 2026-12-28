import hashlib
import io
import os
import sys
import urllib.request
import zipfile


def main():
    lock_path = sys.argv[1]
    dest = sys.argv[2]
    module_name = sys.argv[3] if len(sys.argv) > 3 else "confined_task.xsh"
    archive_url = ""
    expected_sha = ""
    for line in open(lock_path):
        parts = line.split()
        if len(parts) == 4 and parts[0] == "archive":
            archive_url = parts[1]
            expected_sha = parts[3]
    expected_module_sha = ""
    for line in open(lock_path):
        parts = line.split()
        if len(parts) == 3 and parts[0] == "module" and parts[1] == module_name:
            expected_module_sha = parts[2]
    if not archive_url or not expected_sha or not expected_module_sha:
        print(f"incomplete vm-module.lock {lock_path}", file=sys.stderr)
        return 1
    with urllib.request.urlopen(archive_url, timeout=120) as response:
        data = response.read()
    actual_sha = hashlib.sha256(data).hexdigest()
    if actual_sha != expected_sha:
        print(f"archive sha256 mismatch: {actual_sha} != {expected_sha}", file=sys.stderr)
        return 1
    with zipfile.ZipFile(io.BytesIO(data)) as zf:
        member = None
        for name in zf.namelist():
            if name.endswith(module_name):
                member = name
                break
        if member is None:
            print(f"{module_name} not found in pinned archive", file=sys.stderr)
            return 1
        content = zf.read(member)
    module_sha = hashlib.sha256(content).hexdigest()
    if module_sha != expected_module_sha:
        print(f"{module_name} sha256 mismatch: {module_sha} != {expected_module_sha}", file=sys.stderr)
        return 1
    with open(dest, "wb") as f:
        f.write(content)
    print(f"wrote {dest} sha256={module_sha}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
