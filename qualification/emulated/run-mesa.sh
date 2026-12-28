#!/bin/sh
set -u
export PATH="$HOME/.local/bin:/usr/sbin:/sbin:$PATH"

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
HERE="$ROOT/qualification/emulated"
WORK=${M0_WORK:-"$ROOT/.work/tmp/m0"}
RECEIPTS=${M0_RECEIPTS:-"$WORK/receipts"}
MESA_DIR=${MESA_DIR:-"$ROOT/.work/src/mesa-check"}
BUILD_DIR="$WORK/mesa-build"
LOG="$WORK/mesa-build.log"
mkdir -p "$WORK" "$RECEIPTS"

PY=${PYTHON:-python3}
if ! "$PY" -c "import mako, packaging" 2>/dev/null && [ -x /usr/bin/python3 ]; then
    PY=/usr/bin/python3
fi
: >"$LOG"
MESON=${MESON:-meson}
NINJA=${NINJA:-ninja}
M0_CASE_STARTED=$(date +%s)
NOTE="meson configure + libasahi_noop_drm_shim build attempt on this host"
rm -rf "$BUILD_DIR"

if [ ! -d "$MESA_DIR/src/aurora" ]; then
    NOTE="mesa tree missing at $MESA_DIR (extract pinned mesa-aurora 6e98bc6c8765 tarball there first)"
    OUTCOME=blocked
elif "$PY" -c "import mako, packaging" >>"$LOG" 2>&1 \
    && CFLAGS="-D_GNU_SOURCE -D_LARGEFILE64_SOURCE" CXXFLAGS="-D_GNU_SOURCE -D_LARGEFILE64_SOURCE" \
        PYTHON="$PY" "$MESON" setup "$BUILD_DIR" "$MESA_DIR" \
        -Dgallium-drivers=asahi -Dtools=drm-shim -Dbuild-tests=true \
        -Dplatforms= -Dvulkan-drivers= -Dgbm=disabled -Degl=disabled -Dglx=disabled \
        >>"$LOG" 2>&1 \
    && "$NINJA" -C "$BUILD_DIR" -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)" \
        src/aurora/drm-shim/libasahi_noop_drm_shim.so >>"$LOG" 2>&1; then
    if "$MESON" test -C "$BUILD_DIR" --suite asahi asahi-aurora-kick-0x3 >>"$LOG" 2>&1; then
        OUTCOME=pass_build
        NOTE="drm-shim library built; asahi-aurora-kick-0x3 shim test passed"
    else
        OUTCOME=failed
        NOTE="drm-shim library built but asahi-aurora-kick-0x3 test failed; see log"
    fi
else
    OUTCOME=failed
    NOTE="meson configure or shim build failed on this host (musl/glibc portability suspected); see log"
fi

M0_RECEIPT_STARTED_EPOCH=$M0_CASE_STARTED "$PY" "$HERE/tools/receipt.py" \
    "id=M0-MESA-001" "outcome=$OUTCOME" "backend=host-build" \
    "log=$LOG" "notes=$NOTE" \
    "out=$RECEIPTS/M0-MESA-001.json" >/dev/null
echo "receipt M0-MESA-001 $OUTCOME ($RECEIPTS/M0-MESA-001.json)"
