import struct
import sys

ET_EXEC = 2
EM_AARCH64 = 183
PT_LOAD = 1
PF_R = 4
PF_X = 1


def build_elf(flat, entry_off, load_addr):
    entry = load_addr + entry_off
    ehsize = 64
    phentsize = 56
    phoff = ehsize
    fileoff = 0x10000
    ehdr = struct.pack(
        "<16sHHIQQQIHHHHHH",
        b"\x7fELF" + bytes([2, 1, 1, 0]) + b"\0" * 8,
        ET_EXEC,
        EM_AARCH64,
        1,
        entry,
        phoff,
        0,
        0,
        ehsize,
        phentsize,
        1,
        0,
        0,
        0,
    )
    phdr = struct.pack(
        "<IIQQQQQQ",
        PT_LOAD,
        PF_R | PF_X,
        fileoff,
        load_addr,
        load_addr,
        len(flat),
        len(flat),
        0x10000,
    )
    out = ehdr + phdr
    out = out.ljust(fileoff, b"\0") + flat
    return out


if __name__ == "__main__":
    flat_path, entry_off, load_addr, out_path = sys.argv[1], int(sys.argv[2], 0), int(sys.argv[3], 0), sys.argv[4]
    with open(flat_path, "rb") as f:
        flat = f.read()
    data = build_elf(flat, entry_off, load_addr)
    with open(out_path, "wb") as f:
        f.write(data)
    print(f"elf {len(data)} bytes entry={hex(load_addr + entry_off)} -> {out_path}")
