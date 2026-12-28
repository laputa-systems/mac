#!/bin/sh
set -u
export PATH="$HOME/.local/bin:/usr/sbin:/sbin:$PATH"

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
TOOLS="$ROOT/qualification/emulated/tools"
PAYLOAD_SRC="$ROOT/qualification/emulated/payload"
WORK=${M0_WORK:-"$ROOT/.work/tmp/m0"}
RECEIPTS=${M0_RECEIPTS:-"$WORK/receipts"}
QEMU=${QEMU_SPTM:-"$ROOT/.work/src/qemu-sptm/build/qemu-system-aarch64"}
SOCK="$WORK/tun0.sock"
mkdir -p "$WORK" "$RECEIPTS"

UNAME_S=$(uname -s)
UNAME_M=$(uname -m)
ACCEL=${M0_ACCEL:-tcg}

die() {
    echo "run-m0: $*" >&2
    exit 1
}

CC=${CC:-clang}
PY=${PYTHON:-python3}
LOAD_PHYS=$("$PY" "$TOOLS/m0_config.py" --load-phys) || die "cannot compute load phys"

command -v "$CC" >/dev/null 2>&1 || die "clang not found"
command -v "$PY" >/dev/null 2>&1 || die "python3 not found"

build_payload() {
    tag=$1
    bdir="$WORK/build-$tag"
    mkdir -p "$bdir"
    if [ "$tag" = "baduart" ]; then
        "$PY" "$TOOLS/m0_config.py" --header "$bdir/m0_config.h" --bad-uart >/dev/null
    else
        "$PY" "$TOOLS/m0_config.py" --header "$bdir/m0_config.h" >/dev/null
    fi
    common="-ffreestanding -fno-stack-protector -fno-pic -fno-builtin -fno-asynchronous-unwind-tables -O2 -I$bdir"
    if [ "$UNAME_S" = "Darwin" ]; then
        # shellcheck disable=SC2086
        "$CC" -target arm64-apple-macosx $common \
            -nostdlib -Wl,-e,_start -Wl,-static -Wl,-segaddr,__TEXT,"$LOAD_PHYS" \
            "$PAYLOAD_SRC/payload.S" "$PAYLOAD_SRC/payload.c" \
            -o "$bdir/payload.bin" || die "payload link failed ($tag)"
    else
        # shellcheck disable=SC2086
        "$CC" -target aarch64-none-elf $common \
            -nostdlib -static -Wl,-Ttext="$LOAD_PHYS" -Wl,-e,_start \
            "$PAYLOAD_SRC/payload.S" "$PAYLOAD_SRC/payload.c" \
            -o "$bdir/payload.elf" || die "payload link failed ($tag)"
        cp "$bdir/payload.elf" "$bdir/payload.bin"
    fi
    entry=$("$PY" "$TOOLS/extract_flat.py" "$bdir/payload.bin" "$WORK/$tag.flat") \
        || die "extract_flat failed ($tag)"
    "$PY" "$TOOLS/make_macho.py" "$WORK/$tag.flat" "$entry" "$WORK/bootkc-$tag.macho" >/dev/null \
        || die "make_macho failed ($tag)"
}

write_receipt() {
    id=$1
    outcome=$2
    bootkc=$3
    dtree=$4
    log=$5
    notes=$6
    backend=${7:-$ACCEL}
    M0_RECEIPT_STARTED_EPOCH=${M0_CASE_STARTED:-} "$PY" "$TOOLS/receipt.py" \
        "id=$id" "outcome=$outcome" "backend=$backend" \
        "qemu=$QEMU" "bootkc=$bootkc" "dtree=$dtree" "log=$log" \
        "notes=$notes" "out=$RECEIPTS/$id.json" >/dev/null
    echo "receipt $id $outcome ($RECEIPTS/$id.json)"
}

QPID=""
start_qemu() {
    bootkc=$1
    dtree=$2
    log=$3
    errlog=$4
    accel=${5:-$ACCEL}
    rm -f "$SOCK" "$log"
    "$QEMU" \
        -machine "darwin,bootkc=$bootkc,dtree=$dtree,tc=$WORK/tc.bin,ramdisk=$WORK/ramdisk.bin,args=m0=1 serial=0" \
        -accel "$accel" -display none \
        -serial "file:$log" \
        -chardev "socket,id=tun0,path=$SOCK,server=on,wait=off" -serial chardev:tun0 \
        -chardev null,id=null0 -serial chardev:null0 \
        -chardev null,id=null1 -serial chardev:null1 \
        -chardev null,id=null2 -serial chardev:null2 \
        >"$errlog" 2>&1 &
    QPID=$!
}

