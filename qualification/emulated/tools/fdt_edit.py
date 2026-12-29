import hashlib
import struct
import sys
from enum import Enum

FDT_MAGIC = 0xD00DFEED
FDT_BEGIN_NODE = 1
FDT_END_NODE = 2
FDT_PROP = 3
FDT_NOP = 4
FDT_END = 9


class Node:
    def __init__(self, name):
        self.name = name
        self.props = []
        self.children = []

    def set_prop(self, name, value):
        for i, (n, _v) in enumerate(self.props):
            if n == name:
                self.props[i] = (name, value)
                return
        self.props.append((name, value))

    def find(self, path):
        node = self
        for part in path.strip("/").split("/"):
            if not part:
                continue
            for child in node.children:
                if child.name == part:
                    node = child
                    break
            else:
                raise KeyError(path)
        return node


def parse(data):
    if struct.unpack_from(">I", data, 0)[0] != FDT_MAGIC:
        raise ValueError("bad FDT magic")
    (_magic, _total, off_struct, off_strings, off_memrsv, _ver, _last, boot_cpu, size_strings, size_struct) = struct.unpack_from(
        ">IIIIIIIIII", data, 0
    )
    memrsv = []
    off = off_memrsv
    while True:
        addr, size = struct.unpack_from(">QQ", data, off)
        off += 16
        if addr == 0 and size == 0:
            break
        memrsv.append((addr, size))
    strtab = data[off_strings : off_strings + size_strings]

    def getstr(n):
        end = strtab.index(b"\0", n)
        return strtab[n:end].decode()

    root = None
    stack = []
    off = off_struct
    end_struct = off_struct + size_struct
    while off < end_struct:
        tok = struct.unpack_from(">I", data, off)[0]
        off += 4
        if tok == FDT_BEGIN_NODE:
            stop = data.index(b"\0", off)
            name = data[off:stop].decode()
            off = (stop + 4) & ~3
            node = Node(name)
            if stack:
                stack[-1].children.append(node)
            else:
                root = node
            stack.append(node)
        elif tok == FDT_END_NODE:
            stack.pop()
        elif tok == FDT_PROP:
            length, nameoff = struct.unpack_from(">II", data, off)
            off += 8
            value = data[off : off + length]
            off += (length + 3) & ~3
            stack[-1].props.append((getstr(nameoff), value))
        elif tok == FDT_NOP:
            continue
        elif tok == FDT_END:
            break
        else:
            raise ValueError(f"bad FDT token {tok}")
    return root, memrsv, boot_cpu


def serialize(root, memrsv, boot_cpu):
    strings = {}
    string_blob = bytearray()

    def stroff(name):
        if name not in strings:
            strings[name] = len(string_blob)
            string_blob.extend(name.encode() + b"\0")
        return strings[name]

    struct_blob = bytearray()

    def emit(node):
        struct_blob.extend(struct.pack(">I", FDT_BEGIN_NODE))
        name_b = node.name.encode() + b"\0"
        struct_blob.extend(name_b)
        while len(struct_blob) % 4:
            struct_blob.append(0)
        for pname, value in node.props:
            struct_blob.extend(struct.pack(">III", FDT_PROP, len(value), stroff(pname)))
            struct_blob.extend(value)
            while len(struct_blob) % 4:
                struct_blob.append(0)
        for child in node.children:
            emit(child)
        struct_blob.extend(struct.pack(">I", FDT_END_NODE))

    emit(root)
    struct_blob.extend(struct.pack(">I", FDT_END))

    header_size = 40
    memrsv_size = (len(memrsv) + 1) * 16
    off_memrsv = header_size
    off_struct = off_memrsv + memrsv_size
    off_strings = off_struct + len(struct_blob)
    total = off_strings + len(string_blob)
    header = struct.pack(
        ">IIIIIIIIII",
        FDT_MAGIC,
        total,
        off_struct,
        off_strings,
        off_memrsv,
        17,
        16,
        boot_cpu,
        len(string_blob),
        len(struct_blob),
    )
    out = bytearray(header)
    for addr, size in memrsv:
        out.extend(struct.pack(">QQ", addr, size))
    out.extend(struct.pack(">QQ", 0, 0))
    out.extend(struct_blob)
    out.extend(string_blob)
    assert len(out) == total
    return bytes(out)


