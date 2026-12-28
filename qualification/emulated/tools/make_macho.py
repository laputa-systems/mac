import struct
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0])
from m0_config import get_config, profile_from_argv

CONFIG = get_config(profile_from_argv(sys.argv))

MH_MAGIC_64 = 0xFEEDFACF
CPU_TYPE_ARM64 = 0x0100000C
MH_EXECUTE = 0x2
LC_SEGMENT_64 = 0x19
LC_UNIXTHREAD = 0x5
ARM_THREAD_STATE = 1
FILEOFF = 0x1000


def segment_command(flat_len):
    segname = b"__TEXT_EXEC".ljust(16, b"\0")
    return struct.pack(
        "<II16sQQQQiiII",
        LC_SEGMENT_64,
        72,
        segname,
        CONFIG["macho_vmaddr"],
        CONFIG["macho_vmsize"],
        FILEOFF,
        flat_len,
        7,
        5,
        0,
        0,
    )


def unixthread_command(entry_pc):
    x = [0] * 29
    state = struct.pack("<II", ARM_THREAD_STATE, 70)
    state += b"".join(struct.pack("<Q", v) for v in x)
    state += struct.pack("<QQQQ", 0, 0, 0, entry_pc)
    state += struct.pack("<II", 0, 0)
    return struct.pack("<II", LC_UNIXTHREAD, 8 + len(state)) + state


def build(flat, entry_offset):
    entry_pc = CONFIG["macho_vmaddr"] + entry_offset
    cmds = segment_command(len(flat)) + unixthread_command(entry_pc)
    header = struct.pack(
        "<IIIIIIII",
        MH_MAGIC_64,
        CPU_TYPE_ARM64,
        0,
        MH_EXECUTE,
        2,
        len(cmds),
        0,
        0,
    )
    out = header + cmds
    out = out.ljust(FILEOFF, b"\0") + flat
    out = out.ljust(FILEOFF + CONFIG["macho_vmsize"], b"\0")
    return out


if __name__ == "__main__":
    pos = []
    it = iter(sys.argv[1:])
    for arg in it:
        if arg == "--profile":
            next(it)
        elif not arg.startswith("--"):
            pos.append(arg)
    flat_path, entry_offset, out_path = pos[0], int(pos[1], 0), pos[2]
    with open(flat_path, "rb") as f:
        flat = f.read()
    data = build(flat, entry_offset)
    with open(out_path, "wb") as f:
        f.write(data)
    print(f"macho {len(data)} bytes (flat {len(flat)}, entry+0x{entry_offset:x}) -> {out_path}")
