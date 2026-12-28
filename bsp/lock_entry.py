import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def main():
    name = sys.argv[1]
    field = sys.argv[2]
    lock_path = os.path.join(ROOT, "sources.lock")
    with open(lock_path) as f:
        lock = json.load(f)
    for entry in lock["entries"]:
        if entry["name"] == name:
            if field.startswith("artifact:"):
                parts = field.split(":", 3)
                index = int(parts[1])
                value = entry.get("artifacts", [])[index].get(parts[2], "")
            else:
                value = entry.get(field, "")
            print(value)
            return 0
    print(f"no lock entry named {name}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
