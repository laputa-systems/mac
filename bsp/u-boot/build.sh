#!/bin/sh
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
# The pinned armv8 script overlays .bss on .rela.dyn. LLD can put
# __bss_start at zero, so crt0 clears the relocated exception vectors.
if [ -z "${UBOOT_LD:-}" ]; then
    for linker in aarch64-linux-gnu-ld.bfd aarch64-alpine-linux-musl-ld.bfd aarch64-none-elf-ld.bfd; do
        if UBOOT_LD=$(command -v "$linker"); then
            break
        fi
    done
fi
if [ -z "${UBOOT_LD:-}" ]; then
    echo "install binutils-aarch64-linux-gnu or set UBOOT_LD to AArch64 GNU ld.bfd" >&2
    exit 1
fi
"$UBOOT_LD" --version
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
case "$#:${1:-}" in
    0:) ;;
    1:--emulated-virtio)
        SRC_ROOT="$SRC_ROOT/virtio"
        OUT="$OUT/virtio"
        XCHAIN="$XCHAIN/virtio"
        ;;
    *) echo "usage: build.sh [--emulated-virtio]" >&2; exit 2 ;;
esac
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
    if [ "${1:-}" = --emulated-virtio ]; then
        patch -F 0 -d "$SRCDIR" -p1 < "$ROOT/bsp/u-boot/virtio-mmio.patch"
    fi
fi

if [ "${1:-}" = --emulated-virtio ]; then
    board=$("$PY" "$ROOT/bsp/sha256.py" "$SRCDIR/arch/arm/mach-apple/board.c")
    if [ "$board" != 486fb7fbed7f12d49d03c149aba61dbe0eaf530b8268ec7d7170eefe0f18adc1 ]; then
        echo "wrong emulator U-Boot memory map" >&2
        exit 1
    fi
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

make -C "$SRCDIR" distclean >/dev/null 2>&1 || true
PATH="$XCHAIN:$PATH" make -C "$SRCDIR" LD="$UBOOT_LD" HOSTCC="kache cc" CROSS_COMPILE=aarch64-linux-gnu- apple_m1_defconfig
scripts_config="$SRCDIR/scripts/config"
"$scripts_config" --file "$SRCDIR/.config" --disable CONFIG_TOOLS_MKEFICAPSULE
if [ "${1:-}" = --emulated-virtio ]; then
    "$scripts_config" --file "$SRCDIR/.config" --enable VIRTIO_MMIO --enable VIRTIO_BLK --enable CMD_VIRTIO
fi
PATH="$XCHAIN:$PATH" make -C "$SRCDIR" -j"$JOBS" LD="$UBOOT_LD" HOSTCC="kache cc" CROSS_COMPILE=aarch64-linux-gnu- \
    u-boot.bin u-boot.dtb
symbols=$("$XCHAIN/aarch64-linux-gnu-nm" -P "$SRCDIR/u-boot")
copy_end=
bss_start=
while read -r name _ address _; do
    case "$name" in
        __image_copy_end) copy_end=$address ;;
        __bss_start) bss_start=$address ;;
    esac
done <<EOF
$symbols
EOF
if [ -z "$copy_end" ] || [ "$copy_end" != "$bss_start" ] || [ "$((0x$copy_end))" -eq 0 ]; then
    echo "bad U-Boot layout: __image_copy_end=$copy_end __bss_start=$bss_start" >&2
    exit 1
fi
cp "$SRCDIR/u-boot.bin" "$SRCDIR/u-boot-nodtb.bin" "$SRCDIR/u-boot.dtb" "$OUT/"
echo "u-boot build complete: $OUT"
