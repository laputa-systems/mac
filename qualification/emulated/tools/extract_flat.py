import struct
import sys


def cstr(data, off):
    end = data.index(b"\0", off)
    return data[off:end].decode()


def extract_macho(data):
    magic, _cpu, _sub, _filetype, ncmds = struct.unpack_from("<IIIII", data, 0)
    assert magic == 0xFEEDFACF, hex(magic)
    segs = []
    symtab = None
    off = 32
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmd == 0x19:
            _c, _s, _name, vmaddr, _memsize, fileoff, filesize = struct.unpack_from(
                "<II16sQQQQ", data, off
            )
            segs.append((vmaddr, fileoff, filesize))
        elif cmd == 0x2:
            symtab = struct.unpack_from("<IIII", data, off + 8)
        off += cmdsize
    segs = [s for s in segs if s[2] > 0]
    base = min(s[0] for s in segs)
    end = max(s[0] + s[2] for s in segs)
    assert end - base < (256 << 20), "implausible Mach-O span"
    flat = bytearray(end - base)
    for vmaddr, fileoff, filesize in segs:
        flat[vmaddr - base : vmaddr - base + filesize] = data[fileoff : fileoff + filesize]
    entry = None
    symoff, nsyms, stroff, _strsize = symtab
    for i in range(nsyms):
        n_strx, n_type, _sect, _desc, n_value = struct.unpack_from("<IBBHQ", data, symoff + i * 16)
        if n_type & 0x0E != 0x0E or n_strx == 0:
            continue
        if cstr(data, stroff + n_strx) in ("_start", "start"):
            entry = n_value - base
    assert entry is not None, "no _start symbol"
    return bytes(flat), entry


def extract_elf(data):
    assert data[:4] == b"\x7fELF" and data[4] == 2
    e_phoff = struct.unpack_from("<Q", data, 32)[0]
    e_shoff = struct.unpack_from("<Q", data, 40)[0]
    e_phentsize, e_phnum = struct.unpack_from("<HH", data, 54)
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", data, 58)
    loads = []
    for i in range(e_phnum):
        p_type, _f, p_offset, _v, p_paddr, p_filesz = struct.unpack_from(
            "<IIQQQQ", data, e_phoff + i * e_phentsize
        )
        if p_type == 1 and p_filesz:
            loads.append((p_paddr, p_offset, p_filesz))
    def section(i):
        return struct.unpack_from("<IIQQQQIIQQ", data, e_shoff + i * e_shentsize)

    shstr_off = section(e_shstrndx)[4]
    entry = None
    for i in range(e_shnum):
        sh = section(i)
        if cstr(data, shstr_off + sh[0]) != ".symtab":
            continue
        symoff, entsize, nsyms = sh[4], sh[9], sh[5] // sh[9]
        stroff = section(sh[6])[4]
        for j in range(nsyms):
            st_name, _info, _other, _shndx, st_value = struct.unpack_from(
                "<IBBHQQ", data, symoff + j * entsize
            )[:5]
            if st_name and cstr(data, stroff + st_name) == "_start":
                entry = st_value
    assert entry is not None, "no _start symbol"
    text_base = None
    for paddr, poff, filesz in loads:
        if paddr <= entry < paddr + max(filesz, 1):
            text_base = paddr
    assert text_base is not None, "entry not in any PT_LOAD"
    loads = [x for x in loads if x[0] >= text_base]
    base = text_base
    end = max(x[0] + x[2] for x in loads)
    assert end - base < (256 << 20), "implausible ELF span"
    flat = bytearray(end - base)
    for paddr, poff, filesz in loads:
        flat[paddr - base : paddr - base + filesz] = data[poff : poff + filesz]
    return bytes(flat), entry - base


if __name__ == "__main__":
    with open(sys.argv[1], "rb") as f:
        data = f.read()
    flat, entry = extract_elf(data) if data[:4] == b"\x7fELF" else extract_macho(data)
    with open(sys.argv[2], "wb") as f:
        f.write(flat)
    print(entry)
