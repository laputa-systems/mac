#!/bin/sh
set -u
export PATH="$HOME/.local/bin:/usr/sbin:/sbin:$PATH"

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
HERE="$ROOT/qualification/replay"
WORK=${M0_WORK:-"$ROOT/.work/tmp/m0"}
RECEIPTS=${M0_RECEIPTS:-"$WORK/receipts"}
mkdir -p "$WORK" "$RECEIPTS"

PY=${PYTHON:-python3}
LOG="$WORK/replay-test.log"
M0_CASE_STARTED=$(date +%s)

if "$PY" "$HERE/run_tests.py" >"$LOG" 2>&1; then
    OUTCOME=pass_replay
else
    OUTCOME=failed
fi
cat "$LOG"

M0_RECEIPT_STARTED_EPOCH=$M0_CASE_STARTED "$PY" "$ROOT/qualification/emulated/tools/receipt.py" \
    "id=M0-PROXY-001" "outcome=$OUTCOME" "backend=replay" \
    "log=$LOG" "notes=synthetic m1n1 proxy fixture v1; hardware traces blocked (no dedicated bare-metal M1 target)" \
    "out=$RECEIPTS/M0-PROXY-001.json" >/dev/null
echo "receipt M0-PROXY-001 $OUTCOME ($RECEIPTS/M0-PROXY-001.json)"