class Mode(Enum):
    BASELINE = ""
    CORRUPT = "--corrupt-magic"
    CPU_DOMAIN = "--cpu-domain"
    DISK = "--virtio-disk"
    NO_OPP = "--cpu-domain-no-opp"


def select_emulated_devices(root: Node, mode: Mode = Mode.BASELINE) -> None:
    root.set_prop("model", b"qemu-sptm synthetic T8103\0")
    names = [
        "aliases", "cpus", "timer", "clock-ref", "soc", "chosen", "memory@800000000",
    ]
    cpu_props = {"compatible", "device_type", "reg"}
    devices = ["serial@235200000", "interrupt-controller@23b100000"]
    if mode in (Mode.CPU_DOMAIN, Mode.NO_OPP, Mode.DISK):
        names.append("opp-table-0")
        devices.append("performance-controller@210e20000")
        cpu_props.update(("performance-domains", "#cooling-cells"))
        if mode is not Mode.NO_OPP:
            cpu_props.add("operating-points-v2")
    root.children = [root.find(name) for name in names]
    aliases = root.find("aliases")
    aliases.props = [prop for prop in aliases.props if prop[0] == "serial0"]
    cpus = root.find("cpus")
    cpu = cpus.find("cpu@0")
    cpus.children = [cpu]
    cpu.props = [prop for prop in cpu.props if prop[0] in cpu_props]
    soc = root.find("soc")
    soc.children = [soc.find(name) for name in devices]
    for device in soc.children:
        device.children = []
        device.props = [prop for prop in device.props if prop[0] != "power-domains"]
    if mode is Mode.DISK:
        aic = soc.find("interrupt-controller@23b100000")
        disk = Node("virtio_mmio@400000000")
        disk.set_prop("compatible", b"virtio,mmio\0")
        disk.set_prop("reg", struct.pack(">QQ", 0x400000000, 0x200))
        disk.set_prop("interrupt-parent", dict(aic.props)["phandle"])
        disk.set_prop("interrupts", struct.pack(">III", 0, 606, 4))
        disk.set_prop("dma-coherent", b"")
        root.children.append(disk)


def main():
    dtb_path, out_path = sys.argv[1], sys.argv[2]
    bootargs = sys.argv[3]
    initrd_start = int(sys.argv[4], 0)
    initrd_size = int(sys.argv[5], 0)
    with open(dtb_path, "rb") as f:
        data = f.read()
    if hashlib.sha256(data).hexdigest() != "d1d6bf5a3b1a79d505ecee4569cae94ec1930cce55aaa921a71620e43d8682c1":
        raise SystemExit("expected t8103-j274.dtb from the locked Aurora 7.4.0-aurora26 payload")
    root, memrsv, boot_cpu = parse(data)
    if len(sys.argv) > 7:
        raise SystemExit("expected a single FDT mode")
    try:
        mode = Mode(sys.argv[6]) if len(sys.argv) == 7 else Mode.BASELINE
    except ValueError as error:
        raise SystemExit(str(error)) from error
    select_emulated_devices(root, mode)
    chosen = root.find("/chosen")
    chosen.set_prop("bootargs", bootargs.encode() + b"\0")
    chosen.set_prop("linux,initrd-start", struct.pack(">Q", initrd_start))
    chosen.set_prop("linux,initrd-end", struct.pack(">Q", initrd_start + initrd_size))
    out = serialize(root, memrsv, boot_cpu)
    if mode is Mode.CORRUPT:
        bad = bytearray(out)
        bad[0:4] = b"\0\0\0\0"
        out = bytes(bad)
    with open(out_path, "wb") as f:
        f.write(out)
    print(f"fdt {len(data)} -> {len(out)} bytes (bootargs={bootargs!r} initrd={initrd_start:#x}+{initrd_size:#x}) -> {out_path}")


if __name__ == "__main__":
    main()
