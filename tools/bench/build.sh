#!/bin/sh
# Builds the bench from every .m under Sources except main.m, plus tools/bench/bench.m, with build.sh's flags
# for this Mac's architecture only, so it runs the same Core and experts the app runs.
# Each file compiles on its own, eight at a time, then one link.
# Usage: tools/bench/build.sh     BUILD_DIR=dir puts it in dir/bench, default build/bench. Prints the binary's path.
set -eu
cd "$(dirname "$0")/../.."
OUT="${BUILD_DIR:-build}/bench"
rm -rf "$OUT/obj" && mkdir -p "$OUT/obj"
LOG="$OUT/clang.log"
: >"$LOG"
# clang with two -arch flags leaves an empty folder per input in TMPDIR. Its TMPDIR is a private folder, removed at exit.
CC_TMP=$(mktemp -d "$OUT/clang-tmp.XXXXXX")
trap 'rm -rf "$CC_TMP"' EXIT
trap 'exit 1' HUP INT TERM
clang() { TMPDIR="$CC_TMP" command clang "$@"; }
# SafeEnvironment requires an isolated home and fake CLIs. The fixture sets Idle,
# saves launch preferences and runs a fake review for the scale measurement.
FLAGS="-fobjc-arc -O2 -Wall -mmacosx-version-min=14.0 -arch $(uname -m) -ISources -DMM_TESTS -DMM_VERSION=\"bench\""
export FLAGS OUT
if ! { find Sources -name '*.m' ! -path 'Sources/main.m'; echo tools/bench/bench.m; } | LC_ALL=C sort |
    TMPDIR="$CC_TMP" xargs -P 8 -I{} sh -c 'o="$OUT/obj/$(echo "{}" | tr / _).o"; clang $FLAGS -c "{}" -o "$o" >"$o.log" 2>&1 || { cat "$o.log"; exit 1; }' >>"$LOG" 2>&1; then
  cat "$OUT"/obj/*.log >&2; echo "bench build failed" >&2; exit 1
fi
cat "$OUT"/obj/*.log >>"$LOG"
# shellcheck disable=SC2046
if ! clang -fobjc-arc -arch "$(uname -m)" -mmacosx-version-min=14.0 "$OUT"/obj/*.o \
    -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore -lsqlite3 \
    -o "$OUT/bench" >>"$LOG" 2>&1; then
  cat "$LOG" >&2; echo "bench link failed" >&2; exit 1
fi
if grep -q "warning:" "$LOG"; then cat "$LOG" >&2; echo "bench build has warnings; fix them" >&2; exit 1; fi
echo "$OUT/bench"
