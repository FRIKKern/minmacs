v2_dir="$MINMACS_HOME/p$$"
v2_bin="$v2_dir/bin"
mkdir -m 700 "$v2_dir"
python3 -I test/v2_pulse/contracts.py
check "contracts: four valid and invalid goldens, plan binding, TTL and limits" 0 "$?"
python3 -I test/v2_pulse/links.py "$MINMACS_HOME/build/minmacsd"
check "daemon: release dependency closure and no test flags" 0 "$?"
MM_TEST_MODE=1 MM_ARCH=arm64 BUILD_DIR="$v2_bin" ./build.sh --daemon-only
check "daemon: test-only arm64 build" 0 "$?"
clang -std=c11 -D_DARWIN_C_SOURCE -Wall -Wextra -Werror -O2 -mmacosx-version-min=14.0 -ISources \
  test/v2_pulse/read.c Sources/Core/V2/MMState.c Sources/Core/V2/MMPulse.c -o "$v2_dir/read"
check "pulse: build standalone reader" 0 "$?"
fixture_run 180 "$v2_dir/read" "$MINMACS_HOME/vr"
check "pulse: strict bounds, cursor, private files and concurrent publication" 0 "$?"

clang -std=c11 -D_DARWIN_C_SOURCE -DMM_TEST_MODE=1 -Wall -Wextra -Werror -O2 -mmacosx-version-min=14.0 -ISources \
  test/v2_pulse/failures.c Sources/Daemon/MMSample.c Sources/Daemon/MMInventory.c Sources/Daemon/MMWatch.c Sources/Daemon/MMPlan.c Sources/Probe/MMShared.c Sources/Probe/MMActivity.c Sources/Core/V2/MMPhaseEngine.c \
  Sources/Core/V2/MMRing.c Sources/Core/V2/MMPulse.c -o "$v2_dir/failures"
check "daemon: build fault injection fixture" 0 "$?"
fixture_run 20 "$v2_dir/failures" "$MINMACS_HOME/vf"
check "daemon: durable restart limits, helper recovery, channel failures and awake gaps" 0 "$?"
v2_interrupted="$MINMACS_HOME/vi"
fixture_run 10 "$v2_dir/failures" "$v2_interrupted" interrupt
check "daemon: stop after a real pending publication" 76 "$?"
v2_pending=$(find "$v2_interrupted/v2" -name '.mm-*.tmp')
[ -f "$v2_pending" ]
check "daemon: recorded remnant exists" 0 "$?"
fixture_run 10 "$v2_dir/failures" "$v2_interrupted" recover && [ ! -e "$v2_pending" ]
check "daemon: recover the matching publication only" 0 "$?"
fixture_run 10 "$v2_dir/failures" "$v2_interrupted" interrupt
check "daemon: interrupt another publication" 76 "$?"
v2_pending=$(find "$v2_interrupted/v2" -name '.mm-*.tmp')
mv "$v2_pending" "$v2_interrupted/original"
(umask 077; printf unrelated >"$v2_pending")
fixture_run 10 "$v2_dir/failures" "$v2_interrupted" recover 2>"$v2_dir/report" &&
  grep -q 'retained unverified' "$v2_dir/report" && [ "$(cat "$v2_pending")" = unrelated ]
check "daemon: retain and report a different inode at the recorded name" 0 "$?"

v2_server="$v2_bin/minmacsd-test"
# macOS allows 103 path bytes. The test home is already unique to this run.
v2_root="$MINMACS_HOME/$$"
v2_start() {
  v2_prior=$procs
  "$v2_server" --root "$v2_root" --clock 1000 --stay-quiet 2>"$v2_dir/daemon.log" &
  v2_pid=$!
  procs="$procs $v2_pid"
}
v2_stop() {
  if [ "$v2_pid" -gt 1 ]; then
    kill -TERM "$v2_pid" 2>/dev/null
    wait "$v2_pid" 2>/dev/null
  fi
  procs=$v2_prior
}
v2_start
fixture_run 45 python3 -IB test/v2_pulse/live.py "$v2_root" "$PORT" "$v2_pid" "$v2_dir/read" live
check "daemon: locked SQLite, absent HUD, clock skew, strict socket, latency and live RSS" 0 "$?"
perl -e 'alarm shift; exec @ARGV' 4 "$v2_server" --root "$v2_root"
check "daemon: exclusive lock" 73 "$?"
v2_stop
v2_state="$v2_root/v2"
v2_host=$(cat "$v2_state/core.lock")
(umask 077; printf partial >"$v2_state/.mm-$v2_host-system.pulse.v1.json.tmp"; printf unrelated >"$v2_state/other.tmp")
v2_start
fixture_run 20 python3 -IB test/v2_pulse/live.py "$v2_root" "$PORT" "$v2_pid" "$v2_dir/read" restart &&
  grep -q "retained unverified" "$v2_dir/daemon.log"
check "daemon: persistent epoch, new run and unverified lookalike retained and reported" 0 "$?"
v2_stop
perl -e 'alarm shift; exec @ARGV' 4 "$v2_server" --root "$v2_dir/$(printf '%0110d' 0)"
check "daemon: refuse an overlong socket path" 73 "$?"

v2_root="$MINMACS_HOME/vp"
mkdir -m 775 "$v2_root"
perl -e 'alarm shift; exec @ARGV' 4 "$v2_server" --root "$v2_root"
check "daemon: refuse a 0775 support root" 73 "$?"
[ ! -e "$v2_root/v2" ]
check "daemon: leave the writable support root untouched" 0 "$?"
chmod 755 "$v2_root"
v2_start
fixture_run 10 sh -c 'until [ -s "$1" ]; do sleep 0.05; done' "$0" "$v2_root/v2/system.pulse.v1.json"
check "daemon: publish a pulse under an existing 0755 support root" 0 "$?"
check "daemon: preserve the support root and create private state" "755 700" \
  "$(stat -f '%Lp' "$v2_root") $(stat -f '%Lp' "$v2_root/v2")"
v2_stop
