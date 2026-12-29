#!/bin/sh
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
kache --version
PY=${PYTHON:-python3}
JOBS=${JOBS:-16}
SRC_ROOT=${SRC_ROOT:-"$ROOT/.work/src/bsp"}
ARTIFACTS=${ARTIFACTS:-"$ROOT/.work/tmp/artifacts"}
OUT=${OUT:-"$ROOT/.work/tmp/m2-bsp/u-boot"}
XCHAIN=${XCHAIN:-"$ROOT/.work/tmp/m2-bsp/xchain"}

COMMIT=$("$PY" "$ROOT/bsp/lock_entry.py" uboot-aurora commit)
EXPECTED=$("$PY" "$ROOT/bsp/lock_entry.py" uboot-aurora source_sha256)
ARCHIVE_URL=$("$PY" "$ROOT/bsp/lock_entry.py" uboot-aurora source_url)
TARBALL="$ARTIFACTS/uboot.tar.gz"
SRCDIR="$SRC_ROOT/u-boot-$COMMIT"

mkdir -p "$ARTIFACTS" "$SRC_ROOT" "$OUT" "$XCHAIN"
if [ ! -f "$TARBALL" ]; then
    curl -fsSL "$ARCHIVE_URL" -o "$TARBALL"
fi
ACTUAL=$("$PY" "$ROOT/bsp/sha256.py" "$TARBALL")
if [ "$ACTUAL" != "$EXPECTED" ]; then
    echo "u-boot tarball sha256 mismatch: $ACTUAL != $EXPECTED" >&2
    exit 1
fi
if [ ! -d "$SRCDIR" ]; then
    tar xzf "$TARBALL" -C "$SRC_ROOT"
fi

printf '#!/bin/sh\nexec kache clang --target=aarch64-linux-gnu "$@"\n' > "$XCHAIN/aarch64-linux-gnu-gcc"
ln -sf aarch64-linux-gnu-gcc "$XCHAIN/aarch64-linux-gnu-cc"
printf '#!/bin/sh\nexec clang --target=aarch64-linux-gnu -c "$@"\n' > "$XCHAIN/aarch64-linux-gnu-as"
chmod +x "$XCHAIN/aarch64-linux-gnu-gcc" "$XCHAIN/aarch64-linux-gnu-cc" "$XCHAIN/aarch64-linux-gnu-as"
find_llvm_tool() {
    if command -v "llvm-$1" >/dev/null 2>&1; then
        command -v "llvm-$1"
    elif [ -e "/usr/bin/llvm-$1" ]; then
        echo "/usr/bin/llvm-$1"
    elif [ -e "/opt/homebrew/opt/llvm/bin/llvm-$1" ]; then
        echo "/opt/homebrew/opt/llvm/bin/llvm-$1"
    elif [ -e "/usr/local/opt/llvm/bin/llvm-$1" ]; then
        echo "/usr/local/opt/llvm/bin/llvm-$1"
    else
        return 1
    fi
}
for tool in ar objcopy objdump nm ranlib strip readelf; do
    if found=$(find_llvm_tool "$tool"); then
        ln -sf "$found" "$XCHAIN/aarch64-linux-gnu-$tool"
    fi
done
if found=$(find_llvm_tool ld); then
    ln -sf "$found" "$XCHAIN/aarch64-linux-gnu-ld"
elif command -v ld.lld >/dev/null 2>&1; then
    ln -sf "$(command -v ld.lld)" "$XCHAIN/aarch64-linux-gnu-ld"
elif [ -e /usr/bin/ld.lld ]; then
    ln -sf /usr/bin/ld.lld "$XCHAIN/aarch64-linux-gnu-ld"
fi

make -C "$SRCDIR" distclean >/dev/null 2>&1 || true
PATH="$XCHAIN:$PATH" make -C "$SRCDIR" HOSTCC="kache cc" CROSS_COMPILE=aarch64-linux-gnu- apple_m1_defconfig
scripts_config="$SRCDIR/scripts/config"
"$scripts_config" --file "$SRCDIR/.config" --disable CONFIG_TOOLS_MKEFICAPSULE
PATH="$XCHAIN:$PATH" make -C "$SRCDIR" -j"$JOBS" HOSTCC="kache cc" CROSS_COMPILE=aarch64-linux-gnu- \
    u-boot.bin u-boot.dtb
cp "$SRCDIR/u-boot.bin" "$SRCDIR/u-boot-nodtb.bin" "$SRCDIR/u-boot.dtb" "$OUT/"
echo "u-boot build complete: $OUT"
