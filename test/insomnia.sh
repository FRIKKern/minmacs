# ===== Insomnia expert: keep-awake, lid mode and the guard matrix, issue #31 =====
# Sourced by test.sh after core. Builds test/insomnia/tool.m with all of Core, the kit, the CLI and the expert,
# under -DMM_TESTS, and runs Insomnia's guard matrix from test/insomnia/matrix.txt.
# Fixtures only, all inside $MINMACS_HOME:
#   power facts from a fake power source, so the Mac's own lid, battery and heat are never read or changed
#   test/insomnia/fakecmd.sh in place of sudo, pmset and osascript, named by MINMACS_INSOMNIA_CMD
#   workers built from test/insomnia/sleeper.c under a name unique to this run, started and stopped by the tool
# The assertions are real IOKit ones, held by the tool for its own fixture pids for a few seconds, as caffeinate is.

in_dir="$MINMACS_HOME/insomnia"
mkdir -p "$in_dir/home" "$in_dir/cli"
in_dir=$(cd "$in_dir" && pwd -P); testpath "$in_dir"
in_run=$$
in_sleeper="$in_dir/insleep$in_run"
# The fixture remote host: its server under a name unique to the run (p_comm keeps 16 characters), a row for it,
# and a row for a host launchd listens for, under a label unique to the run. Only these rows are read by the matrix.
in_server="$in_dir/insrv$in_run"
in_label="test.minmacs.fixture.$in_run"
in_rows="$in_dir/rows"
mkdir -p "$in_rows"
cat >"$in_rows/fixture-host.json" <<EOF
{ "id": "fixture-host", "name": "Fixture Host", "kind": "relay", "server": { "names": ["insrv$in_run"] },
  "available": [ { "when": "running", "how": "running" } ], "attached": [ { "children": ["insrv$in_run"] } ] }
EOF
cat >"$in_rows/fixture-login.json" <<EOF
{ "id": "fixture-login", "name": "Fixture Login", "kind": "listener",
  "available": [ { "when": "launchd", "label": "$in_label", "default": "disabled" } ] }
EOF

in_cc="clang -fobjc-arc -O1 -Wall -Wextra -Wno-unused-parameter -mmacosx-version-min=14.0 -DMM_TESTS -ISources"
# shellcheck disable=SC2086
$in_cc $(find Sources/Core Sources/UI Sources/CLI Sources/Experts/Insomnia -name '*.m' | LC_ALL=C sort) test/insomnia/tool.m \
  -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore -lsqlite3 \
  -o "$in_dir/tool" >"$in_dir/build.log" 2>&1
in_r=$?
check "insomnia: the test tool builds" 0 "$in_r"
check "insomnia: the expert has no warnings under -Wextra" 0 "$(grep -c 'warning:' "$in_dir/build.log")"
[ "$in_r" = 0 ] || tail -20 "$in_dir/build.log"
clang -O1 test/insomnia/sleeper.c -o "$in_sleeper" >>"$in_dir/build.log" 2>&1
check "insomnia: the fixture process builds" 0 "$?"
clang -O1 test/insomnia/server.c -o "$in_server" >>"$in_dir/build.log" 2>&1
check "insomnia: the fixture remote host builds" 0 "$?"

