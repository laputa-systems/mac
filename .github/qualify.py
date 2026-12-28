#!/usr/bin/env python3
"""Fail hosted jobs on missing evidence or failed cases in the reporting harnesses."""

import hashlib
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import tarfile
from typing import Literal

sys.path.insert(0, "qualification/emulated/tools")
from fdt_edit import parse

TMP = Path(".work/tmp")
M0 = TMP / "m0"
BSP = TMP / "m2-bsp"
DIST = TMP / "artifacts/kernel-dist.tar.xz"
RECEIPTS = M0 / "receipts"


def digest(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def receipt(case: str, outcome: Literal["pass_build", "pass_emulated"],
            backend: Literal["tcg", "native-build"], **artifacts: str) -> None:
    data = json.loads((RECEIPTS / f"{case}.json").read_text())
    if data["schema"] != 1 or (backend == "tcg" and data["machine"] != "darwin"):
        raise ValueError(f"{case}: wrong schema or machine")
    if (data["id"], data["outcome"], data["backend"]) != (case, outcome, backend):
        raise ValueError(f"{case}: unexpected receipt {data}")
    if data["host"]["machine"] != platform.machine() or data["host"]["system"] != "Linux":
        raise ValueError(f"{case}: wrong runner")
    for key, value in artifacts.items():
        if data["artifacts"][key + "_sha256"] != value:
            raise ValueError(f"{case}: {key} digest mismatch")
    print(case, outcome, artifacts)


def emulated() -> None:
    qemu = digest(TMP / "qemu/build/qemu-system-aarch64")
    receipt("M0-BUILD-001", "pass_build", "tcg", qemu=qemu)
    cases = ["good-inject"] * 5 + ["badfw", "baduart", "noinject"]
    for index, tag in enumerate(cases, 1):
        boot = "baduart" if tag == "baduart" else "good"
        adt = "badfw" if tag == "badfw" else "good"
        receipt(f"M0-EMU-{index:03}", "pass_emulated", "tcg", qemu=qemu,
                bootkc=digest(M0 / f"bootkc-{boot}.macho"), dtree=digest(M0 / f"{adt}.adt"),
                log=digest(M0 / f"{tag}.uart0.log"))

    check_uart(M0)


def check_uart(work: Path) -> None:
    waiting = [
        "M0-PAYLOAD-START", "M0-TIMER-TICK-PASS", "M0-ADT-PASS", "M0-AIC-IDLE-PASS",
        "M0-FIQ-EXC", "M0-FIQ-PASS", "M0-AIC-WAIT",
    ]
    injected = waiting + [
        "M0-IRQ-EXC", "M0-AIC-GOT byte=0x5a count=1", "M0-AIC-PASS", "M0-SENTINEL-PASS",
    ]
    for tag, expected in [("good-inject", injected), ("noinject", waiting)]:
        lines = (work / f"{tag}.uart0.log").read_text().splitlines()
        if [line for line in lines if line.startswith("M0-")] != expected:
            raise ValueError(f"{tag}: unexpected UART sequence {lines}")
    for tag in ("badfw", "baduart"):
        if (work / f"{tag}.uart0.log").read_bytes():
            raise ValueError(f"{tag}: unexpected UART output")
    if "firmware-version doesn't match qemu-sptm" not in (work / "badfw.stderr.log").read_text():
        raise ValueError("missing firmware rejection")
    for tag in ("noinject", "baduart"):
        if "terminating on signal 15" not in (work / f"{tag}.stderr.log").read_text():
            raise ValueError(f"{tag}: emulator did not survive until harness teardown")


def bsp() -> None:
    aura = {}
    for variant in ("dev", "stage1", "stage2"):
        path = BSP / "aura" / variant / "aura.macho"
        if not path.read_bytes().startswith(bytes.fromhex("cffaedfe0c000001")):
            raise ValueError(f"{path}: expected arm64 Mach-O")
        aura[f"aura_{variant}_macho"] = digest(path)
    if len(set(aura.values())) != 3:
        raise ValueError("duplicate Aura variants")
    receipt("M2-BSP-001", "pass_build", "native-build", log=digest(BSP / "aura.log"), **aura)

    binary = BSP / "u-boot/u-boot.bin"
    dtb = BSP / "u-boot/u-boot.dtb"
    receipt("M2-BSP-002", "pass_build", "native-build", log=digest(BSP / "uboot.log"),
            uboot_bin=digest(binary), uboot_dtb=digest(dtb))
    root, _, _ = parse(dtb.read_bytes())
    if b"apple,j274" not in dict(root.props)["compatible"].split(b"\0"):
        raise ValueError("wrong U-Boot board")
    if b"U-Boot " not in binary.read_bytes():
        raise ValueError("missing U-Boot version")

    dtbs = {}
    for name, data in distribution(("dtb/apple/t8103-j274.dtb", "dtb/apple/t8103-j313.dtb")).items():
        path = BSP / "kernel" / name
        if data != path.read_bytes():
            raise ValueError(f"{name}: DTB differs from locked distribution")
        dtbs[f"dtb_{path.stem.removeprefix('t8103-')}"] = digest(path)
    receipt("M2-BSP-003", "pass_build", "native-build", log=digest(BSP / "kernel.log"), **dtbs)


def distribution(names: tuple[str, ...]) -> dict[str, bytes]:
    members = {}
    with tarfile.open(DIST, "r|xz") as archive:
        for entry in archive:
            name = entry.name.partition("/")[2]
            if name in names and entry.isfile():
                stream = archive.extractfile(entry)
                if stream is None:
                    raise ValueError(f"{name}: unreadable archive member")
                with stream:
                    members[name] = stream.read()
                if len(members) == len(names):
                    return members
    raise ValueError(f"missing distribution inputs: {set(names) - members.keys()}")


def download(path: Path, url: str, expected: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["curl", "-fsSL", "--retry", "3", url, "-o", path], check=True)
    if digest(path) != expected:
        raise ValueError(f"{path}: archive digest mismatch")
    print(url, expected)


def build_qemu() -> None:
    entries = json.loads(Path("sources.lock").read_text())["entries"]
    source, = (entry for entry in entries if entry["name"] == "qemu-sptm")
    kernel, = (entry for entry in entries if entry["name"] == "kernel-aurora")
    payload, = (item for item in kernel["artifacts"] if item["name"] == "payload")
    download(DIST, payload["url"], payload["sha256"])
    archive = TMP / "qemu.tar.gz"
    download(archive, source["source_url"], source["source_sha256"])
    tree = TMP / "qemu"
    tree.mkdir()
    subprocess.run(["tar", "xzf", archive, "--strip-components=1", "-C", tree], check=True)
    subprocess.run(["./configure", "--python=/usr/bin/python3", "--target-list=aarch64-softmmu",
                    "--without-default-features", "--enable-tcg", "--enable-fdt=internal",
                    "--disable-werror", "--disable-docs"], cwd=tree, check=True)
    subprocess.run(["ninja", "-C", tree / "build", "-j", os.environ["JOBS"],
                    "qemu-system-aarch64"], check=True)


def linux_boot() -> None:
    for name, data in distribution(("Image", "dtb/apple/t8103-j274.dtb")).items():
        (DIST.parent / Path(name).name).write_bytes(data)
    subprocess.run(["sh", "qualification/emulated/run-m0.1.sh"], check=True)
    check_linux_boot()


def check_linux_boot() -> None:
    qemu = digest(Path(os.environ["QEMU_SPTM"]))
    work = M0 / "m01"
    image = digest(DIST.parent / "Image")
    board = digest(DIST.parent / "t8103-j274.dtb")
    for index in range(1, 7):
        boot, log = ("corrupt", "corrupt") if index == 6 else ("trampoline", "linux")
        receipt(f"M0.1-{index:03}", "pass_emulated", "tcg", qemu=qemu,
                image=image, board=board, initrd=digest(work / "initrd.cpio"),
                bootkc=digest(work / f"bootkc-{boot}.macho"), dtree=digest(work / "linux.adt"),
                log=digest(work / f"{log}.uart0.log"))


def main() -> None:
    suite = os.environ["SUITE"]
    TMP.mkdir(parents=True, exist_ok=True)
    os.environ["TMPDIR"] = str(TMP.resolve())
    os.environ["PATH"] = "/usr/lib/llvm-18/bin:" + os.environ["PATH"]
    os.environ["JOBS"] = str(os.cpu_count() or 1)
    if suite == "emulated":
        build_qemu()
        os.environ["QEMU_SPTM"] = str((TMP / "qemu/build/qemu-system-aarch64").resolve())
        subprocess.run(["sh", "qualification/emulated/run-m0.sh"], check=True)
        emulated()
        linux_boot()
    elif suite == "bsp":
        subprocess.run(["rustup", "toolchain", "install", os.environ["RUSTUP_TOOLCHAIN"],
                        "--profile", "minimal", "--target", "aarch64-unknown-none-softfloat"], check=True)
        subprocess.run(["sh", "qualification/bsp/run-m2-bsp.sh"], check=True)
        try:
            bsp()
        except (OSError, ValueError, KeyError):
            for log in BSP.glob("*.log"):
                print(log, *log.read_text(errors="replace").splitlines()[-30:], sep="\n", file=sys.stderr)
            raise
    else:
        raise ValueError(f"unknown qualification suite {suite}")


if __name__ == "__main__":
    main()
