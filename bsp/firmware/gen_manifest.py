import hashlib
import json
import os
import subprocess
import sys
import tempfile
import urllib.request

CATALOG_COMMIT = "85294849462e9522a7dc111ab17acd54426422e5"
CATALOG_BASE = (
    "https://raw.githubusercontent.com/aurora-silicon/aurora-distributions/"
    + CATALOG_COMMIT
    + "/site/installer/Profiles/arch-gnome"
)
PUBKEY_URL = (
    "https://raw.githubusercontent.com/aurora-silicon/aurora-distributions/"
    + CATALOG_COMMIT
    + "/keys/catalog.ed25519.pub"
)
DER_PREFIX = bytes.fromhex("302a300506032b6570032100")
DEVICES = {
    "apple,j274": ("j274", "t8103-j274"),
    "apple,j313": ("j313", "t8103-j313"),
}
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def fetch(url):
    with urllib.request.urlopen(url, timeout=60) as response:
        return response.read()


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def verify_signature(catalog_bytes, sig_bytes, pubkey_raw):
    try:
        with tempfile.TemporaryDirectory() as tmp:
            der_path = os.path.join(tmp, "pub.der")
            cat_path = os.path.join(tmp, "catalog.json")
            sig_path = os.path.join(tmp, "catalog.sig")
            with open(der_path, "wb") as f:
                f.write(DER_PREFIX + pubkey_raw)
            with open(cat_path, "wb") as f:
                f.write(catalog_bytes)
            with open(sig_path, "wb") as f:
                f.write(sig_bytes)
            result = subprocess.run(
                ["openssl", "pkeyutl", "-verify", "-pubin", "-inkey", der_path,
                 "-keyform", "DER", "-rawin", "-in", cat_path, "-sigfile", sig_path],
                capture_output=True, text=True, timeout=30)
            return result.returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def artifact_entry(label, path):
    if path and os.path.isfile(path):
        return {
            "label": label,
            "path": os.path.relpath(path, ROOT),
            "size_bytes": os.path.getsize(path),
            "sha256": sha256_file(path),
            "present": True,
        }
    return {"label": label, "path": path, "present": False}


def bsp_artifacts(board_key, dtb_stem):
    work = os.path.join(ROOT, ".work", "tmp", "m1")
    kernel_tree = os.path.join(ROOT, ".work", "src", "bsp")
    kernel_dirs = [d for d in os.listdir(kernel_tree) if d.startswith("linux-")] if os.path.isdir(kernel_tree) else []
    kernel_dtb = ""
    kernel_image = ""
    for d in kernel_dirs:
        kernel_dtb = os.path.join(kernel_tree, d, "arch/arm64/boot/dts/apple", dtb_stem + ".dtb")
        kernel_image = os.path.join(kernel_tree, d, "arch/arm64/boot/Image")
    uboot_dirs = [d for d in os.listdir(kernel_tree) if d.startswith("u-boot-")] if os.path.isdir(kernel_tree) else []
    uboot_bin = ""
    for d in uboot_dirs:
        uboot_bin = os.path.join(kernel_tree, d, "u-boot.bin")
    artifacts = []
    for variant in ("dev", "stage1", "stage2"):
        for name in ("aura.macho", "aura.bin", "aura-boot.macho"):
            artifacts.append(artifact_entry(
                f"aura-{variant}-{name}",
                os.path.join(work, "aura-out", variant, name)))
    artifacts.append(artifact_entry("u-boot-apple_m1", uboot_bin))
    artifacts.append(artifact_entry(f"kernel-{dtb_stem}-dtb", kernel_dtb))
    artifacts.append(artifact_entry("kernel-image", kernel_image))
    return artifacts


def main():
    catalog_bytes = fetch(CATALOG_BASE + "/catalog.json")
    sig_bytes = fetch(CATALOG_BASE + "/catalog.json.sig")
    pubkey_raw = fetch(PUBKEY_URL)
    verified = verify_signature(catalog_bytes, sig_bytes, pubkey_raw)
    catalog = json.loads(catalog_bytes.decode("utf-8"))
    models = {m["deviceIdentifier"]: m for m in catalog.get("models", [])}
    written = []
    for device_id, (board_key, dtb_stem) in sorted(DEVICES.items()):
        model = models.get(device_id)
        if model is None:
            print(f"missing model {device_id} in catalog", file=sys.stderr)
            return 1
        payload = model.get("payloadArtifact", {})
        manifest = {
            "schema": 1,
            "device_identifier": device_id,
            "board": board_key,
            "device_tree": dtb_stem,
            "catalog": {
                "repository": "aurora-silicon/aurora-distributions",
                "commit": CATALOG_COMMIT,
                "profile": "arch-gnome",
                "channel": catalog.get("channel"),
                "sequence": catalog.get("sequence"),
                "issued_at": catalog.get("issuedAt"),
                "catalog_sha256": sha256_bytes(catalog_bytes),
                "signature_verified": verified,
                "signature_sha256": sha256_bytes(sig_bytes),
            },
            "model": {
                "status": model.get("status"),
                "payload_digest": model.get("payloadDigest"),
                "metadata_digest": model.get("metadataDigest"),
                "asahi_installer_tag": model.get("asahiInstallerTag"),
                "payload_artifact": {
                    "source_url": payload.get("sourceURL"),
                    "file_name": payload.get("fileName"),
                    "size_bytes": payload.get("sizeBytes"),
                    "downloaded": False,
                },
            },
            "bsp_artifacts": bsp_artifacts(board_key, dtb_stem),
            "notes": "Catalog payloads are referenced by digest and not mirrored; "
                     "Apple firmware blobs are fetched by the installer at install time.",
        }
        out_dir = os.path.join(ROOT, "devices", board_key)
        os.makedirs(out_dir, exist_ok=True)
        out_path = os.path.join(out_dir, "firmware-manifest.json")
        with open(out_path, "w") as f:
            f.write(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
        written.append(out_path)
        print(f"wrote {out_path} signature_verified={verified}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