# ----- The guard matrix -----
if [ "$in_r" = 0 ]; then
  # MINMACS_AWAY_SECONDS=0: a person touched this Mac just now, so lid on with no rule goes to the fake's prompt.
  MINMACS_HOME="$in_dir/home" MINMACS_INSOMNIA_CMD="$ROOT/test/insomnia/fakecmd.sh" MINMACS_AWAY_SECONDS=0 IN_SLEEPER="$in_sleeper" \
    IN_SERVER="$in_server" IN_ROWS="$in_rows" IN_LABEL="$in_label" "$in_dir/tool" matrix test/insomnia/matrix.txt >"$in_dir/matrix.out" 2>"$in_dir/matrix.err"
  check "insomnia: the matrix runs to the end" 0 "$?"
  [ -s "$in_dir/matrix.err" ] && sed 's/^/        /' "$in_dir/matrix.err"
  in_tab=$(printf '\t')
  while IFS="$in_tab" read -r in_kind in_name in_want in_got; do
    case "$in_kind" in
      section) echo "  -- $in_name" ;;
      check) check "insomnia: $in_name" "$in_want" "$in_got" ;;
    esac
  done <"$in_dir/matrix.out"
  check "insomnia: the matrix ran its checks" yes "$([ "$(grep -c '^check' "$in_dir/matrix.out")" -ge 90 ] && echo yes || echo no)"
  check "insomnia: the fake saw only the commands Insomnia runs" 0 \
    "$(grep -cvE '^/usr/bin/sudo -n (-l )?/usr/bin/pmset -a disablesleep [01]$|^/usr/bin/pmset displaysleepnow$|^/usr/bin/osascript -e ' "$in_dir/home/insomnia-fake/log")"
  check "insomnia: no fixture worker is left running" 0 "$(pgrep -f "$in_sleeper" | grep -c .)"
  pkill -f "$in_sleeper" 2>/dev/null
  check "insomnia: no fixture remote host or session is left running" 0 "$(pgrep -f "$in_server" | grep -c .)"
  pkill -f "$in_server" 2>/dev/null

  # The remote host rows: every bundled row loads, and a row that breaks the schema is refused with its reason.
  check "insomnia: every bundled remote host row loads" "$(ls registry/remote/*.json | wc -l | tr -d ' ') 0" \
    "$(MINMACS_HOME="$in_dir/cli" "$in_dir/tool" rows registry/remote | head -1)"
  check "insomnia: and the app ships them" "$(ls registry/remote/*.json | wc -l | tr -d ' ')" "$(ls "$APP/Contents/Resources/registry/remote/"*.json 2>/dev/null | wc -l | tr -d ' ')"
  mkdir -p "$in_dir/badrows"
  printf '%s' '{"id":"bad","name":"Bad","kind":"relay","available":[{"when":"established"}]}' >"$in_dir/badrows/bad.json"
  check "insomnia: a row whose available needs a server it lacks is refused" "bad.json: established needs a server or a match" \
    "$(MINMACS_HOME="$in_dir/cli" "$in_dir/tool" rows "$in_dir/badrows" | sed -n 2p)"
  mkdir -p "$in_dir/portrows"
  printf '%s' '{"id":"ports","name":"Ports","kind":"relay","available":[{"when":"listening","match":{"names":["x"]},"remote_ports":["443"]}]}' >"$in_dir/portrows/ports.json"
  check "insomnia: a row whose remote_ports holds a string is refused" "ports.json: remote_ports holds a non-number" \
    "$(MINMACS_HOME="$in_dir/cli" "$in_dir/tool" rows "$in_dir/portrows" | sed -n 2p)"
  # launchd's override file: a label set false is enabled, one set true is disabled.
  /usr/libexec/PlistBuddy -c "Add :com.openssh.sshd bool false" -c "Add :com.apple.screensharing bool true" "$in_dir/disabled.plist" >/dev/null
  check "insomnia: launchd's overrides are read from its file" "com.apple.screensharing=1 com.openssh.sshd=0 " \
    "$(MINMACS_HOME="$in_dir/cli" "$in_dir/tool" launchd "$in_dir/disabled.plist")"

  # In a test home with no fake, every lid command refuses, and nothing runs.
  in_nf=$(MINMACS_HOME="$in_dir/cli" "$in_dir/tool" nofake)
  check "insomnia: no lid command runs in a test home without the fake" "ran: no" "$(printf '%s\n' "$in_nf" | grep '^ran:')"
  check "insomnia: and none runs on main"               "on main: it never runs on the main thread" "$(printf '%s\n' "$in_nf" | grep '^on main:')"
  # MMPower.online, the new Senses fact, against route(8) on this Mac. Both only read the routing table.
  in_route=$(route -n get default >/dev/null 2>&1 && echo 1 || echo 0)
  check "insomnia: MMPower.online agrees with the routing table" "$in_route" "$(MINMACS_HOME="$in_dir/cli" "$in_dir/tool" online)"
fi

