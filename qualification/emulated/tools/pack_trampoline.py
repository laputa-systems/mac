import hashlib
import struct
import sys

from m0_config import get_config, load_phys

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

    digest = hashlib.sha256(image).hexdigest()
    if sys.argv[9:]:
        if sys.argv[9:] != ["--source-modules", digest]:
            raise SystemExit("source module Image differs from verified build")
    elif digest != "2c594f8178a1ad9ca4b30b94fe5ec306170229e24782dfbd9794bbc6d42f1551":
        raise SystemExit("expected Image from the locked Aurora 7.4.0-aurora26 payload")
    cfg = get_config("linux")
    text_offset, image_size = struct.unpack_from("<QQ", image, 8)
    if (kern_phys - text_offset) % (2 << 20) or fdt_phys % 8 or len(dtb) > 2 << 20:
        raise SystemExit("invalid arm64 Image or FDT placement")
    # Linux maps the entire MAX_FDT_SIZE window as data before the first memset.
    if not (cfg["dram_base"] <= kern_phys
            and kern_phys + max(len(image), image_size) <= load_phys(cfg)
            and load_phys(cfg) + cfg["macho_vmsize"] + 0x200000 <= fdt_phys
            and fdt_phys + (2 << 20) <= initrd_phys
            and initrd_phys + len(initrd) <= cfg["dram_base"] + cfg["dram_size"]):
        raise SystemExit("Image, trampoline, FDT or initramfs overlaps or exceeds guest RAM")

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
