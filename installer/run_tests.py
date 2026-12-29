import builtins
import filecmp
import hashlib
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib
from unittest import mock

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PLAN_PY = os.path.join(ROOT, "installer", "plan.py")
sys.path.insert(0, os.path.join(ROOT, "installer"))
import plan as planner

SECTOR = 512
TOTAL_SECTORS = 65536
ENTRIES_SECTORS = 32
DISK_GUID = "11111111-2222-3333-4444-555555555555"


def build_fixture(path, overlap_recovery=False, corrupt=False, last_slot=False):
    entries = [
        (planner.ESP_GUID, "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAA1", 2048, 10243, "EFI"),
        (planner.APFS_GUID, "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAA2", 10244, 39999, "Macintosh HD"),
    ]
    if overlap_recovery:
        entries.append((planner.HFS_GUID, "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAA3", 38000, 38999, "Recovery HD"))
    else:
        entries.append((planner.HFS_GUID, "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAA3", 40000, 40959, "Recovery HD"))
    entries_raw = bytearray(planner.ENTRY_COUNT * planner.ENTRY_SIZE)
    for i, (tguid, uguid, first, last, name) in enumerate(entries):
        slot = planner.ENTRY_COUNT - 1 if last_slot and i == 1 else i
        base = slot * planner.ENTRY_SIZE
        entries_raw[base:base + 16] = planner.guid_bytes(tguid)
        entries_raw[base + 16:base + 32] = planner.guid_bytes(uguid)
        struct.pack_into("<QQ", entries_raw, base + 32, first, last)
        name_bytes = name.encode("utf-16-le")
        entries_raw[base + 56:base + 56 + len(name_bytes)] = name_bytes
    entries_crc = zlib.crc32(bytes(entries_raw)) & 0xFFFFFFFF
    first_usable = 2 + ENTRIES_SECTORS
    last_usable = TOTAL_SECTORS - ENTRIES_SECTORS - 2
    primary = bytearray(planner.build_header(1, TOTAL_SECTORS - 1, first_usable, last_usable,
                                              DISK_GUID, 2, entries_crc))
    if corrupt:
        primary[40] ^= 0xFF
    backup = planner.build_header(TOTAL_SECTORS - 1, 1, first_usable, last_usable,
                                  DISK_GUID, TOTAL_SECTORS - 1 - ENTRIES_SECTORS, entries_crc)
    with open(path, "wb") as f:
        f.truncate(TOTAL_SECTORS * SECTOR)
        mbr = bytearray(SECTOR)
        mbr[446 + 4] = 0xEE
        struct.pack_into("<I", mbr, 446 + 8, 1)
        struct.pack_into("<I", mbr, 446 + 12, min(TOTAL_SECTORS - 1, 0xFFFFFFFF))
        mbr[510:512] = b"\x55\xaa"
        f.seek(0)
        f.write(bytes(mbr))
        f.seek(SECTOR)
        f.write(bytes(primary))
        f.seek(2 * SECTOR)
        f.write(bytes(entries_raw))
        f.seek((TOTAL_SECTORS - 1 - ENTRIES_SECTORS) * SECTOR)
        f.write(bytes(entries_raw))
        f.seek((TOTAL_SECTORS - 1) * SECTOR)
        f.write(backup)


def base_request(**overrides):
    request = {
        "mode": "shrink-apfs",
        "apfs_shrink_bytes": 4096 * SECTOR,
        "apfs_free_bytes": 8192 * SECTOR,
        "root_bytes": 2048 * SECTOR,
        "state_bytes": 1024 * SECTOR,
        "esp_bytes": 0,
    }
    request.update(overrides)
    return request


def run_cli(*args):
    return subprocess.run([sys.executable, PLAN_PY, *args], capture_output=True, text=True)


def write_json(path, obj):
    with open(path, "w") as f:
        f.write(json.dumps(obj))


def sha256(path):
    return hashlib.sha256(open(path, "rb").read()).hexdigest()


RESULTS = []


def check(case, ok, detail):
    RESULTS.append((case, bool(ok), detail))
    print(f"{'PASS' if ok else 'FAIL'} {case} {detail}")


