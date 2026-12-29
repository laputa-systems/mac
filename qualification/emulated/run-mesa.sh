#!/bin/sh
set -eu
script_dir=$(dirname "$0")
ROOT=$(CDPATH='' cd "$script_dir/../.." && pwd)
HERE="$ROOT/qualification/emulated"
WORK=${M0_WORK:-"$ROOT/.work/tmp/m0"}
RECEIPTS=${M0_RECEIPTS:-"$WORK/receipts"}
ARCHIVE=${MESA_ARCHIVE:-"$ROOT/.work/tmp/artifacts/mesa.tar.gz"}
PATCHES="$HERE/patches"
SOURCE_ROOT="$WORK/mesa-src"
LIBC=${MESA_LIBC:-musl}
BUILD="$WORK/mesa-build"
LOG="$WORK/mesa-build.log"
MESON=${MESON:-meson}
NINJA=${NINJA:-ninja}
PY=${PYTHON:-python3}
XSH=${XSH:-xsh}
export AGX_FMA_RTE_CASES="$WORK/fma-rte.txt"
export CC="kache ${CC:-cc}" CXX="kache ${CXX:-c++}"
export KACHE_CC_EXTRA_ALLOWLIST_FLAGS="-fzero-init-padding-bits=unions -flifetime-dse=1"
unset GTEST_FILTER GTEST_REPEAT GTEST_TOTAL_SHARDS GTEST_SHARD_INDEX
mkdir -p "$WORK" "$RECEIPTS"
START=$(date -u +%s)
MACHINE=$(uname -m)

configure_mesa() {
    case ${KACHE_DISABLED:-0} in
        1|[Tt][Rr][Uu][Ee]) echo "Mesa qualification requires Kache"; return 1 ;;
    esac
    if [ -n "${MESA_DIR:-}" ]; then
        echo "MESA_DIR is unsupported. Set MESA_ARCHIVE to the locked Mesa tarball."
        return 1
    fi
    expected=$(jaq -re '.entries[] | select(.name == "mesa-aurora") | .source_sha256' "$ROOT/sources.lock") || return 1
    printf '%s  %s\n' "$expected" "$ARCHIVE" | sha256sum -c - || return 1
    rm -rf "$SOURCE_ROOT" "$BUILD" || return 1
    mkdir -p "$SOURCE_ROOT" || return 1
    tar -C "$SOURCE_ROOT" -xzf "$ARCHIVE" || return 1
    set -- "$SOURCE_ROOT"/mesa-*
    [ "$#" = 1 ] && [ -d "$1/src/aurora" ] || return 1
    case $LIBC in
        musl) patch -d "$1" -p1 <"$PATCHES/mesa-drm-shim-musl.patch" || return 1 ;;
        glibc) ;;
        *) echo "MESA_LIBC must be musl or glibc"; return 1 ;;
    esac
    patch -d "$1" -p1 <"$PATCHES/mesa-agx-scalar-channels.patch" || return 1
    stats=$(kache stats --json) || return 1
    printf '%s\n' "$stats" | jaq -e '.success and .daemon_connected' >/dev/null || return 1
    PYTHON="$PY" "$MESON" setup "$BUILD" "$1" \
        -Dgallium-drivers=aurora -Dtools=drm-shim -Dbuild-tests=true \
        -Dplatforms= -Dvulkan-drivers= -Dgbm=disabled -Degl=disabled -Dglx=disabled
}

run_tests() {
    "$MESON" test -C "$BUILD" --no-rebuild --timeout-multiplier 5 --suite asahi "$@" &&
    jaq -se --args "
        all(.[]; .result == \"OK\" and .returncode == 0) and
        (map(.name | split(\":\") | last) | sort) == (\$ARGS.positional | sort)
    " "$@" <"$BUILD/meson-logs/testlog.json"
}

run_units() {
    "$XSH" "$HERE/fma-cases.xsh" -- "$AGX_FMA_RTE_CASES" || return 1
    run_tests agx_tests || return 1
    jaq --from xml -se '
        [.. | objects | select(.t == "testcase") | .a] |
        length == 3208 and (map([.classname, .name]) | unique | length == 3208) and
        all(.[]; .status == "run" and .result == "completed") and
        any(.[]; .classname == "NativeFMA" and .name == "ExactDyadicOracle")
    ' "$BUILD/agx_tests.xml"
}

receipt() {
    M0_RECEIPT_STARTED_EPOCH=$START "$PY" "$HERE/tools/receipt.py" \
        "id=$1" "outcome=$2" "backend=host-build" "machine=$MACHINE" \
        "log=$LOG" "notes=$LIBC profile. $3" "art:mesa=$ARCHIVE" \
        "out=$RECEIPTS/$1.json" >/dev/null
    echo "receipt $1 $2 ($RECEIPTS/$1.json)"
}

shim=failed
compiler=failed
units=failed
if configure_mesa >"$LOG" 2>&1; then
    if "$NINJA" -C "$BUILD" src/aurora/drm-shim/libasahi_noop_drm_shim.so \
        src/aurora/drm-shim/asahi-aurora-kick >>"$LOG" 2>&1 &&
        run_tests asahi-aurora-kick-0x3 >>"$LOG" 2>&1; then
        shim=pass_build
    fi
    if "$NINJA" -C "$BUILD" \
        src/aurora/compiler/agx3_graphics_compile_test \
        src/aurora/compiler/agx3_graphics_program_test \
        src/aurora/compiler/agx3_compile_fail_closed_test >>"$LOG" 2>&1 &&
        run_tests agx3_graphics_compile agx3_graphics_program \
            agx3_compile_fail_closed >>"$LOG" 2>&1; then
        compiler=pass_build
    fi
    if "$NINJA" -C "$BUILD" src/aurora/compiler/agx_tests >>"$LOG" 2>&1 &&
        run_units >>"$LOG" 2>&1; then
        units=pass_build
    fi
fi
receipt M0-MESA-001 "$shim" "Aurora no-op DRM shim and asahi-aurora-kick-0x3"
receipt M0-MESA-002 "$compiler" "AGX3 compute, vertex and fragment compilation and graphics program encoding. No GPU execution."
receipt M0-MESA-003 "$units" "AGX compiler agx_tests GoogleTest suite"
[ "$shim" = pass_build ] && [ "$compiler" = pass_build ] && [ "$units" = pass_build ]