# ----- The verbs in the built app, which runs Core cold here -----
in_bin() { MINMACS_HOME="$in_dir/cli" "$BIN" "$@"; }
in_bin awake >/dev/null 2>&1
check "insomnia: awake runs cold"                       0 "$?"
check "insomnia: awake --json has the state"           yes "$(in_bin awake --json 2>/dev/null | json "'yes' if 'holding' in j and 'lid' in j and j['inApp'] is False else 'no'")"
in_bin insomnia on >/dev/null 2>&1
check "insomnia: a change needs the app"                3 "$?"
check "insomnia: --dry-run says what it would do"      "would turn Keep working with the lid closed on" "$(in_bin insomnia lid on --dry-run 2>/dev/null)"
check "insomnia: and for Server Mode"                  "would turn Server Mode on" "$(in_bin insomnia server on --dry-run 2>/dev/null)"
check "insomnia: insomnia on --dry-run names Keep Awake" "would turn Keep Awake on" "$(in_bin insomnia on --dry-run 2>/dev/null)"
# Keep Awake for a set time: --for gives the end, and once it passed the state reads manual off.
check "insomnia: on --for 2h --dry-run gives an until two hours ahead" yes "$(in_bin insomnia on --for 2h --dry-run --json 2>/dev/null | json "'yes' if j.get('setting') == 'manual' and j.get('value') is True and abs(j.get('until') - __import__('time').time() - 7200) < 120 else 'no'" 2>/dev/null)"
check "insomnia: on --for 90m --dry-run says it"         "would turn Keep Awake on for 90m" "$(in_bin insomnia on --for 90m --dry-run 2>/dev/null)"
in_bin insomnia off --for 2h --dry-run >/dev/null 2>&1
check "insomnia: --for with off is a usage error"       2 "$?"
in_bin insomnia on --for 25h --dry-run >/dev/null 2>&1
check "insomnia: --for past 24h is a usage error"       2 "$?"
in_timed() {  # in_timed <seconds from now>: a fixture home with Keep Awake on until then, and its awake --json
  mkdir -p "$in_dir/timed$1/Preferences"
  python3 -I -c 'import plistlib,sys,time
plistlib.dump({"insomnia.awake": True, "insomnia.awakeUntil": time.time() + float(sys.argv[2])}, open(sys.argv[1], "wb"))' "$in_dir/timed$1/Preferences/no.guerrilla.minmacs.plist" "$1"
  MINMACS_HOME="$in_dir/timed$1" "$BIN" awake --json 2>/dev/null
}
check "insomnia: awake --json gives manualUntil while it runs" yes "$(in_timed 3600 | json "'yes' if j['prefs']['manual'] is True and j['holding'] is True and abs(j['manualUntil'] - __import__('time').time() - 3600) < 120 else 'no'" 2>/dev/null)"
check "insomnia: with insomnia.awakeUntil in the past manual reads off" yes "$(in_timed -60 | json "'yes' if j['prefs']['manual'] is False and j['manualUntil'] is None else 'no'" 2>/dev/null)"
check "insomnia: awake --json has Server Mode, off by default" yes "$(in_bin awake --json 2>/dev/null | json "'yes' if j['server']['on'] is False and j['server']['live'] is False and 'pausedBy' in j['server'] and isinstance(j['server']['hosts'], list) and j['prefs']['server'] is False else 'no'")"
check "insomnia: the dry run changed no pref"          missing "$([ -f "$in_dir/cli/Preferences/no.guerrilla.minmacs.plist" ] && /usr/libexec/PlistBuddy -c 'Print :insomnia.lid' "$in_dir/cli/Preferences/no.guerrilla.minmacs.plist" 2>/dev/null || echo missing)"
in_bin insomnia set battery 200 --dry-run >/dev/null 2>&1
check "insomnia: a bad guard value is a usage error"   2 "$?"
in_out=$(in_bin insomnia set battery 200 2>&1); in_rc=$?
check "insomnia: set battery 200 with no app exits 2"  2 "$in_rc"
check "insomnia: and says battery's range with no app" yes "$(printf '%s' "$in_out" | grep -q 'battery takes a percent from 5 to 95' && echo yes || echo no)"
in_bin insomnia hold abc --dry-run >/dev/null 2>&1
check "insomnia: hold with a word for a pid is a usage error" 2 "$?"
check "insomnia: hold's dry run gives JSON with --json" yes "$(in_bin insomnia hold $$ --dry-run --json 2>/dev/null | json "'yes' if j.get('pid') == $$ and j.get('dryRun') is True else 'no'" 2>/dev/null)"
in_out=$(in_bin insomnia set quiet never --dry-run 2>&1); in_rc=$?
check "insomnia: quiet never is a usage error"          2 "$in_rc"
check "insomnia: and says quiet's own range"            yes "$(printf '%s' "$in_out" | grep -q 'quiet takes 1 to 240 minutes' && echo yes || echo no)"
check "insomnia: an unknown guard names the four"       yes "$(in_bin insomnia set foo 5 --dry-run 2>&1 | grep -q 'battery, unplugged, offline and quiet' && echo yes || echo no)"
ln -sf "$BIN" "$in_dir/insomnia"
MINMACS_HOME="$in_dir/cli" "$in_dir/insomnia" awake >/dev/null 2>&1
check "insomnia: the old name runs its verbs"           0 "$?"
in_out=$(in_bin awake 2>&1)
check "insomnia: awake starts with Keep Awake"          yes "$(printf '%s\n' "$in_out" | head -1 | grep -q '^Keep Awake: ' && echo yes || echo no)"
check "insomnia: awake's text never says Insomnia"      0 "$(printf '%s\n' "$in_out" | grep -v 'Insomnia\.app' | grep -c 'Insomnia')"
# Another process that holds the Mac awake: a caffeinate child of this section, named by its pid, never by its name.
in_procs_before="$procs"
caffeinate -i -w $$ & in_caf=$!; procs="$procs $in_caf"
in_seen=no
for in_i in 1 2 3 4 5 6 7 8 9 10; do
  in_seen=$(in_bin awake --json 2>/dev/null | json "'yes' if any(o.get('pid') == $in_caf for o in j.get('others', [])) else 'no'" 2>/dev/null)
  [ "$in_seen" = yes ] && break
  sleep 0.3
