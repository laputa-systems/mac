import struct
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0])
from m0_config import MEMORY_MAP_PROPS, get_config, profile_from_argv

PROFILE = profile_from_argv(sys.argv)
CONFIG = get_config(PROFILE)


def prop(name, data):
    if isinstance(data, str):
        data = data.encode() + b"\0"
    elif isinstance(data, int):
        data = struct.pack("<I", data)
    elif isinstance(data, tuple) and len(data) == 2 and all(isinstance(x, int) for x in data):
        data = struct.pack("<QQ", *data)
    pad = (-len(data)) % 4
    return name.encode().ljust(32, b"\0")[:32] + struct.pack("<I", len(data)) + data + b"\0" * pad


def node(name, props, children):
    all_props = [prop("name", name)] + [prop(n, d) for n, d in props]
    body = b"".join(all_props) + b"".join(children)
    return struct.pack("<II", len(all_props), len(children)) + body


def io_reg(base, length):
    return (base, length)


def build(firmware_version=None):
    cfg = CONFIG
    chain = PROFILE == "chain"
    aura = PROFILE == "aura" or chain
    fw = firmware_version or cfg["firmware_version"]

    memory_map = node(
        "memory-map",
        [(name, (0, 0)) for name in MEMORY_MAP_PROPS],
        [],
    )
    chosen = node(
        "chosen",
        [
            ("firmware-version", fw),
            ("dram-base", struct.pack("<Q", cfg["dram_base"]) if chain else (cfg["dram_base"], 0)),
            ("dram-size", struct.pack("<Q", cfg["dram_size"]) if chain else (cfg["dram_size"], 0)),
            *([("chip-id", 0x8103)] if aura else []),
            *([("unique-chip-id", struct.pack("<Q", 1))] if chain else []),
        ],
        [memory_map],
    )
    cpu0 = node(
        "cpu0",
        [
            ("clock-frequency", cfg["cntfrq_hz"]),
            *([("reg", 0), ("cpu-id", 0), ("state", "running")] if chain else []),
            ("cpu-impl-reg", io_reg(cfg["cpu_impl_base"], cfg["impl_len"])),
            ("cpm-impl-reg", io_reg(cfg["cpm_impl_base"], cfg["impl_len"])),
        ],
        [],
    )
    cpus = node("cpus", [], [cpu0])

    aic = node(
        "aic",
        [
            ("compatible", cfg["aic_compatible"]),
            ("reg", io_reg(cfg["aic_reg"], cfg["aic_len"])),
            ("aic-iack-offset", (cfg["aic_iack_offset"], 0)),
            ("ipid-mask", bytes(128 if cfg["aic_compatible"] == "aic,1" else 64)),
        ],
        [],
    )
    uart0 = node("uart0", [("reg", io_reg(cfg["uart0_reg"], 0x1000))], [])
    qemuport0 = node(
        "qemuport0",
        [
            ("reg", io_reg(cfg["qemuport0_reg"], 0x1000)),
            ("interrupts", cfg["qemuport0_irq"]),
        ],
        [],
    )
    ranges = struct.pack("<QQ", 0, cfg["iobase"])
    cells = []
    identity = []
    if aura:
        cells = [("#address-cells", 2), ("#size-cells", 2)]
        ranges += struct.pack("<Q", cfg["aic_reg"] + cfg["aic_len"])
        identity = [("model", "Apple Mac mini (M1, 2020)"), ("target-type", "J274")]
    devices = [aic, uart0, qemuport0]
    if chain:
        ranges = struct.pack("<QQQ", 0, 0, 0x240000000)
        identity.append(("serial-number", "SYNTHETIC-J274"))
        identity.append(("manufacturer", "QEMU"))
        devices.append(node("pmgr", [("reg", io_reg(0x23b700000, 0x80000))], []))
    arm_io = node("arm-io", [("ranges", ranges), *cells], devices)

    root = node("root", [("compatible", fw), *cells, *identity], [chosen, cpus, arm_io])
    return root


if __name__ == "__main__":
    pos = []
    it = iter(sys.argv[1:])
    for arg in it:
        if arg == "--profile":
            next(it)
        elif not arg.startswith("--"):
            pos.append(arg)
    out_path = pos[0]
    fw = pos[1] if len(pos) > 1 else None
    data = build(fw)
    with open(out_path, "wb") as f:
        f.write(data)
    print(f"adt {len(data)} bytes -> {out_path} firmware={fw or CONFIG['firmware_version']}")
