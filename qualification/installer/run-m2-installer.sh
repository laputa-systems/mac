#!/bin/sh
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
PY=${PYTHON:-python3}
WORK=${WORK:-"$ROOT/.work/tmp/m2-installer"}
RECEIPTS=${RECEIPTS:-"$ROOT/.work/tmp/m0/receipts"}

mkdir -p "$WORK" "$RECEIPTS"
M0_RECEIPT_STARTED_EPOCH=$(date +%s)
export M0_RECEIPT_STARTED_EPOCH

LOG="$WORK/installer-tests.log"
set +e
"$PY" "$ROOT/installer/run_tests.py" >"$LOG" 2>&1
TEST_RC=$?
set -e

write_case() {
    case_id=$1
    if grep -q "^PASS $case_id-" "$LOG" && ! grep -q "^FAIL $case_id-" "$LOG"; then
        outcome=pass_build
        notes="fixture GPT installer contract passed on host"
    else
        outcome=failed
        notes="fixture GPT installer contract failed; see log"
    fi
    "$PY" "$ROOT/qualification/emulated/tools/receipt.py" \
        "id=$case_id" "outcome=$outcome" "backend=fixture-gpt" \
        "log=$LOG" "notes=$notes" "out=$RECEIPTS/$case_id.json" >/dev/null
    echo "receipt $case_id $outcome ($RECEIPTS/$case_id.json)"
}

write_case M2-INST-001
write_case M2-INST-002
write_case M2-INST-003
write_case M2-INST-004
write_case M2-INST-005
write_case M2-INST-006
write_case M2-INST-007
write_case M2-INST-008
write_case M2-INST-009
write_case M2-INST-010
write_case M2-INST-011
write_case M2-INST-012
write_case M2-INST-013
write_case M2-INST-014
write_case M2-INST-015

echo "run-m2-installer: test rc=$TEST_RC receipts in $RECEIPTS"
exit "$TEST_RC"
