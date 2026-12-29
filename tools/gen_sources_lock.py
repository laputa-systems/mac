import argparse
import hashlib
import json
from pathlib import Path
import tempfile
import urllib.request
import zipfile

MANIFEST_URL = "https://raw.githubusercontent.com/aurora-silicon/alarm-aurora/e751ec18f64279985fdf6bbfc733e8939172fffb/sources.json"
MANIFEST_COMMIT = "e751ec18f64279985fdf6bbfc733e8939172fffb"
MANIFEST_SHA256 = "15bdb28cb2a2817904f959456452cd46480b5803253a527ab58ae2ab98a35c4a"
MANIFEST_REPO = "https://github.com/aurora-silicon/alarm-aurora"

CORE_ENTRIES = ["kernel-aurora", "aura", "uboot-aurora", "mesa-aurora"]

EXTRA_SOURCES = [
    {
        "name": "qemu-sptm",
        "repository": "https://github.com/jprx/qemu-sptm",
        "commit": "bad6336fb24211f8c4e8e946c259bd5b12417340",
        "license": "GPL-2.0-or-later",
        "role": "emulator-donor (darwin machine)",
    },
    {
        "name": "darwin-vm",
        "repository": "https://github.com/jprx/darwin-vm",
        "commit": "edfc19433da8d04d5927a7b1932acce4034f307c",
        "license": "MIT",
        "role": "emulator-donor (boot/ADT tooling); submodule pin qemu-sptm at bad6336 (repo HEAD)",
    },
    {
        "name": "m1n1",
        "repository": "https://github.com/AsahiLinux/m1n1",
        "commit": "90426ccbd32c8b1b734a3f51fb1acb5187c971f1",
        "license": "MIT",
        "role": "proxy/trace oracle protocol donor",
    },
    {
        "name": "laputa-canonical",
        "repository": "https://github.com/laputa-systems/laputa",
        "commit": "4b677fcc8f7b46bff1154c05e0dfeb554f1c2cdc",
        "license": "MIT",
        "role": "canonical OS reference (roadmap discovery pin; re-verify against HEAD at M1)",
    },
]


def verify_url(url: str, expected: str, members: dict[str, str]) -> str:
    h = hashlib.sha256()
    req = urllib.request.Request(url, headers={"User-Agent": "mac-sources-lock/1"})
    with urllib.request.urlopen(req, timeout=600) as r, tempfile.TemporaryFile() as archive:
        while True:
            chunk = r.read(1 << 20)
            if not chunk:
                break
            h.update(chunk)
            if members:
                archive.write(chunk)
        if h.hexdigest() != expected:
            raise ValueError(f"{url}: expected {expected}, got {h.hexdigest()}")
        if members:
            with zipfile.ZipFile(archive) as release:
                for name, digest in members.items():
                    if release.namelist().count(name) != 1:
                        raise ValueError(f"{url}: expected one {name}")
                    with release.open(name) as stream:
                        if hashlib.file_digest(stream, "sha256").hexdigest() != digest:
                            raise ValueError(f"{url}: wrong digest for {name}")
    return h.hexdigest()


