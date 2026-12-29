#!/bin/sh
set -eu
export PATH="$HOME/.local/bin:/usr/sbin:/sbin:$PATH"

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
TOOLS="$ROOT/qualification/emulated/tools"
TRAMP_SRC="$ROOT/qualification/emulated/linux-trampoline"
PAYLOAD_SRC="$ROOT/qualification/emulated/payload"
WORK=${M0_WORK:-"$ROOT/.work/tmp/m0"}
BUILD="$WORK/m01"
RECEIPTS=${M0_RECEIPTS:-"$WORK/receipts"}
QEMU=${QEMU_SPTM:-"$ROOT/.work/src/qemu-sptm/build/qemu-system-aarch64"}
ACCEL=${M0_ACCEL:-tcg}
LINUX_IMAGE=${LINUX_IMAGE:-"$ROOT/.work/tmp/artifacts/Image"}
LINUX_DTB=${LINUX_DTB:-"$ROOT/.work/tmp/artifacts/t8103-j274.dtb"}
KERN_PHYS=0x800000000
FDT_PHYS=0x808000000
INITRD_PHYS=0x809000000
mkdir -p "$BUILD" "$RECEIPTS"

die() {
    echo "run-m0.1: $*" >&2
    exit 1
}

source_digest=
if [ "$#" -ne 0 ]; then
    [ "$#" -eq 3 ] && [ "$1" = --source-modules ] && [ -n "$2" ] && [ -n "$3" ] && [ -n "${M0_MODULE_INITRD:-}" ] ||
        die "expected --source-modules IMAGE SHA256 and M0_MODULE_INITRD"
    source_digest=$3
fi

CC=${CC:-clang}
PY=${PYTHON:-python3}
LOAD_PHYS=$("$PY" "$TOOLS/m0_config.py" --profile linux --load-phys) || die "cannot compute load phys"
command -v "$CC" >/dev/null 2>&1 || die "clang not found"
command -v "$PY" >/dev/null 2>&1 || die "python3 not found"

write_receipt() {
    id=$1
    outcome=$2
    bootkc=$3
    dtree=$4
    log=$5
    notes=$6
    M0_RECEIPT_STARTED_EPOCH=${M0_CASE_STARTED:-} "$PY" "$TOOLS/receipt.py" \
        "id=$id" "outcome=$outcome" "backend=$ACCEL" \
        "qemu=$QEMU" "bootkc=$bootkc" "dtree=$dtree" "log=$log" \
        "art:image=$LINUX_IMAGE" "art:board=$LINUX_DTB" "art:initrd=$BUILD/initrd.cpio" \
        "notes=$notes" "out=$RECEIPTS/$id.json" >/dev/null
    echo "receipt $id $outcome ($RECEIPTS/$id.json)"
}

has_token() {
    [ -f "$1" ] && grep -F -q "$2" "$1" 2>/dev/null
}

poll_token() {
    log=$1
    token=$2
    timeout_s=$3
    deadline=$(( $(date +%s) + timeout_s ))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        if [ -f "$log" ] && grep -F -q "$token" "$log" 2>/dev/null; then
            return 0
        fi
        [ -n "$QPID" ] && kill -0 "$QPID" 2>/dev/null || return 1
        sleep 2
    done
    [ -f "$log" ] && grep -F -q "$token" "$log" 2>/dev/null
}

QPID=""
stop_qemu() {
    if [ -n "$QPID" ]; then
        kill "$QPID" 2>/dev/null || true
        wait "$QPID" 2>/dev/null || true
        QPID=""
    fi
}
trap stop_qemu EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

start_qemu() {
    bootkc=$1
    log=$2
    errlog=$3
    tree=${4:-$BUILD/linux.adt}
    rm -f "$log"
    "$QEMU" \
        -machine "darwin,bootkc=$bootkc,dtree=$tree,tc=$WORK/tc.bin,ramdisk=$WORK/ramdisk.bin,args=m01=1 serial=0" \
        -accel "$ACCEL" -display none \
        -serial "file:$log" \
        -chardev null,id=z0 -serial chardev:z0 \
        -chardev null,id=z1 -serial chardev:z1 \
        -chardev null,id=z2 -serial chardev:z2 \
        -chardev null,id=z3 -serial chardev:z3 \
        >"$errlog" 2>&1 &
    QPID=$!
}

echo "run-m0.1: host=$(uname -srm) accel=$ACCEL qemu=$QEMU image=$LINUX_IMAGE dtb=$LINUX_DTB"