stop_qemu() {
    if [ -n "$QPID" ]; then
        kill "$QPID" 2>/dev/null
        wait "$QPID" 2>/dev/null
        QPID=""
    fi
}

trap stop_qemu EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

proc_alive() {
    [ -n "$QPID" ] && kill -0 "$QPID" 2>/dev/null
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
        proc_alive || return 1
        sleep 1
    done
    [ -f "$log" ] && grep -F -q "$token" "$log" 2>/dev/null
}

has_token() {
    [ -f "$1" ] && grep -F -q "$2" "$1" 2>/dev/null
}

pass_or_failed() {
    if has_token "$1" "$2"; then
        echo pass_emulated
    else
        echo failed
    fi
}

echo "run-m0: host=$(uname -srm) accel=$ACCEL qemu=$QEMU"

if [ -x "$QEMU" ] && "$QEMU" -machine help 2>/dev/null | grep -q darwin; then
    M0_CASE_STARTED=$(date +%s)
    write_receipt M0-BUILD-001 pass_build "" "" "" "darwin machine present in qemu-sptm build"
else
    M0_CASE_STARTED=$(date +%s)
    write_receipt M0-BUILD-001 blocked "" "" "" "qemu-sptm binary missing or -machine help lacks darwin"
    die "qemu-sptm not built; see docs/m0-feasibility.md for build commands"
fi

build_payload good
build_payload baduart
"$PY" "$TOOLS/make_adt.py" "$WORK/good.adt" >/dev/null
"$PY" "$TOOLS/make_adt.py" "$WORK/badfw.adt" "wrong-firmware" >/dev/null
head -c 4096 /dev/zero >"$WORK/tc.bin"
head -c 4096 /dev/zero >"$WORK/ramdisk.bin"

GOOD_MACHO="$WORK/bootkc-good.macho"
GOOD_ADT="$WORK/good.adt"

M0_CASE_STARTED=$(date +%s)
LOG="$WORK/good-inject.uart0.log"
start_qemu "$GOOD_MACHO" "$GOOD_ADT" "$LOG" "$WORK/good-inject.stderr.log"
if poll_token "$LOG" "M0-AIC-WAIT" 60; then
    "$PY" "$TOOLS/sock_inject.py" "$SOCK" "5a" || echo "run-m0: injection failed" >&2
fi
poll_token "$LOG" "M0-SENTINEL-PASS" 60 || true
stop_qemu
write_receipt M0-EMU-001 "$(pass_or_failed "$LOG" M0-SENTINEL-PASS)" "$GOOD_MACHO" "$GOOD_ADT" "$LOG" "freestanding sentinel via uart0/bootargs"
write_receipt M0-EMU-002 "$(pass_or_failed "$LOG" M0-ADT-PASS)" "$GOOD_MACHO" "$GOOD_ADT" "$LOG" "guest parses chosen/firmware-version and arm-io/uart0 reg from synthetic ADT"
write_receipt M0-EMU-003 "$(pass_or_failed "$LOG" M0-FIQ-PASS)" "$GOOD_MACHO" "$GOOD_ADT" "$LOG" "CNTHV timer expiry taken as FIQ at EL2"
write_receipt M0-EMU-004 "$(pass_or_failed "$LOG" M0-AIC-IDLE-PASS)" "$GOOD_MACHO" "$GOOD_ADT" "$LOG" "AIC num-ints read and idle IACK==0"
write_receipt M0-EMU-005 "$(pass_or_failed "$LOG" M0-AIC-PASS)" "$GOOD_MACHO" "$GOOD_ADT" "$LOG" "qemuport0 Rx byte via socketchardev raises AIC IRQ; handler reads IACK and URXH"

M0_CASE_STARTED=$(date +%s)
LOG="$WORK/noinject.uart0.log"
start_qemu "$GOOD_MACHO" "$GOOD_ADT" "$LOG" "$WORK/noinject.stderr.log"
poll_token "$LOG" "M0-AIC-WAIT" 60 || true
sleep 4
if has_token "$LOG" "M0-AIC-PASS" || has_token "$LOG" "M0-SENTINEL-PASS"; then
    OUT=failed
else
    OUT=pass_emulated
fi
stop_qemu
write_receipt M0-EMU-008 "$OUT" "$GOOD_MACHO" "$GOOD_ADT" "$LOG" "negative control: no socket injection, no AIC pass/sentinel within window"

