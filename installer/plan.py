import json
import os
import stat
import struct
import sys
import uuid
import zlib

SECTOR = 512
GPT_SIGNATURE = b"EFI PART"
ESP_GUID = "C12A7328-F81F-11D2-BA4B-00A0C93EC93B"
APFS_GUID = "7C3457EF-0000-11AA-AA11-00306543ECAC"
HFS_GUID = "48465300-0000-11AA-AA11-00306543ECAC"
LINUX_FS_GUID = "0FC63DAF-8483-4772-8E79-3D69D8477DE4"
LAPUTA_NAMESPACE = uuid.UUID("6d616369-6e73-7461-6c6c-2d7631000001")
ENTRY_COUNT = 128
ENTRY_SIZE = 128
HEADER_SIZE = 92


class Refusal(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code
        self.message = message


def guid_bytes(text):
    return uuid.UUID(text).bytes_le


def guid_text(raw):
    return str(uuid.UUID(bytes_le=raw)).upper()


def derived_guid(disk_guid, name):
    return str(uuid.uuid5(LAPUTA_NAMESPACE, disk_guid + ":" + name)).upper()


def read_exact(f, offset, size):
    f.seek(offset)
    data = f.read(size)
    if len(data) != size:
        raise Refusal("TRUNCATED_DISK", f"short read at offset {offset}")
    return data


def parse_gpt(path):
    with open(path, "rb") as f:
        mbr = read_exact(f, 0, SECTOR)
        if mbr[510:512] != b"\x55\xaa":
            raise Refusal("NOT_GPT", "missing protective MBR signature")
        ptype = mbr[446 + 4]
        if ptype != 0xEE:
            raise Refusal("NOT_GPT", f"protective MBR partition type {ptype:#x} is not 0xEE")
        header = read_exact(f, SECTOR, HEADER_SIZE)
        if header[0:8] != GPT_SIGNATURE:
            raise Refusal("NOT_GPT", "missing EFI PART header")
        header_size = struct.unpack_from("<I", header, 12)[0]
        stored_crc = struct.unpack_from("<I", header, 16)[0]
        crc_data = bytearray(header[:header_size])
        struct.pack_into("<I", crc_data, 16, 0)
        if zlib.crc32(bytes(crc_data)) & 0xFFFFFFFF != stored_crc:
            raise Refusal("CORRUPT_GPT", "primary header CRC mismatch")
        my_lba = struct.unpack_from("<Q", header, 24)[0]
        if my_lba != 1:
            raise Refusal("CORRUPT_GPT", f"primary header MyLBA {my_lba} is not 1")
        disk_guid = guid_text(header[56:72])
        entries_lba = struct.unpack_from("<Q", header, 72)[0]
        count = struct.unpack_from("<I", header, 80)[0]
        esize = struct.unpack_from("<I", header, 84)[0]
        stored_ecrc = struct.unpack_from("<I", header, 88)[0]
        if esize < ENTRY_SIZE:
            raise Refusal("CORRUPT_GPT", f"partition entry size {esize} too small")
        entries_raw = read_exact(f, entries_lba * SECTOR, count * esize)
        if zlib.crc32(entries_raw) & 0xFFFFFFFF != stored_ecrc:
            raise Refusal("CORRUPT_GPT", "partition entries CRC mismatch")
        entries = []
        for i in range(count):
            e = entries_raw[i * esize:(i + 1) * esize]
            if e[0:16] == b"\x00" * 16:
                continue
            first, last = struct.unpack_from("<QQ", e, 32)
            name_raw = e[56:128]
            name = name_raw.decode("utf-16-le", "replace").split("\x00")[0]
            entries.append({
                "index": i,
                "type_guid": guid_text(e[0:16]),
                "unique_guid": guid_text(e[16:32]),
                "first_lba": first,
                "last_lba": last,
                "attributes": struct.unpack_from("<Q", e, 48)[0],
                "name": name,
            })
        backup_lba = struct.unpack_from("<Q", header, 32)[0]
        return {
            "path": path,
            "disk_guid": disk_guid,
            "entries_lba": entries_lba,
            "entry_count": count,
            "entry_size": esize,
            "backup_lba": backup_lba,
            "entries": entries,
            "size_bytes": os.fstat(f.fileno()).st_size,
        }


def sectors_for(nbytes):
    if nbytes % SECTOR != 0:
        raise Refusal("UNALIGNED_REQUEST", f"size {nbytes} is not a multiple of {SECTOR}")
    return nbytes // SECTOR


def find_apfs(info):
    containers = [e for e in info["entries"] if e["type_guid"] == APFS_GUID]
    if not containers:
        raise Refusal("NO_APFS_CONTAINER", "no Apple APFS container partition found")
    return max(containers, key=lambda e: e["last_lba"] - e["first_lba"])


def find_esp(info):
    for e in info["entries"]:
        if e["type_guid"] == ESP_GUID:
            return e
    return None


def overlaps(a_first, a_last, b_first, b_last):
    return a_first <= b_last and b_first <= a_last


def plan_install(info, request):
    refusals = []

    def refuse(code, message):
        refusals.append({"code": code, "message": message})

    mode = request.get("mode", "")
    if mode == "whole-disk":
        refuse("WHOLE_DISK_REFUSED", "whole-disk install is refused for Apple disks; use shrink-apfs")
        return {"status": "refused", "refusals": refusals, "operations": []}
    if mode != "shrink-apfs":
        refuse("BAD_MODE", f"unknown install mode {mode!r}")
        return {"status": "refused", "refusals": refusals, "operations": []}

    try:
        shrink_sectors = sectors_for(int(request["apfs_shrink_bytes"]))
        root_sectors = sectors_for(int(request["root_bytes"]))
        state_sectors = sectors_for(int(request["state_bytes"]))
        esp_sectors = sectors_for(int(request.get("esp_bytes", 0)))
        free_sectors = sectors_for(int(request["apfs_free_bytes"]))
    except (KeyError, ValueError) as exc:
        refuse("BAD_REQUEST", f"invalid request numbers: {exc}")
        return {"status": "refused", "refusals": refusals, "operations": []}
    except Refusal as exc:
        refuse(exc.code, exc.message)
        return {"status": "refused", "refusals": refusals, "operations": []}

    container = find_apfs(info)
    root_name = request.get("root_name", "LaputaRoot")
    state_name = request.get("state_name", "LaputaState")
    esp_name = request.get("esp_name", "EFI")

    existing_root = [e for e in info["entries"] if e["name"] == root_name]
    existing_state = [e for e in info["entries"] if e["name"] == state_name]
    if existing_root and existing_state:
        if (existing_root[0]["last_lba"] - existing_root[0]["first_lba"] + 1 == root_sectors
                and existing_state[0]["last_lba"] - existing_state[0]["first_lba"] + 1 == state_sectors):
            return {"status": "already-installed", "refusals": [], "operations": []}
        refuse("PARTIAL_INSTALL", "Laputa partitions exist with unexpected sizes; manual recovery required")
        return {"status": "refused", "refusals": refusals, "operations": []}

    if shrink_sectors > free_sectors:
        refuse("INSUFFICIENT_FREE_SPACE",
               f"shrink of {shrink_sectors} sectors exceeds APFS free space of {free_sectors} sectors")
    needed = root_sectors + state_sectors + esp_sectors
    if shrink_sectors < needed:
        refuse("INSUFFICIENT_SHRINK",
               f"shrink of {shrink_sectors} sectors cannot hold layout of {needed} sectors")

    esp = find_esp(info)
    if esp_sectors > 0 and esp is not None:
        refuse("ESP_EXISTS", "request asks for a new ESP but one already exists")

    freed_first = container["last_lba"] - shrink_sectors + 1
    freed_last = container["last_lba"]
    for e in info["entries"]:
        if e["index"] == container["index"]:
            continue
        if overlaps(freed_first, freed_last, e["first_lba"], e["last_lba"]):
            if "recovery" in e["name"].lower():
                refuse("PROTECTED_PARTITION",
                       f"freed region overlaps protected partition {e['name']!r}")
            else:
                refuse("OVERLAP",
                       f"freed region overlaps partition {e['name']!r} "
                       f"({e['first_lba']}..{e['last_lba']})")

    if refusals:
        return {"status": "refused", "refusals": refusals, "operations": []}

    operations = [{
        "op": "shrink-apfs",
        "partition_index": container["index"],
        "name": container["name"],
        "from_last_lba": container["last_lba"],
        "to_last_lba": freed_first - 1,
    }]
    cursor = freed_first
    if esp_sectors > 0:
        operations.append({
            "op": "create-partition",
            "name": esp_name,
            "type_guid": ESP_GUID,
            "unique_guid": derived_guid(info["disk_guid"], esp_name),
            "first_lba": cursor,
            "last_lba": cursor + esp_sectors - 1,
        })
        cursor += esp_sectors
    operations.append({
        "op": "create-partition",
        "name": root_name,
        "type_guid": LINUX_FS_GUID,
        "unique_guid": derived_guid(info["disk_guid"], root_name),
        "first_lba": cursor,
        "last_lba": cursor + root_sectors - 1,
    })
    cursor += root_sectors
    operations.append({
        "op": "create-partition",
        "name": state_name,
        "type_guid": LINUX_FS_GUID,
        "unique_guid": derived_guid(info["disk_guid"], state_name),
        "first_lba": cursor,
        "last_lba": cursor + state_sectors - 1,
    })
    return {"status": "planned", "refusals": [], "operations": operations}


def snapshot_regions(info):
    header_off = SECTOR
    entries_off = info["entries_lba"] * SECTOR
    entries_size = info["entry_count"] * info["entry_size"]
    backup_entries_off = (info["backup_lba"] - (entries_size // SECTOR) - 1) * SECTOR
    backup_header_off = info["backup_lba"] * SECTOR
    return [
        (header_off, SECTOR),
        (entries_off, entries_size),
        (backup_entries_off, entries_size),
        (backup_header_off, SECTOR),
    ]


def write_snapshot(path, snapshot_path, regions):
    with open(path, "rb") as f, open(snapshot_path, "wb") as out:
        for offset, size in regions:
            out.write(struct.pack("<QQ", offset, size))
            out.write(read_exact(f, offset, size))


def restore_snapshot(path, snapshot_path):
    regions = []
    with open(snapshot_path, "rb") as f:
        raw = f.read()
    pos = 0
    while pos < len(raw):
        offset, size = struct.unpack_from("<QQ", raw, pos)
        pos += 16
        regions.append((offset, raw[pos:pos + size]))
        pos += size
    with open(path, "r+b") as f:
        for offset, data in regions:
            f.seek(offset)
            f.write(data)


def require_fixture_file(path):
    mode = os.stat(path).st_mode
    if stat.S_ISBLK(mode):
        raise Refusal("BLOCK_DEVICE_REFUSED", f"refusing to modify block device {path}")
    if not stat.S_ISREG(mode):
        raise Refusal("BLOCK_DEVICE_REFUSED", f"refusing to modify non-regular file {path}")


def build_header(my_lba, alt_lba, first_usable, last_usable, disk_guid, entries_lba, entries_crc):
    header = bytearray(SECTOR)
    header[0:8] = GPT_SIGNATURE
    struct.pack_into("<I", header, 12, HEADER_SIZE)
    struct.pack_into("<Q", header, 24, my_lba)
    struct.pack_into("<Q", header, 32, alt_lba)
    struct.pack_into("<Q", header, 40, first_usable)
    struct.pack_into("<Q", header, 48, last_usable)
    header[56:72] = guid_bytes(disk_guid)
    struct.pack_into("<Q", header, 72, entries_lba)
    struct.pack_into("<I", header, 80, ENTRY_COUNT)
    struct.pack_into("<I", header, 84, ENTRY_SIZE)
    struct.pack_into("<I", header, 88, entries_crc)
    crc_data = bytearray(header[:HEADER_SIZE])
    struct.pack_into("<I", crc_data, 16, 0)
    struct.pack_into("<I", header, 16, zlib.crc32(bytes(crc_data)) & 0xFFFFFFFF)
    return bytes(header)


def apply_plan(path, plan, snapshot_path):
    require_fixture_file(path)
    if plan.get("status") != "planned":
        raise Refusal("NOT_PLANNED", f"cannot apply plan with status {plan.get('status')!r}")
    info = parse_gpt(path)
    regions = snapshot_regions(info)
    write_snapshot(path, snapshot_path, regions)
    entries_raw = bytearray(ENTRY_COUNT * ENTRY_SIZE)
    for e in info["entries"]:
        raw = bytearray(ENTRY_SIZE)
        raw[0:16] = guid_bytes(e["type_guid"])
        raw[16:32] = guid_bytes(e["unique_guid"])
        struct.pack_into("<QQ", raw, 32, e["first_lba"], e["last_lba"])
        struct.pack_into("<Q", raw, 48, e["attributes"])
        name_bytes = e["name"].encode("utf-16-le")
        raw[56:56 + len(name_bytes)] = name_bytes
        entries_raw[e["index"] * ENTRY_SIZE:(e["index"] + 1) * ENTRY_SIZE] = raw
    free_slots = [i for i in range(ENTRY_COUNT)
                  if entries_raw[i * ENTRY_SIZE:(i + 1) * ENTRY_SIZE] == b"\x00" * ENTRY_SIZE]
    for op in plan["operations"]:
        if op["op"] == "shrink-apfs":
            i = op["partition_index"]
            base = i * ENTRY_SIZE
            struct.pack_into("<Q", entries_raw, base + 40, op["to_last_lba"])
        elif op["op"] == "create-partition":
            i = free_slots.pop(0)
            base = i * ENTRY_SIZE
            raw = bytearray(ENTRY_SIZE)
            raw[0:16] = guid_bytes(op["type_guid"])
            raw[16:32] = guid_bytes(op["unique_guid"])
            struct.pack_into("<QQ", raw, 32, op["first_lba"], op["last_lba"])
            name_bytes = op["name"].encode("utf-16-le")
            raw[56:56 + len(name_bytes)] = name_bytes
            entries_raw[base:base + ENTRY_SIZE] = raw
    entries_crc = zlib.crc32(bytes(entries_raw)) & 0xFFFFFFFF
    total_sectors = info["size_bytes"] // SECTOR
    entries_sectors = (ENTRY_COUNT * ENTRY_SIZE) // SECTOR
    first_usable = info["entries_lba"] + entries_sectors
    last_usable = total_sectors - entries_sectors - 2
    primary = build_header(1, total_sectors - 1, first_usable, last_usable,
                           info["disk_guid"], info["entries_lba"], entries_crc)
    backup_entries_lba = total_sectors - 1 - entries_sectors
    backup = build_header(total_sectors - 1, 1, first_usable, last_usable,
                          info["disk_guid"], backup_entries_lba, entries_crc)
    with open(path, "r+b") as f:
        f.seek(SECTOR)
        f.write(primary)
        f.seek(info["entries_lba"] * SECTOR)
        f.write(bytes(entries_raw))
        f.seek(backup_entries_lba * SECTOR)
        f.write(bytes(entries_raw))
        f.seek((total_sectors - 1) * SECTOR)
        f.write(backup)


def main(argv):
    if len(argv) < 2:
        print("usage: plan.py plan|apply|rollback ...", file=sys.stderr)
        return 1
    command = argv[1]
    opts = {}
    i = 2
    while i < len(argv):
        if argv[i].startswith("--") and i + 1 < len(argv):
            opts[argv[i][2:]] = argv[i + 1]
            i += 2
        else:
            i += 1
    try:
        if command == "plan":
            info = parse_gpt(opts["disk"])
            with open(opts["request"]) as f:
                request = json.load(f)
            try:
                plan = plan_install(info, request)
            except Refusal as exc:
                plan = {"status": "refused",
                        "refusals": [{"code": exc.code, "message": exc.message}],
                        "operations": []}
            text = json.dumps(plan, indent=2) + "\n"
            if "out" in opts:
                with open(opts["out"], "w") as f:
                    f.write(text)
            print(text, end="")
            return 0 if plan["status"] in ("planned", "already-installed") else 2
        if command == "apply":
            with open(opts["plan"]) as f:
                plan = json.load(f)
            apply_plan(opts["disk"], plan, opts["snapshot"])
            print("applied")
            return 0
        if command == "rollback":
            require_fixture_file(opts["disk"])
            restore_snapshot(opts["disk"], opts["snapshot"])
            print("rolled back")
            return 0
        print(f"unknown command {command!r}", file=sys.stderr)
        return 1
    except Refusal as exc:
        print(f"refusal {exc.code}: {exc.message}", file=sys.stderr)
        return 2
    except (KeyError, OSError, ValueError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
