#!/bin/sh
# Renders the menu kit's fixture menus and hover cards, the menu window, Settings and the permissions panel to PNG, in light, dark and Increase Contrast.
# Usage: tools/render.sh [output folder]     default build/render, the folder CI keeps
#   BUILD_DIR=dir    where the render binary is built, default build. Give each parallel run its own.
# The render tool links Sources/UI, the specs in Sources/Core/MMSpecs.m and each expert's pure menu code, with Insomnia's MMINServing.m,
# so it never starts the app and never scans anything.
# It exits 1 when a DESIGN.md check in checks.txt fails.
set -eu
cd "$(dirname "$0")/.."
# The renders put windows on the window server and write pictures of them: never on a Mac marked no-browser.
. ./test/lib/no-browser.sh
assert_browser_allowed || exit 1
OUT="${1:-build/render}"
BIN="${BUILD_DIR:-build}/render-bin"
mkdir -p "$BIN" "$OUT"
# clang with two -arch flags leaves an empty folder per input in TMPDIR. Its TMPDIR is a private folder, removed at exit.
CC_TMP=$(mktemp -d "$BIN/clang-tmp.XXXXXX")
trap 'rm -rf "$CC_TMP"' EXIT
trap 'exit 1' HUP INT TERM
clang() { TMPDIR="$CC_TMP" command clang "$@"; }
LOG="$BIN/clang.log"
# shellcheck disable=SC2046
if ! clang -fobjc-arc -O0 -Wall -mmacosx-version-min=14.0 -ISources -framework Cocoa \
    $(find Sources/UI -name '*.m' | LC_ALL=C sort) Sources/Core/MMSpecs.m Sources/Experts/LocoHost/MMLHHost.m Sources/Experts/WorkForest/MMWFTree.m Sources/Experts/NooNoo/MMNNMenu.m Sources/Experts/Insomnia/MMINMenu.m Sources/Experts/Insomnia/MMINServing.m tools/render.m -o "$BIN/render" >"$LOG" 2>&1; then
  cat "$LOG" >&2; echo "render build failed" >&2; exit 1
fi
if grep -q "warning:" "$LOG"; then cat "$LOG" >&2; echo "render build has warnings; fix them" >&2; exit 1; fi
rm -f "$OUT"/*.png "$OUT"/shell/*.png "$OUT"/window/*.png "$OUT"/settings/*.png "$OUT"/perms/*.png "$OUT/checks.txt"
"$BIN/render" "$OUT"