if [ ! -x "$QEMU" ]; then
    M0_CASE_STARTED=$(date +%s)
    write_receipt M0.1-001 blocked "" "" "" "qemu-sptm binary missing; build per docs/m0-feasibility.md"
    exit 1
fi
if [ ! -f "$LINUX_IMAGE" ] || [ ! -f "$LINUX_DTB" ]; then
    M0_CASE_STARTED=$(date +%s)
    write_receipt M0.1-001 blocked "" "" "" "LINUX_IMAGE/LINUX_DTB missing; extract kernel-dist payload tarball per sources.lock"
    exit 1
fi

"$PY" "$TOOLS/m0_config.py" --profile linux --header "$BUILD/m0_config.h" >/dev/null
"$PY" "$TOOLS/make_adt.py" "$BUILD/linux.adt" --profile linux >/dev/null
head -c 4096 /dev/zero >"$WORK/tc.bin"
head -c 4096 /dev/zero >"$WORK/ramdisk.bin"

common="-ffreestanding -fno-stack-protector -fno-pic -fno-builtin -fno-asynchronous-unwind-tables -O2 -I$BUILD"
if [ "$(uname -s)" = "Darwin" ]; then
    # shellcheck disable=SC2086
    "$CC" -target arm64-apple-macosx $common \
        -nostdlib -Wl,-e,_start -Wl,-static -Wl,-segaddr,__TEXT,"$LOAD_PHYS" \
        "$PAYLOAD_SRC/payload.S" "$TRAMP_SRC/payload_trampoline.c" \
        -o "$BUILD/trampoline.bin" || die "trampoline link failed"
    # shellcheck disable=SC2086
    "$CC" -target arm64-apple-macosx $common \
        -nostdlib -Wl,-e,_start -Wl,-static -Wl,-pagezero_size,0x100000 -Wl,-segaddr,__TEXT,0x200000 \
        "$TRAMP_SRC/init.S" \
        -o "$BUILD/init.macho" || die "init link failed"
    cp "$BUILD/init.macho" "$BUILD/init.linked"
else
    # shellcheck disable=SC2086
    "$CC" -target aarch64-none-elf $common \
        -nostdlib -static -Wl,-Ttext="$LOAD_PHYS" -Wl,-e,_start \
        "$PAYLOAD_SRC/payload.S" "$TRAMP_SRC/payload_trampoline.c" \
        -o "$BUILD/trampoline.elf" || die "trampoline link failed"
    cp "$BUILD/trampoline.elf" "$BUILD/trampoline.bin"
    # shellcheck disable=SC2086
    "$CC" -target aarch64-none-elf $common \
        -nostdlib -static -Wl,-Ttext=0x200000 -Wl,-e,_start \
        "$TRAMP_SRC/init.S" \
        -o "$BUILD/init.elf" || die "init link failed"
    cp "$BUILD/init.elf" "$BUILD/init.linked"
fi

init_entry=$("$PY" "$TOOLS/extract_flat.py" "$BUILD/init.linked" "$BUILD/init.flat") || die "init extract failed"
"$PY" "$TOOLS/make_elf.py" "$BUILD/init.flat" "$init_entry" 0x200000 "$BUILD/init" >/dev/null
"$PY" "$TOOLS/cpio_newc.py" "$BUILD/init" "$BUILD/initrd.cpio" >/dev/null
ENTRY_OFF=$("$PY" "$TOOLS/image_entry.py" "$LINUX_IMAGE") || die "cannot parse kernel entry offset"
BOOTARGS="console=ttySAC0,115200n8 earlycon loglevel=7"
tramp_entry=$("$PY" "$TOOLS/extract_flat.py" "$BUILD/trampoline.bin" "$BUILD/trampoline.flat") || die "trampoline extract failed"

pack_bootkc() {
    name=$1
    initrd=$2
    args=$3
    shift 3
    "$PY" "$TOOLS/fdt_edit.py" "$LINUX_DTB" "$BUILD/$name.dtb" "$args" "$INITRD_PHYS" "$(wc -c <"$initrd")" "$@" >/dev/null
    set --
    if [ "$name" = modules ] && [ -n "$source_digest" ]; then
        set -- --source-modules "$source_digest"
    fi
    "$PY" "$TOOLS/pack_trampoline.py" "$LINUX_IMAGE" "$BUILD/$name.dtb" "$initrd" \
        "$KERN_PHYS" "$FDT_PHYS" "$INITRD_PHYS" "$ENTRY_OFF" "$BUILD/blob-$name.flat" "$@" >/dev/null
    "$PY" "$TOOLS/make_macho_trampoline.py" "$BUILD/trampoline.flat" "$tramp_entry" \
        "$BUILD/blob-$name.flat" "$BUILD/bootkc-$name.macho" >/dev/null
}

