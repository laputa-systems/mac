import struct
import sys


def native_entry_offset(data):
    if data[56:60] != b"ARMd":
        raise ValueError("not an ARM64 Linux Image (missing ARMd magic at offset 56)")
    word = struct.unpack_from("<I", data, 4)[0]
    if (word >> 26) != 0b000101:
        raise ValueError(f"expected branch at offset 4, got {word:#x}")
    imm = word & 0x3FFFFFF
    if imm & 0x2000000:
        imm -= 0x4000000
    return 4 + imm * 4


if __name__ == "__main__":
    with open(sys.argv[1], "rb") as f:
        data = f.read(4096)
    print(native_entry_offset(data))
