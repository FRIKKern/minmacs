#!/bin/sh
# Builds the soak subject from every .m under Sources except main.m, plus tools/soak/soak.m, with build.sh's flags
# for this Mac's architecture and -g, so leaks(1) names lines too. -DMM_TESTS as the bench builds: the soak is a
# fixture binary, and outside a test build MMSetMode writes nothing, so no mode could be set to Idle. Then procstat, the fake agent and the fixture server.
# Each file compiles on its own, eight at a time, then one link.
# Usage: tools/soak/build.sh     BUILD_DIR=dir puts it in dir/soak, default build/soak. Prints the folder.
#        SOAK_OBJS=dir           links the Sources objects in dir in place of compiling them
set -eu
cd "$(dirname "$0")/../.."
OUT="${BUILD_DIR:-build}/soak"
rm -rf "$OUT/obj" && mkdir -p "$OUT/obj"
LOG="$OUT/clang.log"
: >"$LOG"
# clang with two -arch flags leaves an empty folder per input in TMPDIR. Its TMPDIR is a private folder, removed at exit.
CC_TMP=$(mktemp -d "$OUT/clang-tmp.XXXXXX")
trap 'rm -rf "$CC_TMP"' EXIT
trap 'exit 1' HUP INT TERM
clang() { TMPDIR="$CC_TMP" command clang "$@"; }
FLAGS="-fobjc-arc -O2 -g -Wall -mmacosx-version-min=14.0 -arch $(uname -m) -ISources -DMM_TESTS -DMM_VERSION=\"soak\""
export FLAGS OUT
# SOAK_OBJS names a folder of objects built already from the same Sources, such as the bench's in test.sh. Then only
# soak.m compiles, and the Sources objects are linked as they are. tools_bench_bench.m.o is left out.
if [ -n "${SOAK_OBJS:-}" ] && ls "$SOAK_OBJS"/Sources_*.o >/dev/null 2>&1; then
  for o in "$SOAK_OBJS"/Sources_*.o; do ln -s "$(cd "$(dirname "$o")" && pwd -P)/$(basename "$o")" "$OUT/obj/"; done
  SRCS=tools/soak/soak.m
else
  SRCS=$(find Sources -name '*.m' ! -path 'Sources/main.m' | LC_ALL=C sort; echo tools/soak/soak.m)
fi
export SRCS
if ! echo "$SRCS" | LC_ALL=C sort |
    TMPDIR="$CC_TMP" xargs -P 8 -I{} sh -c 'o="$OUT/obj/$(echo "{}" | tr / _).o"; clang $FLAGS -c "{}" -o "$o" >"$o.log" 2>&1 || { cat "$o.log"; exit 1; }' >>"$LOG" 2>&1; then
  cat "$OUT"/obj/*.log >&2; echo "soak build failed" >&2; exit 1
fi
cat "$OUT"/obj/*.log >>"$LOG" 2>/dev/null
if ! clang -fobjc-arc -arch "$(uname -m)" -mmacosx-version-min=14.0 "$OUT"/obj/*.o \
    -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore -lsqlite3 \
    -o "$OUT/soak" >>"$LOG" 2>&1; then
  cat "$LOG" >&2; echo "soak link failed" >&2; exit 1
fi
# Signed as build.sh signs the app, so the soak reads other processes' sockets as the app does.
codesign --force --sign - "$OUT/soak" >>"$LOG" 2>&1 || { cat "$LOG" >&2; echo "soak sign failed" >&2; exit 1; }
for t in procstat agent server; do
  clang -O1 -Wall -mmacosx-version-min=14.0 "tools/soak/$t.c" -o "$OUT/$t" >>"$LOG" 2>&1 || { cat "$LOG" >&2; echo "$t build failed" >&2; exit 1; }
done
if grep -q "warning:" "$LOG"; then cat "$LOG" >&2; echo "soak build has warnings; fix them" >&2; exit 1; fi
echo "$OUT"
