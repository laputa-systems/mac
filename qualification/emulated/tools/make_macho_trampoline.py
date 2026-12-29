import struct
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0])
from m0_config import get_config

MH_MAGIC_64 = 0xFEEDFACF
CPU_TYPE_ARM64 = 0x0100000C
MH_EXECUTE = 0x2
LC_SEGMENT_64 = 0x19
LC_UNIXTHREAD = 0x5
ARM_THREAD_STATE = 1
FILEOFF = 0x1000
CODE_VMSIZE = 0x200000
BLOB_VMSIZE = get_config("linux")["macho_vmsize"]


def segment_command(name, vmaddr, vmsize, fileoff, filesize):
    return struct.pack(
        "<II16sQQQQiiII",
        LC_SEGMENT_64,
        72,
        name.encode().ljust(16, b"\0"),
        vmaddr,
        vmsize,
        fileoff,
        filesize,
        7,
        7,
        0,
        0,
    )


def unixthread_command(entry_pc):
    state = struct.pack("<II", ARM_THREAD_STATE, 70)
    state += b"".join(struct.pack("<Q", 0) for _ in range(29))
    state += struct.pack("<QQQQ", 0, 0, 0, entry_pc)
    state += struct.pack("<II", 0, 0)
    return struct.pack("<II", LC_UNIXTHREAD, 8 + len(state)) + state


if __name__ == "__main__":
    code_path, entry_offset, blob_path, out_path = sys.argv[1], int(sys.argv[2], 0), sys.argv[3], sys.argv[4]
    cfg = get_config("linux")
    vmaddr = cfg["macho_vmaddr"]
    with open(code_path, "rb") as f:
        code = f.read()
    with open(blob_path, "rb") as f:
        blob = f.read()
    if sys.argv[5:]:
        if sys.argv[5:] != ["--aura"] or len(blob) < 0x820 or blob[0x808:0x810] != b"AURALOAD":
            raise SystemExit("expected raw Aura image with load header")
        footprint = struct.unpack_from("<Q", blob, 0x818)[0]
        if max(footprint, len(blob)) > BLOB_VMSIZE - (4 << 20):
            raise SystemExit("Aura image overlaps firmware framebuffer")
    if len(code) > CODE_VMSIZE:
        raise SystemExit(f"code flat {len(code):#x} exceeds code segment {CODE_VMSIZE:#x}")
    if len(blob) > BLOB_VMSIZE:
        raise SystemExit(f"blob flat {len(blob):#x} exceeds blob segment {BLOB_VMSIZE:#x}")

    # qemu-sptm scans __TEXT_EXEC.vmsize bytes from fileoff even for a short stub.
    blob_fileoff = FILEOFF + CODE_VMSIZE
    cmds = (
        segment_command("__TEXT_EXEC", vmaddr, CODE_VMSIZE, FILEOFF, len(code))
        + segment_command("__M01BLOB", vmaddr + CODE_VMSIZE, BLOB_VMSIZE, blob_fileoff, len(blob))
        + unixthread_command(vmaddr + entry_offset)
    )
    header = struct.pack(
        "<IIIIIIII",
        MH_MAGIC_64,
        CPU_TYPE_ARM64,
        0,
        MH_EXECUTE,
        3,
        len(cmds),
        0,
        0,
    )
    out = header + cmds
    out = out.ljust(FILEOFF, b"\0") + code
    out = out.ljust(blob_fileoff, b"\0") + blob
    total_span = FILEOFF + CODE_VMSIZE + BLOB_VMSIZE
    out = out.ljust(total_span, b"\0")
    with open(out_path, "wb") as f:
        f.write(out)
    print(f"trampoline macho {len(out)} bytes (code {len(code):#x}, blob {len(blob):#x}) -> {out_path}")