def interrupted_recovery(work: str, fixture: str) -> bool:
    original_open = builtins.open
    original_fsync = os.fsync
    disk = os.path.join(work, "interrupted.img")
    snapshot = os.path.join(work, "interrupted.snapshot")
    directory_inode = os.stat(work).st_ino

    class InterruptedWrite(OSError):
        pass

    for applying in (True, False):
        for interrupted_write in range(1, 5):
            shutil.copyfile(fixture, disk)
            if os.path.exists(snapshot):
                os.unlink(snapshot)
            plan = planner.plan_install(planner.parse_gpt(disk), base_request())
            if not applying:
                planner.apply_plan(disk, plan, snapshot)
            synced = []
            writes = 0

            def record_sync(fd):
                synced.append(os.fstat(fd).st_ino)
                return original_fsync(fd)

            class InterruptedFile:
                def __init__(self, wrapped):
                    self.wrapped = wrapped

                def __enter__(self):
                    return self

                def __exit__(self, *args):
                    return self.wrapped.__exit__(*args)

                def __getattr__(self, name):
                    return getattr(self.wrapped, name)

                def write(self, data):
                    nonlocal writes
                    if applying:
                        assert synced.index(os.stat(snapshot).st_ino) < synced.index(directory_inode)
                    writes += 1
                    if writes == interrupted_write:
                        self.wrapped.write(data[:len(data) // 2])
                        raise InterruptedWrite
                    return self.wrapped.write(data)

            def interrupt_open(path, mode="r", *args, **kwargs):
                opened = original_open(path, mode, *args, **kwargs)
                if path == disk and mode == "r+b":
                    return InterruptedFile(opened)
                return opened

            try:
                with mock.patch("builtins.open", side_effect=interrupt_open), mock.patch("os.fsync", side_effect=record_sync):
                    if applying:
                        planner.apply_plan(disk, plan, snapshot)
                    else:
                        planner.restore_snapshot(disk, snapshot)
            except InterruptedWrite:
                pass
            else:
                raise AssertionError("table write was not interrupted")
            with mock.patch("os.fsync", side_effect=record_sync):
                planner.restore_snapshot(disk, snapshot)
            assert os.stat(disk).st_ino in synced
            assert filecmp.cmp(disk, fixture, shallow=False)

    synced = []
    shutil.copyfile(fixture, disk)
    os.unlink(snapshot)
    plan = planner.plan_install(planner.parse_gpt(disk), base_request())
    with mock.patch("os.fsync", side_effect=record_sync):
        planner.apply_plan(disk, plan, snapshot)
    assert os.stat(disk).st_ino in synced
    return True


def main():
    work = tempfile.mkdtemp(prefix="mac-installer-test-")
    try:
        fixture = os.path.join(work, "disk.img")
        build_fixture(fixture)
        check("M2-INST-interruption", interrupted_recovery(work, fixture),
              "partial apply and restore writes recover original bytes with durability barriers")
        req = os.path.join(work, "request.json")
        plan_path = os.path.join(work, "plan.json")

        write_json(req, base_request())
        r = run_cli("plan", "--disk", fixture, "--request", req, "--out", plan_path)
        plan = json.load(open(plan_path))
        check("M2-INST-001-plan", r.returncode == 0 and plan["status"] == "planned",
              f"rc={r.returncode} status={plan['status']}")

        applied = os.path.join(work, "applied.img")
        shutil.copyfile(fixture, applied)
        snap = os.path.join(work, "snapshot.bin")
        r = run_cli("apply", "--disk", applied, "--plan", plan_path, "--snapshot", snap)
        ok = r.returncode == 0
        detail = r.stderr.strip()
        if ok:
            info = planner.parse_gpt(applied)
            names = {e["name"]: e for e in info["entries"]}
            ok = ("LaputaRoot" in names and "LaputaState" in names
                  and names["Macintosh HD"]["last_lba"] == 39999 - 4096)
            detail = f"entries={sorted(names)}"
        check("M2-INST-001-apply", ok, detail)
        before = sha256(applied)
        bad_snap = os.path.join(work, "truncated.bin")
        shutil.copyfile(snap, bad_snap)
        os.truncate(bad_snap, os.stat(bad_snap).st_size - 1)
        r = run_cli("rollback", "--disk", applied, "--snapshot", bad_snap)
        check("M2-INST-010-truncated-snapshot", r.returncode == 2 and sha256(applied) == before,
              "truncated rollback refused before writing")
        r = run_cli("apply", "--disk", applied, "--plan", plan_path, "--snapshot", snap)
        check("M2-INST-011-stale-plan", r.returncode == 2 and sha256(applied) == before,
              "reapplying a stale plan leaves both GPTs unchanged")

        r = run_cli("plan", "--disk", applied, "--request", req, "--out", plan_path)
        plan2 = json.load(open(plan_path))
        check("M2-INST-002-idempotent", r.returncode == 0 and plan2["status"] == "already-installed"
              and plan2["operations"] == [], f"status={plan2['status']}")

        before = sha256(fixture)
        r = run_cli("rollback", "--disk", applied, "--snapshot", snap)
        ok = r.returncode == 0 and sha256(applied) == before
        check("M2-INST-003-rollback", ok, f"rc={r.returncode}")
        final_slot = os.path.join(work, "last-slot.img")
        build_fixture(final_slot, last_slot=True)
        final_plan = planner.plan_install(planner.parse_gpt(final_slot), base_request())
        original = sha256(final_slot)
        planner.apply_plan(final_slot, final_plan, snap + ".last")
        planner.restore_snapshot(final_slot, snap + ".last")
        check("M2-INST-015-last-slot", sha256(final_slot) == original, "restored final backup sector")
        plan["operations"][0]["partition_index"] = 2
        write_json(plan_path, plan)
        r = run_cli("apply", "--disk", applied, "--plan", plan_path, "--snapshot", snap + ".new")
        check("M2-INST-012-changed-operation", r.returncode == 2 and sha256(applied) == before,
              "refused shrink redirected at Recovery")
        with open(applied, "r+b") as f:
            f.seek(-SECTOR - 1, os.SEEK_END)
            f.write(b"\x01")
        r = run_cli("plan", "--disk", applied, "--request", req, "--out", plan_path)
        check("M2-INST-013-backup-crc", r.returncode == 2, "corrupt backup table refused")

        write_json(req, base_request(root_bytes=-SECTOR))
        r = run_cli("plan", "--disk", fixture, "--request", req, "--out", plan_path)
        check("M2-INST-014-invalid-size", r.returncode == 2, "negative size refused")

        write_json(req, base_request(apfs_shrink_bytes=16384 * SECTOR))
        r = run_cli("plan", "--disk", fixture, "--request", req, "--out", plan_path)
        plan3 = json.load(open(plan_path))
        codes = [x["code"] for x in plan3["refusals"]]
        check("M2-INST-004-insufficient-free", r.returncode == 2 and "INSUFFICIENT_FREE_SPACE" in codes,
              f"codes={codes}")

        write_json(req, base_request(mode="whole-disk"))
        r = run_cli("plan", "--disk", fixture, "--request", req, "--out", plan_path)
        plan4 = json.load(open(plan_path))
        codes = [x["code"] for x in plan4["refusals"]]
        check("M2-INST-005-whole-disk-refused", r.returncode == 2 and "WHOLE_DISK_REFUSED" in codes,
              f"codes={codes}")

        overlap_fixture = os.path.join(work, "overlap.img")
        build_fixture(overlap_fixture, overlap_recovery=True)
        write_json(req, base_request())
        r = run_cli("plan", "--disk", overlap_fixture, "--request", req, "--out", plan_path)
        plan5 = json.load(open(plan_path))
        codes = [x["code"] for x in plan5["refusals"]]
        check("M2-INST-006-protected-overlap",
              r.returncode == 2 and "PROTECTED_PARTITION" in codes, f"codes={codes}")

        r = run_cli("apply", "--disk", "/dev/null", "--plan", plan_path, "--snapshot", snap)
        check("M2-INST-007-block-device-refused", r.returncode == 2 and "BLOCK_DEVICE_REFUSED" in r.stderr,
              f"rc={r.returncode} err={r.stderr.strip()[:80]}")

        corrupt_fixture = os.path.join(work, "corrupt.img")
        build_fixture(corrupt_fixture, corrupt=True)
        corrupt_hash = sha256(corrupt_fixture)
        r = run_cli("plan", "--disk", corrupt_fixture, "--request", req, "--out", plan_path)
        check("M2-INST-008-corrupt-gpt-refused", r.returncode == 2 and "CORRUPT_GPT" in r.stderr,
              f"rc={r.returncode} err={r.stderr.strip()[:80]}")

        check("M2-INST-009-negative-control-unmodified", sha256(corrupt_fixture) == corrupt_hash,
              "corrupt fixture unchanged after refused plan")
    finally:
        shutil.rmtree(work, ignore_errors=True)
    failed = [c for c, ok, _ in RESULTS if not ok]
    print(f"installer tests: passed={len(RESULTS) - len(failed)} failed={len(failed)}")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
