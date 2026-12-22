# The released variant of the app, sourced by test/shell.sh. Every other fixture leaves out MM_APP_PULSE_OBJECT, so none of
# them starts what a person runs. This one is built as build.sh builds the app and started twice in a user folder of its own.
# It has no window, no status item and no event loop of the app's. CFFIXED_USER_HOME moves the home folder the app sees.
rel="$MINMACS_HOME_P/released"
rel_user="$rel/user"
rel_own="$rel_user/Library/Application Support/MinMacs"
mkdir -p "$rel_own" "$rel/tmp"
rel_t() { python3 -I test/shell/released.py "$@"; }

rel_build() {
  clang -std=c11 -D_DARWIN_C_SOURCE -ISources -Wall -Werror -mmacosx-version-min=14.0 -O0 -c Sources/Core/V2/MMPulse.c -o "$rel/pulse.o" &&
  clang -std=c11 -D_DARWIN_C_SOURCE -ISources -Wall -Werror -mmacosx-version-min=14.0 -O0 -c Sources/Probe/MMFields.c -o "$rel/fields.o" &&
  clang -fobjc-arc -O0 -Wall -Werror -mmacosx-version-min=14.0 -DMM_APP_PULSE_OBJECT=1 -ISources -DMM_VERSION='"2.0.0"' \
    -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore \
    -framework Security -lsqlite3 $(find Sources -name '*.m' ! -path Sources/main.m ! -path 'Sources/Actor/*' | LC_ALL=C sort) \
    test/shell/released.m "$rel/pulse.o" "$rel/fields.o" -o "$rel/released"
}
rel_build >"$rel/build.log" 2>&1
rel_r=$?
check "released: the variant people run builds with no warnings" 0 "$rel_r"
[ "$rel_r" = 0 ] || tail -20 "$rel/build.log"

rel_run() { # points noted after, how many different times, shut or nothing
  fixture_run 240 env CFFIXED_USER_HOME="$rel_user" MINMACS_HOME="$rel_own" TMPDIR="$rel/tmp/" \
    "$rel/released" "$rel_user" "$1" "$2" "${3:-}" >"$rel/run.out" 2>"$rel/run.err"
  rel_r=$?
  [ "$rel_r" = 0 ] || tail -20 "$rel/run.err"
}
if [ "$rel_r" = 0 ]; then
  rel_hour=$(rel_t seed "$rel_user" "$rel_own")
  rel_t tree "$rel_user" "$rel_own" >"$rel/before.txt"
  rel_since=$(python3 -I -c 'import time; print(time.time())')
  # Two different times: the first tick at the start, and then the timer's own.
  rel_run "$rel_since" 2
  check "released: the app starts and quits, with no cleanup, scan, graph, review or log row" 0 "$rel_r"
  check "released: it measured at the start and again on its timer, with no Core, purge or child process" \
    "times=2 core=0 purge=0 children=0 mainOpens=0" "$(cat "$rel/run.out")"
  check "released: the log has fresh free space, no row, only the two disk series, and its old hours" \
    "rows 0 series 2 fresh yes old 100" "$(rel_t log "$rel_own" "$rel_since")"
  check "released: the hour an earlier run quit in is kept as the mean of its points" 50000000000 "$(rel_t hour "$rel_own" "$rel_hour")"
  rel_last=$(rel_t newest "$rel_own")
  rel_run "$rel_last" 1
  check "released: started again, it keeps measuring" "0 times=1 core=0 purge=0 children=0 mainOpens=0" "$rel_r $(cat "$rel/run.out")"
  rel_t tree "$rel_user" "$rel_own" >"$rel/after.txt"
  diff "$rel/before.txt" "$rel/after.txt" >"$rel/diff.txt"
  check "released: no file but the log's own was made, changed, moved or removed" 0 "$?"
  cat "$rel/diff.txt"
  check "released: it serves no core.sock" no "$([ -e "$rel_own/core.sock" ] && echo yes || echo no)"
  # The log does not open at the start, and nobody starts the app again.
  rel_user="$rel/user2"
  rel_own="$rel_user/Library/Application Support/MinMacs"
  mkdir -p "$rel_own/minmacs.sqlite"
  rel_run 0 1 shut
  check "released: a log that did not open at the start is tried again, and the app then measures" \
    "0 times=1 core=0 purge=0 children=0 mainOpens=0" "$rel_r $(cat "$rel/run.out")"
fi
