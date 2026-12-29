#!/bin/sh
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
PY=${PYTHON:-python3}
JOBS=${JOBS:-16}
SRC_ROOT=${SRC_ROOT:-"$ROOT/.work/src/bsp"}
ARTIFACTS=${ARTIFACTS:-"$ROOT/.work/tmp/artifacts"}
OUT=${OUT:-"$ROOT/.work/tmp/m2-bsp/kernel"}
FULL_KERNEL=${BSP_FULL_KERNEL:-0}
VERIFY="$ROOT/bsp/kernel/verify.xsh"
XSH=${XSH:-xsh}
if [ "${BSP_KERNEL_RUST-1}" != 1 ]; then
    echo "Aurora requires CONFIG_RUST=y for AGX" >&2
    exit 1
fi
case "$FULL_KERNEL" in
    0|1) ;;
    *) echo "BSP_FULL_KERNEL must be 0 or 1" >&2; exit 1 ;;
esac

COMMIT=$("$PY" "$ROOT/bsp/lock_entry.py" kernel-aurora commit)
EXPECTED=$("$PY" "$ROOT/bsp/lock_entry.py" kernel-aurora source_sha256)
ARCHIVE_URL=$("$PY" "$ROOT/bsp/lock_entry.py" kernel-aurora source_url)
DIST_URL=$("$PY" "$ROOT/bsp/lock_entry.py" kernel-aurora "artifact:0:url")
DIST_EXPECTED=$("$PY" "$ROOT/bsp/lock_entry.py" kernel-aurora "artifact:0:sha256")
TARBALL="$ARTIFACTS/kernel.tar.gz"
DIST_TARBALL="$ARTIFACTS/kernel-dist.tar.xz"
SRCDIR="$SRC_ROOT/linux-$COMMIT"

mkdir -p "$ARTIFACTS" "$SRC_ROOT" "$OUT"
WORK=$(mktemp -d "$OUT/.build.XXXXXXXX")
trap 'rm -rf "$WORK"' EXIT
interrupt() {
    trap - INT TERM EXIT
    rm -rf "$WORK"
    printf 'kernel build interrupted, rerun to resume\n' >&2
    kill -s "$1" "$$"
}
trap 'interrupt INT' INT
trap 'interrupt TERM' TERM
WORK=$(realpath "$WORK")

fetch_verified() {
    archive=$1
    url=$2
    expected=$3
    candidate=$archive
    if [ ! -f "$archive" ]; then
        candidate="$WORK/download"
        curl --max-time 600 -fsSL "$url" -o "$candidate"
    fi
    actual=$("$PY" "$ROOT/bsp/sha256.py" "$candidate")
    if [ "$actual" != "$expected" ]; then
        echo "$archive sha256 mismatch: $actual != $expected" >&2
        exit 1
    fi
    if [ "$candidate" != "$archive" ]; then
        mv "$candidate" "$archive"
    fi
}

fetch_verified "$TARBALL" "$ARCHIVE_URL" "$EXPECTED"
fetch_verified "$DIST_TARBALL" "$DIST_URL" "$DIST_EXPECTED"
if [ ! -d "$SRCDIR" ]; then
    tar xzf "$TARBALL" -C "$WORK"
    mv "$WORK/linux-$COMMIT" "$SRCDIR"
fi
RELEASE=7.4.0-aurora26
DIST=kernel-dist-$RELEASE
MODULES=lib/modules/$RELEASE
tar xJf "$DIST_TARBALL" -C "$WORK" "$DIST/config" "$DIST/dtb/apple" "$DIST/$MODULES/modules.order" "$DIST/toolchain" "$DIST/apfs.commit"

kernel_make() {
    make -C "$SRCDIR" ARCH=arm64 LLVM=1 LOCALVERSION="-${RELEASE#*-}" BINDGEN=bindgen "$@"
}

cp "$WORK/$DIST/config" "$SRCDIR/.config"
if [ "$FULL_KERNEL" = "1" ]; then
    kernel_make rustavailable olddefconfig
    APFS_EXPECTED=$("$XSH" "$VERIFY" -- "$SRCDIR" "$WORK/$DIST" "$WORK" "$RELEASE")
    cat "$WORK/toolchain"
else
    echo "DTB-only build. Kernel configuration and modules are unqualified."
    kernel_make olddefconfig
fi
kernel_make -j"$JOBS" dtbs
mkdir -p "$OUT/dtb/apple"
for board in t8103-j274 t8103-j313; do
    cmp "$WORK/$DIST/dtb/apple/$board.dtb" "$SRCDIR/arch/arm64/boot/dts/apple/$board.dtb"
done
cp "$SRCDIR"/arch/arm64/boot/dts/apple/*.dtb "$OUT/dtb/apple/"

if [ "$FULL_KERNEL" = "1" ]; then
    APFS_COMMIT=$(cat "$WORK/$DIST/apfs.commit")
    APFS_ARCHIVE="$ARTIFACTS/apfs-$APFS_COMMIT.tar.gz"
    fetch_verified "$APFS_ARCHIVE" "https://codeload.github.com/aurora-silicon/apfs/tar.gz/$APFS_COMMIT" "$APFS_EXPECTED"
    tar xzf "$APFS_ARCHIVE" -C "$WORK"
    APFS="$WORK/apfs-$APFS_COMMIT/kmod"
    kernel_make -j"$JOBS" Image modules
    KDIR=$(realpath "$SRCDIR")
    CARGO_BUILD_JOBS="$JOBS" make -C "$APFS" ARCH=arm64 LLVM=1 LOCALVERSION="-${RELEASE#*-}" KDIR="$KDIR" -j"$JOBS" modules
    kernel_make -j"$JOBS" modules_install INSTALL_MOD_PATH="$WORK/stage" INSTALL_MOD_STRIP=1 DEPMOD=true
    kernel_make M="$APFS" modules_install INSTALL_MOD_PATH="$WORK/stage" INSTALL_MOD_DIR=extra INSTALL_MOD_STRIP=1 DEPMOD=true
    printf 'extra/apfs.ko\n' >> "$WORK/stage/$MODULES/modules.order"
    depmod -ae -F "$SRCDIR/System.map" -b "$WORK/stage" "$RELEASE"
    "$XSH" "$VERIFY" -- "$SRCDIR" "$WORK/$DIST" "$WORK/stage" "$RELEASE" --installed > "$WORK/modules.sha256"
    rm "$WORK/stage/$MODULES/build"
    tar cf "$WORK/modules.tar" -C "$WORK/stage" lib
    mv "$WORK/modules.tar" "$OUT/modules.tar"
    cp "$SRCDIR/certs/signing_key.x509" "$OUT/module-signing-cert.der"
    cp "$SRCDIR/.config" "$OUT/config"
    cp "$WORK/toolchain" "$OUT/toolchain"
    cp "$WORK/modules.sha256" "$OUT/modules.sha256"
    cp "$SRCDIR/arch/arm64/boot/Image" "$WORK/Image"
    mv "$WORK/Image" "$OUT/Image"
fi
echo "kernel build complete: $OUT"
