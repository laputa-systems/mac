import struct
import sys


def header(ino, mode, size, rdevmajor, rdevminor, namesize):
    fields = [ino, mode, 0, 0, 1, 0, size, 0, 0, rdevmajor, rdevminor, namesize, 0]
    text = "070701" + "".join(f"{v:08x}" for v in fields)
    return text.encode()


def entry(ino, name, mode, data, rdevmajor=0, rdevminor=0):
    name_b = name.encode() + b"\0"
    out = header(ino, mode, len(data), rdevmajor, rdevminor, len(name_b)) + name_b
    out += b"\0" * ((-len(out)) % 4)
    out += data
    out += b"\0" * ((-len(data)) % 4)
    return out


def build_cpio(init_data):
    out = b""
    out += entry(1, "init", 0o100755, init_data)
    out += entry(2, "dev", 0o40755, b"")
    out += entry(3, "dev/console", 0o20600, b"", 5, 1)
    out += entry(4, "dev/null", 0o20666, b"", 1, 3)
    out += entry(5, "proc", 0o40755, b"")
    out += entry(6, "TRAILER!!!", 0, b"")
    out += b"\0" * ((-len(out)) % 512)
    return out


if __name__ == "__main__":
    init_path, out_path = sys.argv[1], sys.argv[2]
    with open(init_path, "rb") as f:
        init_data = f.read()
    data = build_cpio(init_data)
    with open(out_path, "wb") as f:
        f.write(data)
    print(f"cpio {len(data)} bytes -> {out_path}")
