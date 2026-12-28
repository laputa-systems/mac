#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
PY=${PYTHON:-python3}
JOBS=${JOBS:-16}
SRC_ROOT=${SRC_ROOT:-"$ROOT/.work/src/bsp"}
ARTIFACTS=${ARTIFACTS:-"$ROOT/.work/tmp/artifacts"}
OUT=${OUT:-"$ROOT/.work/tmp/m2-bsp/kernel"}
FULL_KERNEL=${BSP_FULL_KERNEL:-0}
KERNEL_RUST=${BSP_KERNEL_RUST:-0}

COMMIT=$("$PY" "$ROOT/bsp/lock_entry.py" kernel-aurora commit)
EXPECTED=$("$PY" "$ROOT/bsp/lock_entry.py" kernel-aurora source_sha256)
ARCHIVE_URL=$("$PY" "$ROOT/bsp/lock_entry.py" kernel-aurora source_url)
DIST_URL=$("$PY" "$ROOT/bsp/lock_entry.py" kernel-aurora "artifact:0:url")
DIST_EXPECTED=$("$PY" "$ROOT/bsp/lock_entry.py" kernel-aurora "artifact:0:sha256")
TARBALL="$ARTIFACTS/kernel.tar.gz"
DIST_TARBALL="$ARTIFACTS/kernel-dist.tar.xz"
SRCDIR="$SRC_ROOT/linux-$COMMIT"

mkdir -p "$ARTIFACTS" "$SRC_ROOT" "$OUT"
if [ ! -f "$TARBALL" ]; then
    curl -fsSL "$ARCHIVE_URL" -o "$TARBALL"
fi
ACTUAL=$("$PY" "$ROOT/bsp/sha256.py" "$TARBALL")
if [ "$ACTUAL" != "$EXPECTED" ]; then
    echo "kernel tarball sha256 mismatch: $ACTUAL != $EXPECTED" >&2
    exit 1
fi
if [ ! -f "$DIST_TARBALL" ]; then
    curl -fsSL "$DIST_URL" -o "$DIST_TARBALL"
fi
DIST_ACTUAL=$("$PY" "$ROOT/bsp/sha256.py" "$DIST_TARBALL")
if [ "$DIST_ACTUAL" != "$DIST_EXPECTED" ]; then
    echo "kernel-dist tarball sha256 mismatch: $DIST_ACTUAL != $DIST_EXPECTED" >&2
    exit 1
fi
if [ ! -d "$SRCDIR" ]; then
    tar xzf "$TARBALL" -C "$SRC_ROOT"
fi

CONFIG_TMP=$(mktemp -d)
trap 'rm -rf "$CONFIG_TMP"' EXIT INT TERM
tar xJf "$DIST_TARBALL" -C "$CONFIG_TMP"
DIST_DIR=$(find "$CONFIG_TMP" -maxdepth 1 -type d -name 'kernel-dist-*' | head -n 1)
cp "$DIST_DIR/config" "$SRCDIR/.config"

if [ "$KERNEL_RUST" = "1" ]; then
    command -v bindgen >/dev/null 2>&1 || { echo "BINDGEN required for BSP_KERNEL_RUST=1" >&2; exit 1; }
    if [ -z "${LIBCLANG_PATH:-}" ]; then
        echo "LIBCLANG_PATH required for BSP_KERNEL_RUST=1" >&2
        exit 1
    fi
else
    echo "kernel build deviation: CONFIG_RUST=n (host bindgen/libclang matrix does not satisfy this kernel; see docs/m1-m2.md)"
    "$SRCDIR/scripts/config" --file "$SRCDIR/.config" --disable CONFIG_RUST
fi

make -C "$SRCDIR" ARCH=arm64 LLVM=1 olddefconfig
make -C "$SRCDIR" ARCH=arm64 LLVM=1 -j"$JOBS" dtbs
mkdir -p "$OUT/dtb/apple"
cp "$SRCDIR"/arch/arm64/boot/dts/apple/*.dtb "$OUT/dtb/apple/"

if [ "$FULL_KERNEL" = "1" ]; then
    make -C "$SRCDIR" ARCH=arm64 LLVM=1 -j"$JOBS"
    cp "$SRCDIR/arch/arm64/boot/Image" "$OUT/Image"
fi
echo "kernel build complete: $OUT"