done
check "insomnia: awake --json lists other processes that hold the Mac awake" yes "$in_seen"
check "insomnia: and its text names it on an Also kept awake by line" yes \
  "$(in_bin awake 2>/dev/null | grep -q "^Also kept awake by caffeinate (pid $in_caf): the Mac" && echo yes || echo no)"
kill "$in_caf" 2>/dev/null; wait "$in_caf" 2>/dev/null
procs="$in_procs_before"   # stopped, so cleanup never signals that pid once the system reuses it

# ----- What the release build leaves out, read from the binary and the source -----
check "insomnia: the release binary has no debug prefs" 0 "$(strings "$BIN" | grep -c 'insomnia\.debug')"
check "insomnia: and no fake power source"              0 "$(nm "$BIN" 2>/dev/null | grep -cE 'MMUsePowerSource|MMPowerFrom')"
check "insomnia: the expert has no self-updater"        0 "$(grep -nE 'api\.github\.com|install\.sh|releases/latest|checkForUpdates' Sources/Experts/Insomnia/*.m | grep -c .)"
check "insomnia: the expert runs no process itself"     0 "$(grep -nE 'NSTask|posix_spawn|popen\(|system\(|MMRun\(|NSAppleScript' Sources/Experts/Insomnia/*.m | grep -c .)"
check "insomnia: the expert never reads pmset -g"       0 "$(grep -n 'pmset -g\|"-g"' Sources/Experts/Insomnia/*.m Sources/Core/Act/MMLid.m | grep -c .)"
check "insomnia: main never waits on the expert's queue" 0 "$(grep -nE 'dispatch_sync\(dispatch_get_main_queue|MMOnMain' Sources/Experts/Insomnia/*.m | grep -c .)"
check "insomnia: lid writes go through MMRunAction"     yes "$(grep -q 'MMRunAction(a, _policy' Sources/Experts/Insomnia/MMInsomniaExpert.m && echo yes || echo no)"
check "insomnia: assertions are Core's MMAwake"         0 "$(grep -n 'IOPMAssertionCreate' Sources/Experts/Insomnia/*.m | grep -c .)"

# ----- The menu and cards, in light, dark and Increase Contrast -----
in_out="$in_dir/render"
BUILD_DIR="$in_dir" tools/render.sh "$in_out" >"$in_dir/render.log" 2>&1
check "insomnia: the render runs"                       0 "$?"
check "insomnia: its DESIGN.md checks pass"             0 "$(grep -E '^FAIL' "$in_out/checks.txt" 2>/dev/null | grep -c 'insomnia')"
grep '^FAIL' "$in_out/checks.txt" 2>/dev/null | sed 's/^/        /'
check "insomnia: every menu and card PNG is there"     92 "$(ls "$in_out"/insomnia*.png 2>/dev/null | wc -l | tr -d ' ')"
check "insomnia: every PNG has the kit's one width"    "720 " "$(for f in "$in_out"/insomnia*.png; do sips -g pixelWidth "$f" 2>/dev/null | awk '/pixelWidth/ {print $2}'; done | sort -u | tr '\n' ' ')"
check "insomnia: the status label names the expert"    yes "$(grep -q '^ok    Insomnia: the status label names the expert' "$in_out/checks.txt" && echo yes || echo no)"
# ===== end of Insomnia =====
