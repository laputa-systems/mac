import json
import sys

CONFIG = {
    "dram_base": 0x800000000,
    "dram_size": 0x40000000,
    "macho_vmaddr": 0xFFFFF00004000000,
    "macho_vmsize": 0x200000,
    "iobase": 0x200000000,
    "uart0_reg": 0x210000,
    "qemuport0_reg": 0x220000,
    "qemuport0_irq": 601,
    "aic_reg": 0x3000,
    "aic_len": 0x8000,
    "aic_iack_offset": 0x2004,
    "aic_compatible": "aic,2",
    "cntfrq_hz": 24000000,
    "cpu_impl_base": 0x201000000,
    "cpm_impl_base": 0x201001000,
    "impl_len": 0x1000,
    "firmware_version": "qemu-sptm",
    "boot_args": "m0=1 serial=0",
}

MEMORY_MAP_PROPS = [
    "TrustCache",
    "RAMDisk",
    "BootKC-rx",
    "BootKC-bx",
    "BootKC-ro",
    "BootKC-rs",
    "BootKC-rw",
    "BootKC-le",
    "BootKC-virt",
    "BootKC-entry",
    "TXM-ro",
    "TXM-rx",
    "TXM-bx",
    "TXM-rw",
    "TXM-le",
    "TXM-virt",
    "TXM-entry",
    "SPTM-ro",
    "SPTM-rx",
    "SPTM-rw",
    "SPTM-le",
    "SPTM-virt",
    "SPTM-entry",
    "DeviceTree",
    "BootArgs",
    "CL4-dummypage",
]


def load_phys():
    return CONFIG["dram_base"] + (CONFIG["macho_vmaddr"] & ((1 << 35) - 1))


def emit_header(path, bad_uart=False):
    lines = ["#pragma once"]
    for key, value in CONFIG.items():
        if isinstance(value, int):
            lines.append(f"#define M0_{key.upper()} 0x{value:X}ULL")
        elif isinstance(value, str):
            lines.append(f'#define M0_{key.upper()} "{value}"')
    lines.append(f"#define M0_LOAD_PHYS 0x{load_phys():X}ULL")
    uart0_phys = CONFIG['iobase'] + CONFIG['uart0_reg'] + (0x10000 if bad_uart else 0)
    lines.append(f"#define M0_UART0_PHYS 0x{uart0_phys:X}ULL")
    lines.append(f"#define M0_QEMUPORT0_PHYS 0x{CONFIG['iobase'] + CONFIG['qemuport0_reg']:X}ULL")
    lines.append(f"#define M0_AIC_PHYS 0x{CONFIG['iobase'] + CONFIG['aic_reg']:X}ULL")
    with open(path, "w") as f:
        f.write("\n".join(lines) + "\n")


if __name__ == "__main__":
    if len(sys.argv) == 2 and sys.argv[1] == "--load-phys":
        print(hex(load_phys()))
    elif len(sys.argv) == 2 and sys.argv[1] == "--json":
        print(json.dumps(CONFIG, indent=2))
    elif len(sys.argv) >= 3 and sys.argv[1] == "--header":
        emit_header(sys.argv[2], bad_uart="--bad-uart" in sys.argv[3:])
    else:
        sys.stderr.write("usage: m0_config.py --json | --load-phys | --header PATH [--bad-uart]\n")
        raise SystemExit(2)