def main():
    parser = argparse.ArgumentParser(
        description="Regenerate the Aurora source lock or verify a cached release member.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""Examples:
  %(prog)s --verify-core --manifest sources.json --out candidate.lock
  %(prog)s --check-archive stage1.zip "$ZIP_SHA256" aura.bin "$BIN_SHA256"
""",
    )
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--verify-core", action="store_true", help="download and verify core sources and artifacts")
    mode.add_argument("--check-archive", nargs=4, metavar=("FILE", "SHA256", "MEMBER", "MEMBER_SHA256"),
                      help="verify one local ZIP and member without writing a lock")
    parser.add_argument("--manifest", type=Path, help="read a local copy of the pinned Aurora manifest")
    parser.add_argument("--out", type=Path, help="write generated JSON here (default: sources.lock)")
    args = parser.parse_args()
    if args.check_archive:
        if args.manifest or args.out:
            parser.error("--check-archive does not generate a lock")
        path, digest, name, member_digest = args.check_archive
        verify_url(Path(path).resolve().as_uri(), digest, {name: member_digest})
        return
    lock_path = Path(__file__).resolve().parents[1] / "sources.lock"
    reviewed = {entry["name"]: entry for entry in json.loads(lock_path.read_bytes())["entries"]}
    if args.manifest:
        manifest_bytes = args.manifest.read_bytes()
    else:
        with urllib.request.urlopen(MANIFEST_URL, timeout=120) as response:
            manifest_bytes = response.read()
    manifest_sha = hashlib.sha256(manifest_bytes).hexdigest()
    if manifest_sha != MANIFEST_SHA256:
        raise ValueError("Aurora manifest digest mismatch")
    manifest = json.loads(manifest_bytes)

    entries = []
    for name, item in manifest.items():
        if reviewed[name]["commit"] != item["commit"] or reviewed[name]["repository"] != item["repository"]:
            raise ValueError(f"{name}: review the license for the new source")
        entry = {
            "name": name,
            "repository": item["repository"],
            "commit": item["commit"],
            "version": item.get("version"),
            "source_url": item["source_url"],
            "source_sha256": item["sha256"],
            "source_verified": False,
            "license": reviewed[name]["license"],
            "role": "aurora-matched-set",
            "core_bsp": name in CORE_ENTRIES,
        }
        extras = []
        if item.get("payload_url"):
            extras.append(
                {
                    "name": "payload",
                    "url": item["payload_url"],
                    "sha256": item["payload_sha256"],
                    "verified": False,
                }
            )
        for extra_name, extra in (item.get("extra_sources") or {}).items():
            if "sha256" in extra:
                extras.append(
                    {
                        "name": extra_name,
                        "url": extra["source_url"],
                        "sha256": extra["sha256"],
                        "verified": False,
                    }
                )
            for fname, finfo in (extra.get("files") or {}).items():
                extras.append(
                    {
                        "name": f"{extra_name}:{fname}",
                        "member": finfo["member"],
                        "sha256": finfo["sha256"],
                        "verified": False,
                    }
                )
        if extras:
            entry["artifacts"] = extras
        entries.append(entry)

    for extra in EXTRA_SOURCES:
        repo = extra["repository"].removeprefix("https://github.com/")
        url = f"https://codeload.github.com/{repo}/tar.gz/{extra['commit']}"
        entries.append(
            {
                "name": extra["name"],
                "repository": extra["repository"],
                "commit": extra["commit"],
                "source_url": url,
                "source_sha256": reviewed[extra["name"]]["source_sha256"],
                "source_verified": False,
                "license": extra["license"],
                "role": extra["role"],
                "core_bsp": True,
            }
        )

    if args.verify_core:
        for entry in entries:
            if not entry["core_bsp"]:
                continue
            print(f"verify {entry['name']} source...", flush=True)
            verify_url(entry["source_url"], entry["source_sha256"], {})
            entry["source_verified"] = True
            for art in entry.get("artifacts", []):
                if "url" not in art:
                    continue
                print(f"verify {entry['name']} artifact {art['name']}...", flush=True)
                members = [member for member in entry["artifacts"]
                           if "member" in member and member["name"].startswith(art["name"] + ":")]
                verify_url(art["url"], art["sha256"], {m["member"]: m["sha256"] for m in members})
                art["verified"] = True
                for member in members:
                    member["verified"] = True

    lock = {
        "schema": 1,
        "generated_from": {
            "manifest_repository": MANIFEST_REPO,
            "manifest_commit": MANIFEST_COMMIT,
            "manifest_path": "sources.json",
            "manifest_sha256": manifest_sha,
            "core_bsp_entries": CORE_ENTRIES,
            "note": "Coherent Aurora set per alarm-aurora sources.json at manifest_commit. Core BSP entries hash-verified by gen_sources_lock.py --verify-core; remaining entries carry manifest sha256 with source_verified=false until verified.",
        },
        "entries": entries,
    }
    out_path = args.out or Path("sources.lock")
    with open(out_path, "w") as f:
        f.write(json.dumps(lock, indent=2) + "\n")
    print(f"wrote {out_path}: {len(entries)} entries, manifest sha256 {manifest_sha}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, zipfile.BadZipFile) as error:
        raise SystemExit(f"source verification failed: {error}") from None