pack_bootkc trampoline "$BUILD/initrd.cpio" "$BOOTARGS"
pack_bootkc corrupt "$BUILD/initrd.cpio" "$BOOTARGS" --corrupt-magic

M0_CASE_STARTED=$(date +%s)
LOG="$BUILD/linux.uart0.log"
start_qemu "$BUILD/bootkc-trampoline.macho" "$LOG" "$BUILD/linux.stderr.log"
poll_token "$LOG" "M0.1-TRAMP-JUMP" 60 || true
poll_token "$LOG" "Linux version" 240 || true
poll_token "$LOG" "M0.1-INIT-PASS" 180 || true
stop_qemu

if has_token "$LOG" "M0.1-TRAMP-JUMP" && has_token "$LOG" "Linux version"; then
    OUT1=pass_emulated
else
    OUT1=failed
fi
write_receipt M0.1-001 "$OUT1" "$BUILD/bootkc-trampoline.macho" "$BUILD/linux.adt" "$LOG" "requires trampoline jump and Linux version banner"

if has_token "$LOG" "earlycon: s5l0 MMIO32:0x0000000235200000" &&
    has_token "$LOG" "235200000.serial: ttySAC0 MMIO32:" &&
    has_token "$LOG" "console [ttySAC0] enabled"; then
    OUT2=pass_emulated
else
    OUT2=failed
fi
write_receipt M0.1-002 "$OUT2" "$BUILD/bootkc-trampoline.macho" "$BUILD/linux.adt" "$LOG" "requires early s5l UART, ttySAC0 driver probe and console enablement"

if has_token "$LOG" "irq_apple_aic: Initialized with 1024/1024 IRQs"; then
    OUT3=pass_emulated
else
    OUT3=failed
fi
write_receipt M0.1-003 "$OUT3" "$BUILD/bootkc-trampoline.macho" "$BUILD/linux.adt" "$LOG" "kernel AIC irqchip initialized against modeled AIC at DTB address"

if has_token "$LOG" "Switched to clocksource arch_sys_counter" &&
    grep -Eq '^[[:space:]]*[0-9]+:[[:space:]]+[1-9][0-9]*[[:space:]]+AIC-FIQ[[:space:]]+1[[:space:]]+Level[[:space:]]+arch_timer[[:space:]]*$' "$LOG"; then
    OUT4=pass_emulated
else
    OUT4=failed
fi
write_receipt M0.1-004 "$OUT4" "$BUILD/bootkc-trampoline.macho" "$BUILD/linux.adt" "$LOG" "requires arch_sys_counter and nonzero arch_timer AIC-FIQ 1 count from /proc/interrupts"

if has_token "$LOG" "Run /init as init process" && grep -Eq '^M0\.1-INIT-PASS[[:space:]]*$' "$LOG"; then
    OUT5=pass_emulated
else
    OUT5=failed
fi
write_receipt M0.1-005 "$OUT5" "$BUILD/bootkc-trampoline.macho" "$BUILD/linux.adt" "$LOG" "minimal initramfs /init executed and wrote sentinel to console"

M0_CASE_STARTED=$(date +%s)
LOG="$BUILD/corrupt.uart0.log"
start_qemu "$BUILD/bootkc-corrupt.macho" "$LOG" "$BUILD/corrupt.stderr.log"
poll_token "$LOG" "M0.1-TRAMP-JUMP" 60 || true
deadline=$(( $(date +%s) + 45 ))
while [ "$(date +%s)" -lt "$deadline" ]; do
    if has_token "$LOG" "Linux version"; then
        break
    fi
    sleep 2
done
if kill -0 "$QPID" 2>/dev/null && has_token "$LOG" "M0.1-TRAMP-JUMP" &&
    ! has_token "$LOG" "Linux version" && ! has_token "$LOG" "M0.1-INIT-PASS"; then
    OUT6=pass_emulated
else
    OUT6=failed
fi
stop_qemu
write_receipt M0.1-006 "$OUT6" "$BUILD/bootkc-corrupt.macho" "$BUILD/linux.adt" "$LOG" "negative control: corrupted FDT magic must not produce kernel banner"

