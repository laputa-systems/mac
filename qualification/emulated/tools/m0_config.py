import json
import sys

BASE_CONFIG = {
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

LINUX_PROFILE = {
    "dram_size": 0x200000000,
    "macho_vmsize": 0x3800000,
    "iobase": 0,
    "uart0_reg": 0x235200000,
    "qemuport0_reg": 0x235208000,
    "qemuport0_irq": 607,
    "aic_reg": 0x23B100000,
    "aic_compatible": "aic,1",
    "aic_len": 0x8000,
    "boot_args": "m01=1 serial=0",
}

PROFILES = {
    "default": {},
    "linux": LINUX_PROFILE,
    "aura": LINUX_PROFILE,
    "chain": LINUX_PROFILE,
}


def get_config(profile="default"):
    if profile not in PROFILES:
        raise ValueError(f"unknown profile {profile!r}; choices: {sorted(PROFILES)}")
    cfg = dict(BASE_CONFIG)
    cfg.update(PROFILES[profile])
    return cfg


CONFIG = get_config()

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


def load_phys(cfg=None):
    cfg = cfg or CONFIG
    return cfg["dram_base"] + (cfg["macho_vmaddr"] & ((1 << 35) - 1))


def emit_header(path, bad_uart=False, profile="default"):
    cfg = get_config(profile)
    lines = ["#pragma once"]
    for key, value in cfg.items():
        if isinstance(value, int):
            lines.append(f"#define M0_{key.upper()} 0x{value:X}ULL")
        elif isinstance(value, str):
            lines.append(f'#define M0_{key.upper()} "{value}"')
    lines.append(f"#define M0_LOAD_PHYS 0x{load_phys(cfg):X}ULL")
    uart0_phys = cfg["iobase"] + cfg["uart0_reg"] + (0x10000 if bad_uart else 0)
    lines.append(f"#define M0_UART0_PHYS 0x{uart0_phys:X}ULL")
    lines.append(f"#define M0_QEMUPORT0_PHYS 0x{cfg['iobase'] + cfg['qemuport0_reg']:X}ULL")
    lines.append(f"#define M0_AIC_PHYS 0x{cfg['iobase'] + cfg['aic_reg']:X}ULL")
    with open(path, "w") as f:
        f.write("\n".join(lines) + "\n")


def profile_from_argv(argv):
    if "--profile" in argv:
        return argv[argv.index("--profile") + 1]
    return "default"


if __name__ == "__main__":
    profile = profile_from_argv(sys.argv)
    rest = []
    skip = False
    for arg in sys.argv[1:]:
        if skip:
            skip = False
            continue
        if arg == "--profile":
            skip = True
            continue
        rest.append(arg)
    if rest and rest[0] == "--load-phys":
        print(hex(load_phys(get_config(profile))))
    elif rest and rest[0] == "--json":
        print(json.dumps(get_config(profile), indent=2))
    elif len(rest) >= 2 and rest[0] == "--header":
        emit_header(rest[1], bad_uart="--bad-uart" in rest[2:], profile=profile)
    else:
        sys.stderr.write("usage: m0_config.py [--profile NAME] --json | --load-phys | --header PATH [--bad-uart]\n")
        raise SystemExit(2)