M0_CASE_STARTED=$(date +%s)
LOG="$WORK/badfw.uart0.log"
start_qemu "$GOOD_MACHO" "$WORK/badfw.adt" "$LOG" "$WORK/badfw.stderr.log"
deadline=$(( $(date +%s) + 20 ))
while proc_alive && [ "$(date +%s)" -lt "$deadline" ]; do
    sleep 1
done
if proc_alive; then
    OUT=failed
    stop_qemu
elif has_token "$LOG" "M0-SENTINEL-PASS"; then
    OUT=failed
else
    OUT=pass_emulated
fi
write_receipt M0-EMU-006 "$OUT" "$GOOD_MACHO" "$WORK/badfw.adt" "$LOG" "negative control: firmware-version mismatch must make qemu exit before sentinel"

M0_CASE_STARTED=$(date +%s)
LOG="$WORK/baduart.uart0.log"
start_qemu "$WORK/bootkc-baduart.macho" "$GOOD_ADT" "$LOG" "$WORK/baduart.stderr.log"
poll_token "$LOG" "M0-SENTINEL-PASS" 12 || true
if has_token "$LOG" "M0-SENTINEL-PASS"; then
    OUT=failed
else
    OUT=pass_emulated
fi
stop_qemu
write_receipt M0-EMU-007 "$OUT" "$WORK/bootkc-baduart.macho" "$GOOD_ADT" "$LOG" "negative control: payload linked with wrong uart0 phys must not emit sentinel"

generic_attempt() {
    id=$1
    file=$2
    log=$3
    errlog=$4
    M0_CASE_STARTED=$(date +%s)
    start_qemu "$file" "$GOOD_ADT" "$log" "$errlog"
    deadline=$(( $(date +%s) + 20 ))
    while proc_alive && [ "$(date +%s)" -lt "$deadline" ]; do
        sleep 1
    done
    if proc_alive; then
        OUT=blocked
        NOTE="still running at 20s deadline; serial bytes=$(wc -c <"$log" 2>/dev/null || echo 0)"
        stop_qemu
    else
        wait "$QPID" 2>/dev/null
        OUT=failed
        NOTE="qemu exited before deadline; see stderr log"
        QPID=""
    fi
    write_receipt "$id" "$OUT" "$file" "$GOOD_ADT" "$log" "$NOTE"
}

M0_CASE_STARTED=$(date +%s)
if [ "$UNAME_S" = "Darwin" ] && [ "$UNAME_M" = "arm64" ]; then
    LOG="$WORK/hvf.uart0.log"
    start_qemu "$GOOD_MACHO" "$GOOD_ADT" "$LOG" "$WORK/hvf.stderr.log" hvf
    poll_token "$LOG" "M0-SENTINEL-PASS" 20 || true
    if has_token "$LOG" "M0-SENTINEL-PASS"; then
        OUT=pass_emulated
        NOTE="hvf ran darwin machine to sentinel"
    elif grep -F -q "HV_BAD_ARGUMENT" "$WORK/hvf.stderr.log" 2>/dev/null; then
        OUT=unsupported
        NOTE="hvf rejects EL2 darwin machine: HV_BAD_ARGUMENT at vcpu create"
    else
        OUT=failed
        NOTE="hvf attempt produced no sentinel and no HV_BAD_ARGUMENT"
    fi
    stop_qemu
    write_receipt M0-HVF-001 "$OUT" "$GOOD_MACHO" "$GOOD_ADT" "$LOG" "$NOTE" hvf
else
    write_receipt M0-HVF-001 unsupported "" "" "" "hvf probe only runs on macOS arm64 hosts"
fi

if [ -n "${AURA_MACHO:-}" ] && [ -f "$AURA_MACHO" ]; then
    generic_attempt M0-AURA-001 "$AURA_MACHO" "$WORK/aura.uart0.log" "$WORK/aura.stderr.log"
else
    M0_CASE_STARTED=$(date +%s)
    write_receipt M0-AURA-001 blocked "" "$GOOD_ADT" "" "AURA_MACHO unset or missing; set it to an unmodified pinned aura.macho to attempt"
fi

if [ -n "${LINUX_IMAGE:-}" ] && [ -f "$LINUX_IMAGE" ]; then
    generic_attempt M0-LINUX-001 "$LINUX_IMAGE" "$WORK/linux.uart0.log" "$WORK/linux.stderr.log"
else
    M0_CASE_STARTED=$(date +%s)
    write_receipt M0-LINUX-001 blocked "" "$GOOD_ADT" "" "LINUX_IMAGE unset or missing; set it to the pinned Aurora kernel Image to attempt"
fi

echo "run-m0: done; receipts in $RECEIPTS"
ls "$RECEIPTS"
