#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
PY=${PYTHON:-python3}
JOBS=${JOBS:-16}
SRC_ROOT=${SRC_ROOT:-"$ROOT/.work/src/bsp"}
ARTIFACTS=${ARTIFACTS:-"$ROOT/.work/tmp/artifacts"}
OUT=${OUT:-"$ROOT/.work/tmp/m2-bsp/aura"}

COMMIT=$("$PY" "$ROOT/bsp/lock_entry.py" aura commit)
EXPECTED=$("$PY" "$ROOT/bsp/lock_entry.py" aura source_sha256)
ARCHIVE_URL=$("$PY" "$ROOT/bsp/lock_entry.py" aura source_url)
TARBALL="$ARTIFACTS/aura.tar.gz"
SRCDIR="$SRC_ROOT/aura-$COMMIT"

mkdir -p "$ARTIFACTS" "$SRC_ROOT" "$OUT"
if [ ! -f "$TARBALL" ]; then
    curl -fsSL "$ARCHIVE_URL" -o "$TARBALL"
fi
ACTUAL=$("$PY" "$ROOT/bsp/sha256.py" "$TARBALL")
if [ "$ACTUAL" != "$EXPECTED" ]; then
    echo "aura tarball sha256 mismatch: $ACTUAL != $EXPECTED" >&2
    exit 1
fi
if [ ! -d "$SRCDIR" ]; then
    tar xzf "$TARBALL" -C "$SRC_ROOT"
fi

for variant in dev stage1 stage2; do
    case "$variant" in
        dev) flags="" ;;
        stage1) flags="RELEASE=1 CHAINLOADING=1" ;;
        stage2) flags="RELEASE=1 CHAINLOADING=1 ESP_STAGE2=1" ;;
    esac
    echo "aura build variant=$variant flags=$flags"
    # shellcheck disable=SC2086
    make -C "$SRCDIR" -j"$JOBS" USE_CLANG=1 ARCH=aarch64-linux-gnu- $flags
    mkdir -p "$OUT/$variant"
    cp "$SRCDIR/build/aura.macho" "$SRCDIR/build/aura.bin" "$SRCDIR/build/aura-boot.macho" "$OUT/$variant/"
done
echo "aura build complete: $OUT"