for result in "$OUT1" "$OUT2" "$OUT3" "$OUT4" "$OUT5" "$OUT6"; do
    [ "$result" = pass_emulated ] || exit 1
done

if [ -n "${M0_PAGE_INITRD:-}" ]; then
    xz -T1 -6 --check=crc32 -c "$M0_PAGE_INITRD" >"$BUILD/page.cpio.xz"
    for expected in 16384 4096; do
        pack_bootkc page "$BUILD/page.cpio.xz" "$BOOTARGS -- $expected"
        LOG="$BUILD/page-$expected.log"
        start_qemu "$BUILD/bootkc-page.macho" "$LOG" "$BUILD/page-$expected.stderr.log"
        poll_token "$LOG" " END" 120 || die "missing XSH response for $expected"
        stop_qemu
    done
fi
if [ -n "${M0_MODULE_INITRD:-}" ]; then
    if [ -n "$source_digest" ]; then
        LINUX_IMAGE=$2
        ENTRY_OFF=$("$PY" "$TOOLS/image_entry.py" "$LINUX_IMAGE") || die "cannot parse source kernel entry offset"
        echo "source module boot Image=$source_digest"
    fi
    xz -T1 -6 --check=crc32 -c "$M0_MODULE_INITRD" >"$BUILD/modules.cpio.xz"
    pack_bootkc modules "$BUILD/modules.cpio.xz" "$BOOTARGS module.sig_enforce=1"
    LOG="$BUILD/modules.log"
    start_qemu "$BUILD/bootkc-modules.macho" "$LOG" "$BUILD/modules.stderr.log"
    poll_token "$LOG" " END" 180 || { tail -40 "$LOG" >&2; die "missing XSH module report"; }
    stop_qemu
fi
if [ -n "${M0_AURA_DIR:-}" ]; then
    "$PY" "$TOOLS/make_adt.py" "$BUILD/aura.adt" --profile aura
    "$CC" -target aarch64-none-elf -c "$TRAMP_SRC/aura.S" -o "$BUILD/aura.o"
    llvm-objcopy -O binary "$BUILD/aura.o" "$BUILD/aura.flat"
    for variant in stage1 dev stage2; do
        M0_CASE_STARTED=$(date +%s)
        bin="$M0_AURA_DIR/$variant/aura.bin"
        kc="$BUILD/aura-$variant.macho"
        LOG="$BUILD/aura-$variant.log"
        "$PY" "$TOOLS/make_macho_trampoline.py" "$BUILD/aura.flat" 0 "$bin" "$kc" --aura
        start_qemu "$kc" "$LOG" "$BUILD/aura-$variant.stderr.log" "$BUILD/aura.adt"
        if [ "$variant" = stage1 ]; then
            end="No next stage could be started"
        else
            end="Unhandled exception, rebooting"
        fi
        poll_token "$LOG" "$end" 60 || { tail -40 "$LOG" >&2; die "missing Aura $variant result"; }
        stop_qemu
        for marker in "aura 1.0.0b23-gf9939cd4" "Target: J274" "Chip-ID: 0x8103" "Running in EL2" \
            "MMU: running with MMU and caches enabled!" "AIC: Version 1 @ 0x23b100000" "fb: display logo"; do
            has_token "$LOG" "$marker" || die "Aura $variant missing $marker"
        done
        if [ "$variant" = stage1 ]; then
            if ! has_token "$LOG" "Initialization complete." || ! has_token "$LOG" "No valid payload found" ||
                has_token "$LOG" "Exception: SYNC"; then
                die "unexpected Aura Stage 1 result"
            fi
            notes="Stage 1 initialized and found no payload"
        else
            if ! has_token "$LOG" "FAR:      0x210e20020" ||
                ! has_token "$LOG" "ESR:      0x96000010 (data abort (current))"; then
                die "unexpected Aura $variant fault"
            fi
            notes="negative control: ECPU CLUSTER_PSTATE external abort"
        fi
        M0_RECEIPT_STARTED_EPOCH=$M0_CASE_STARTED "$PY" "$TOOLS/receipt.py" \
            "id=Aura-$variant" outcome=pass_emulated "backend=$ACCEL" "qemu=$QEMU" "bootkc=$kc" \
            "dtree=$BUILD/aura.adt" "log=$LOG" "art:aura=$bin" "notes=$notes" \
            "out=$RECEIPTS/Aura-$variant.json" >/dev/null
        echo "Aura $variant: $notes"
    done
fi
echo "run-m0.1: done; receipts in $RECEIPTS"
