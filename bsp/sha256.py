import hashlib
import sys


def main():
    h = hashlib.sha256()
    with open(sys.argv[1], "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    print(h.hexdigest())
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
