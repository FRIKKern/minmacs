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
fixture_run 90 "$v2_dir/read" "$MINMACS_HOME/vr"
check "pulse: strict bounds, cursor, private files and concurrent publication" 0 "$?"

v2_server="$v2_bin/minmacsd-test"
# macOS allows 103 path bytes. The test home is already unique to this run.
v2_root="$MINMACS_HOME/$$"
v2_start() {
  v2_prior=$procs
  "$v2_server" --root "$v2_root" --clock 1000 --stay-quiet &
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
fixture_run 20 python3 -IB test/v2_pulse/live.py "$v2_root" "$PORT" "$v2_pid" "$v2_dir/read" restart
check "daemon: persistent epoch, new run and only its own interrupted publication swept" 0 "$?"
v2_stop
perl -e 'alarm shift; exec @ARGV' 4 "$v2_server" --root "$v2_dir/$(printf '%0110d' 0)"
check "daemon: refuse an overlong socket path" 73 "$?"
