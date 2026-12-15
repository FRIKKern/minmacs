vi="$MINMACS_HOME/query$$"
MM_TEST_MODE=1 MM_ARCH=arm64 BUILD_DIR="$vi" ./build.sh --daemon-only
check "inspect: build fixture daemon" 0 "$?"
fixture_run 20 python3 -IB test/v2_inspect_propose/live.py "$vi/home" "$PORT" create
check "inspect: isolated linked trees and release records" 0 "$?"
vi_start() {
  vi_prior=$procs
  "$vi/minmacsd-test" --root "$vi/home" --fixture-idle "$@" &
  vi_pid=$!
  procs="$procs $vi_pid"
}
vi_stop() {
  if [ "$vi_pid" -gt 1 ]; then
    kill -TERM "$vi_pid" 2>/dev/null
    wait "$vi_pid" 2>/dev/null
  fi
  procs=$vi_prior
}
fixture_run 20 python3 -IB test/v2_inspect_propose/live.py "$vi/events" "$PORT" create
check "Port G2: create isolated event roots" 0 "$?"
vi_prior=$procs
"$vi/minmacsd-test" --root "$vi/events" --fixture-idle &
vi_pid=$!
procs="$procs $vi_pid"
# Run the reader as the daemon's sibling, within the fixture-only libproc scope.
perl -e 'alarm shift; exec @ARGV' 25 python3 -IB test/v2_inspect_propose/live.py "$vi/events" "$PORT" ownership
check "propose: fresh read-only occupancy vetoes a verified tree and a config target" 0 "$?"
fixture_run 100 python3 -IB test/v2_inspect_propose/live.py "$vi/events" "$PORT" events
check "Port G2: filesystem, Git, lock, generation and coverage loss invalidate before rescan" 0 "$?"
vi_stop
vi_start --slow-probe
fixture_run 40 python3 -IB test/v2_inspect_propose/live.py "$vi/home" "$PORT" live
check "inspect and propose: framed contracts, timings, kill groups and backoff" 0 "$?"
vi_stop
vi_start --clock 1000
fixture_run 20 python3 -IB test/v2_inspect_propose/live.py "$vi/home" "$PORT" stale
check "propose: reject stale publication" 0 "$?"
vi_stop
clang -std=c11 -D_DARWIN_C_SOURCE -DMM_TEST_MODE=1 -Wall -Wextra -Werror -O2 -mmacosx-version-min=14.0 -ISources \
  test/v2_inspect_propose/bounds.c Sources/Daemon/MMInventory.c Sources/Daemon/MMWatch.c Sources/Core/V2/MMRing.c \
  Sources/Core/V2/MMState.c Sources/Core/V2/MMPulse.c Sources/Probe/MMShared.c Sources/Probe/MMActivity.c -o "$vi/bounds" &&
  fixture_run 30 "$vi/bounds" "$vi/home"
check "propose: expiry, bounded RAM slots and invalid probe frames" 0 "$?"
fixture_run 20 python3 -IB test/v2_inspect_propose/live.py "$vi/gh" "$PORT" github-create
check "propose: create a PR receipt without a local target" 0 "$?"
vi_prior=$procs
"$vi/minmacsd-test" --root "$vi/gh" --fixture-idle &
vi_pid=$!
procs="$procs $vi_pid"
fixture_run 30 python3 -IB test/v2_inspect_propose/live.py "$vi/gh" "$PORT" github
check "propose: foreground receipt is pending until a separate probe verifies it" 0 "$?"
vi_stop
clang -std=c11 -D_DARWIN_C_SOURCE -DMM_TEST_MODE=1 -Wall -Wextra -Werror -O2 -mmacosx-version-min=14.0 -ISources \
  test/v2_inspect_propose/schedule.c Sources/Daemon/MMWatch.c Sources/Core/V2/MMRing.c \
  Sources/Core/V2/MMState.c Sources/Core/V2/MMPulse.c Sources/Probe/MMShared.c Sources/Probe/MMActivity.c -o "$vi/schedule" &&
  fixture_run 12 "$vi/schedule" "$vi/home"
check "probes: pressure, build, unknown, quiet, SPRINT quota, coverage loss and partial ages" 0 "$?"
