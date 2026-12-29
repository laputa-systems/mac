#!/bin/sh
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
PY=${PYTHON:-python3}
JOBS=${JOBS:-16}
OUT_ROOT=${OUT_ROOT:-"$ROOT/.work/tmp/m2-bsp"}
RECEIPTS=${RECEIPTS:-"$ROOT/.work/tmp/m0/receipts"}
export PYTHON="$PY"
export JOBS

mkdir -p "$RECEIPTS" "$OUT_ROOT"
START_EPOCH=$(date +%s)
export M0_RECEIPT_STARTED_EPOCH="$START_EPOCH"

write_receipt() {
    id=$1
    outcome=$2
    log=$3
    notes=$4
    shift 4
    "$PY" "$ROOT/qualification/emulated/tools/receipt.py" \
        "id=$id" "outcome=$outcome" "backend=native-build" \
        "log=$log" "notes=$notes" "out=$RECEIPTS/$id.json" "$@" >/dev/null
    echo "receipt $id $outcome ($RECEIPTS/$id.json)"
}

failed=0
LOG="$OUT_ROOT/aura.log"
if OUT="$OUT_ROOT/aura" sh "$ROOT/bsp/aura/build.sh" >"$LOG" 2>&1; then
    write_receipt M2-BSP-001 pass_build "$LOG" "aura dev/stage1/stage2 clang cross builds from locked source" \
        "art:aura_stage1_macho=$OUT_ROOT/aura/stage1/aura.macho" \
        "art:aura_stage2_macho=$OUT_ROOT/aura/stage2/aura.macho" \
        "art:aura_dev_macho=$OUT_ROOT/aura/dev/aura.macho"
else
    write_receipt M2-BSP-001 failed "$LOG" "aura build failed; see log"
    failed=1
fi

LOG="$OUT_ROOT/uboot.log"
if OUT="$OUT_ROOT/u-boot" sh "$ROOT/bsp/u-boot/build.sh" >"$LOG" 2>&1; then
    write_receipt M2-BSP-002 pass_build "$LOG" "u-boot apple_m1 (j274) clang-wrapper cross build; mkeficapsule tool disabled (no host gnutls)" \
        "art:uboot_bin=$OUT_ROOT/u-boot/u-boot.bin" \
        "art:uboot_dtb=$OUT_ROOT/u-boot/u-boot.dtb"
else
    write_receipt M2-BSP-002 failed "$LOG" "u-boot build failed; see log"
    failed=1
fi

LOG="$OUT_ROOT/kernel.log"
if OUT="$OUT_ROOT/kernel" sh "$ROOT/bsp/kernel/build.sh" >"$LOG" 2>&1; then
    write_receipt M2-BSP-003 pass_build "$LOG" "Aurora J274/J313 DTBs identical to payload" \
        "art:dtb_j274=$OUT_ROOT/kernel/dtb/apple/t8103-j274.dtb" \
        "art:dtb_j313=$OUT_ROOT/kernel/dtb/apple/t8103-j313.dtb"
    if [ "${BSP_FULL_KERNEL:-0}" = "1" ]; then
        write_receipt M2-BSP-004 pass_build "$LOG" "Aurora Rust Image and signed modules including AGX and APFS checked against payload" \
            "art:config=$OUT_ROOT/kernel/config" \
            "art:toolchain=$OUT_ROOT/kernel/toolchain" \
            "art:module_signing_cert=$OUT_ROOT/kernel/module-signing-cert.der" \
            "art:module_manifest=$OUT_ROOT/kernel/modules.sha256" \
            "art:modules=$OUT_ROOT/kernel/modules.tar" \
            "art:kernel_image=$OUT_ROOT/kernel/Image"
    fi
else
    write_receipt M2-BSP-003 failed "$LOG" "kernel qualification failed; see kernel log"
    if [ "${BSP_FULL_KERNEL:-0}" = "1" ]; then
        write_receipt M2-BSP-004 failed "$LOG" "kernel qualification failed; see kernel log"
    fi
    failed=1
fi

echo "run-m2-bsp: done; receipts in $RECEIPTS"
exit "$failed"
