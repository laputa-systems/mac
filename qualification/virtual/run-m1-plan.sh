#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
PY=${PYTHON:-python3}
LAPUTA_ROOT=${LAPUTA_ROOT:-"$ROOT/../laputa"}
XSH_ROOT=${XSH_ROOT:-"$ROOT/../xsh"}
BUILDLIB_ROOT=${BUILDLIB_ROOT:-"$ROOT/../buildlib"}
WORK=${WORK:-"$ROOT/.work/tmp/m1-virtual"}
RECEIPTS=${RECEIPTS:-"$ROOT/.work/tmp/m0/receipts"}

mkdir -p "$WORK" "$RECEIPTS"
export M0_RECEIPT_STARTED_EPOCH=$(date +%s)

LAPUTA_ABS=$(CDPATH= cd -- "$LAPUTA_ROOT" && pwd)
XSH_ABS=$(CDPATH= cd -- "$XSH_ROOT" && pwd)
BUILDLIB_ABS=$(CDPATH= cd -- "$BUILDLIB_ROOT" && pwd)
XSH_BIN="$LAPUTA_ABS/.out/host/x86_64/xsh"
if [ ! -x "$XSH_BIN" ]; then
    XSH_BIN="$LAPUTA_ABS/.out/host/aarch64/xsh"
fi
if [ ! -x "$XSH_BIN" ]; then
    XSH_BIN="$LAPUTA_ABS/.out/host/arm64/xsh"
fi
if [ ! -x "$XSH_BIN" ]; then
    XSH_BIN=$(find "$LAPUTA_ABS/.out/seed" -name xsh -type f 2>/dev/null | head -n 1)
fi
if [ -z "$XSH_BIN" ] || [ ! -x "$XSH_BIN" ]; then
    echo "no xsh binary found under $LAPUTA_ABS/.out" >&2
    exit 1
fi

STAGE="$WORK/repo"
rm -rf "$STAGE"
mkdir -p "$STAGE/vmlib"
for entry in "$LAPUTA_ABS"/*; do
    name=$(basename "$entry")
    if [ "$name" != "vmlib" ]; then
        ln -s "$entry" "$STAGE/$name"
    fi
done
for dotentry in "$LAPUTA_ABS"/.[!.]*; do
    name=$(basename "$dotentry")
    case "$name" in
        .|..|.git) continue ;;
    esac
    if [ ! -e "$STAGE/$name" ]; then
        ln -s "$dotentry" "$STAGE/$name"
    fi
done
for mod in vm.xsh c_build.xsh; do
    if [ -f "$LAPUTA_ABS/vmlib/$mod" ]; then
        ln -s "$LAPUTA_ABS/vmlib/$mod" "$STAGE/vmlib/$mod"
    else
        "$PY" "$ROOT/qualification/virtual/fetch_pinned_vmlib.py" \
            "$LAPUTA_ABS/ci/vm-module.lock" "$STAGE/vmlib/$mod" "$mod"
    fi
done
if [ ! -f "$LAPUTA_ABS/vmlib/confined_task.xsh" ]; then
    if [ -f "$BUILDLIB_ABS/src/buildlib/xsh/confined_task.xsh" ]; then
        cp "$BUILDLIB_ABS/src/buildlib/xsh/confined_task.xsh" "$STAGE/vmlib/confined_task.xsh"
        EXPECTED=$(awk '$1 == "module" && $2 == "confined_task.xsh" { print $3 }' "$LAPUTA_ABS/ci/vm-module.lock")
        ACTUAL=$(sha256sum "$STAGE/vmlib/confined_task.xsh" | cut -d' ' -f1)
        if [ -n "$EXPECTED" ] && [ "$ACTUAL" != "$EXPECTED" ]; then
            echo "confined_task.xsh sha256 mismatch: $ACTUAL != $EXPECTED" >&2
            exit 1
        fi
    else
        "$PY" "$ROOT/qualification/virtual/fetch_pinned_vmlib.py" \
            "$LAPUTA_ABS/ci/vm-module.lock" "$STAGE/vmlib/confined_task.xsh"
    fi
else
    ln -s "$LAPUTA_ABS/vmlib/confined_task.xsh" "$STAGE/vmlib/confined_task.xsh"
fi

LAPUTA_COMMIT=$(git -C "$LAPUTA_ABS" rev-parse HEAD 2>/dev/null || echo unknown)

plan_case() {
    case_id=$1
    label=$2
    shift 2
    log="$WORK/$case_id.log"
    out="$WORK/$case_id-plan.json"
    rm -f "$out"
    set +e
    if [ "$#" -gt 0 ]; then
        (CDPATH= cd -- "$STAGE" && env PATH="$LAPUTA_ABS/.out/host/x86_64:$PATH" XSH_ROOT="$XSH_ABS" XSH_MODULE_PATH="$STAGE:$XSH_ABS/core" "$XSH_BIN" pm.xsh -- repo plan --repo "$STAGE" --target aarch64-linux-musl "$@" --output "$out") >"$log" 2>&1
        rc=$?
    else
        rc=1
        echo "no roots" >"$log"
    fi
    set -e
    if [ "$rc" -eq 0 ] && [ -f "$out" ]; then
        outcome=pass_build
        notes="canonical laputa $LAPUTA_COMMIT aarch64 plan resolved for $label; plan only, no guest boot claimed"
    else
        outcome=failed
        notes="canonical laputa $LAPUTA_COMMIT aarch64 plan failed for $label; exact error in log"
    fi
    "$PY" "$ROOT/qualification/emulated/tools/receipt.py" \
        "id=$case_id" "outcome=$outcome" "backend=pm-plan" \
        "log=$log" "notes=$notes" "out=$RECEIPTS/$case_id.json" \
        "art:plan=$out" >/dev/null
    echo "receipt $case_id $outcome ($RECEIPTS/$case_id.json)"
}

plan_case M1-VIRT-001 maintained \
    --root baselayout --root ca-certificates --root xsh --root laputa-pm \
    --root xinit --root oxish --root crabtables --root laputa-net \
    --root laputa-net-ipv6 --root ntpd-rs --root laputa-syslog \
    --root laputa-diagnostics --root laputa-timers --root laputa-backup \
    --root rustic --root xinfra --root e2fsprogs --root xfsprogs --root linux

plan_case M1-VIRT-002 tinyland-ghostty \
    --root baselayout --root ca-certificates --root xsh --root laputa-pm \
    --root xinit --root seatd-rs --root doas-rs --root tinyland \
    --root ghostty-custom --root play \
    --root font-ttf-noto-sans-devanagari --root font-ttc-noto-sans-cjk \
    --root font-ttf-noto-color-emoji --root e2fsprogs --root xfsprogs

plan_case M1-VIRT-003 workstation \
    --root baselayout --root ca-certificates --root xsh --root laputa-pm \
    --root xinit --root seatd-rs --root doas-rs --root tinyland \
    --root ghostty-custom --root play \
    --root font-ttf-noto-sans-devanagari --root font-ttc-noto-sans-cjk \
    --root font-ttf-noto-color-emoji --root e2fsprogs --root xfsprogs \
    --root chromium --root laputa-audio --root font-ttf-dejavu-sans \
    --root font-ttf-hack --root laputa-net --root build-essential-native \
    --root rust-nightly --root git --root oxish-client --root epsh \
    --root gzip --root jaq --root laputa-pager --root make --root buildlib \
    --root e --root fastermod --root fz --root gh --root tinyland-launcher \
    --root tmux --root wpa_supplicant

echo "run-m1-plan: done; receipts in $RECEIPTS laputa=$LAPUTA_COMMIT xsh=$XSH_BIN"
