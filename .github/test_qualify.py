#!/usr/bin/env python3
import json
from pathlib import Path
import platform
import shutil
import tempfile
import unittest
from unittest.mock import patch

import qualify


class HostedQualification(unittest.TestCase):
    def test_uart_controls(self) -> None:
        logs = Path("qualification/emulated/receipts/threadripper/logs")
        qualify.check_uart(logs)
        qualify.TMP.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=qualify.TMP) as tmp:
            work = Path(tmp)
            for name, contents in [
                ("good-inject.uart0.log", "M0-SENTINEL-PASS\n"),
                ("noinject.uart0.log", ""),
                ("badfw.stderr.log", "unrelated startup failure"),
                ("baduart.stderr.log", ""),
            ]:
                with self.subTest(log=name):
                    shutil.copytree(logs, work, dirs_exist_ok=True)
                    (work / name).write_text(contents)
                    with self.assertRaises(ValueError):
                        qualify.check_uart(work)

    def test_wrong_archive(self) -> None:
        qualify.TMP.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=qualify.TMP) as tmp:
            archive = Path(tmp) / "donor.tar.gz"
            archive.write_bytes(b"wrong archive")
            with self.assertRaises(ValueError):
                qualify.download(Path(tmp) / "download", archive.resolve().as_uri(), "0" * 64)

    def test_bsp_receipt(self) -> None:
        receipts = Path("qualification/emulated/receipts/threadripper")
        case = "M2-BSP-002"
        receipt = json.loads((receipts / f"{case}.json").read_text())
        with patch.object(qualify, "RECEIPTS", receipts), \
             patch.object(platform, "machine", return_value="x86_64"):
            digest = receipt["artifacts"]["uboot_bin_sha256"]
            qualify.receipt(case, "pass_build", "native-build", uboot_bin=digest)
            with self.assertRaises(ValueError):
                qualify.receipt(case, "pass_build", "native-build", uboot_bin="0" * 64)
            with self.assertRaises(ValueError):
                qualify.receipt(case, "pass_emulated", "tcg", uboot_bin=digest)
            with self.assertRaises(FileNotFoundError):
                qualify.receipt("M2-BSP-000", "pass_build", "native-build")


if __name__ == "__main__":
    unittest.main()
