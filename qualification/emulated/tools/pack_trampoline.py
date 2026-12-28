import struct
import sys

TRAMP_MAGIC = 0x4D302E315452414D
DESC_SIZE = 88


def align(value, unit=8):
    return (value + unit - 1) & ~(unit - 1)


if __name__ == "__main__":
    image_path, dtb_path, initrd_path, kern_phys_s, fdt_phys_s, initrd_phys_s, entry_off_s, out_path = sys.argv[1:9]
    kern_phys = int(kern_phys_s, 0)
    fdt_phys = int(fdt_phys_s, 0)
    initrd_phys = int(initrd_phys_s, 0)
    entry_off = int(entry_off_s, 0)

    with open(image_path, "rb") as f:
        image = f.read()
    with open(dtb_path, "rb") as f:
        dtb = f.read()
    with open(initrd_path, "rb") as f:
        initrd = f.read()

    image_off = align(DESC_SIZE)
    dtb_off = image_off + align(len(image))
    initrd_off = dtb_off + align(len(dtb))
    total = initrd_off + len(initrd)

    desc = struct.pack(
        "<QQQQQQQQQQQ",
        TRAMP_MAGIC,
        image_off,
        len(image),
        dtb_off,
        len(dtb),
        initrd_off,
        len(initrd),
        kern_phys,
        fdt_phys,
        initrd_phys,
        entry_off,
    )
    flat = bytearray()
    flat.extend(desc)
    flat.extend(b"\0" * (image_off - len(flat)))
    flat.extend(image)
    flat.extend(b"\0" * (dtb_off - len(flat)))
    flat.extend(dtb)
    flat.extend(b"\0" * (initrd_off - len(flat)))
    flat.extend(initrd)
    assert len(flat) == total

    with open(out_path, "wb") as f:
        f.write(bytes(flat))
    print(
        f"packed blob {len(flat):#x}: image@{image_off:#x}+{len(image):#x} "
        f"dtb@{dtb_off:#x}+{len(dtb):#x} initrd@{initrd_off:#x}+{len(initrd):#x} -> {out_path}"
    )
