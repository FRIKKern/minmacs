# Production paths, with a migrated mode, a pending Wrap Up and an old Trash item.
m0_home="$MINMACS_HOME_P/m0-$$"
mkdir -p "$m0_home/Preferences" "$m0_home/Trash" "$m0_home/staged/fixture"
for m0_item in fixture Trash/old staged/fixture/item; do printf 'keep' >"$m0_home/$m0_item"; done
python3 -I - "$m0_home" <<'PY'
import pathlib, plistlib, sys
p = pathlib.Path(sys.argv[1]) / 'Preferences/no.guerrilla.minmacs.plist'
p.write_bytes(plistlib.dumps({'locohost.mode': 'proactive', 'workforest.mode': 'eager', 'review.model': 'opus'}))
PY
# shellcheck disable=SC2046
clang -fobjc-arc -Wall -Werror -mmacosx-version-min=14.0 -ISources \
  $(find Sources -name '*.m' ! -path Sources/main.m | LC_ALL=C sort) test/m0/blocked.m \
  -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore \
  -lsqlite3 -o "$m0_home/blocked" >"$m0_home/build.log" 2>&1
m0_rc=$?
check "M0: the fixture builds with production guards and no warnings" 0 "$m0_rc"
if [ "$m0_rc" = 0 ]; then
  fixture_run 30 env MINMACS_HOME="$m0_home" MINMACS_CLAUDE="$ROOT/test/review/fakeclaude.py" MINMACS_CODEX="$ROOT/test/review/fakecodex.py" \
    RV_TEST_SENT="$m0_home/sent" MINMACS_UNATTENDED=1 "$m0_home/blocked"
  check "M0: startup, pace, automation, CLI, URLs, migrated preferences, Ask and Investigate stay read-only" 0 "$?"
  check "M0: no model ran" no "$([ -e "$m0_home/sent.calls" ] && echo yes || echo no)"
  m0_cli() {
    MINMACS_HOME="${m0_cli_home:-$m0_home}" MINMACS_COLD=0 MINMACS_UNATTENDED=1 MINMACS_CLAUDE=/usr/bin/false MINMACS_CODEX=/usr/bin/false \
      perl -e 'alarm 10; exec @ARGV' "$m0_home/blocked" "$@"
  }
  m0_refused() {
    m0_cli "$@" >"$m0_home/out" 2>"$m0_home/err"
    check "M0: $* refused before a socket request or browser launch" "3 1" "$? $(grep -c 'read-only during M0' "$m0_home/err")"
  }
  m0_usage() {
    m0_cli "$@" >"$m0_home/out" 2>"$m0_home/err"
    check "M0: $* gives usage before any socket request" "2 1 0" \
      "$? $(grep -c '^usage:' "$m0_home/err") $(grep -c 'read-only during M0' "$m0_home/err")"
  }
  m0_usage minmacs clean
  m0_usage minmacs clean --command
  m0_usage minmacs insomnia set battery 200
  m0_usage minmacs insomnia on --for 25h
  m0_usage minmacs insomnia hold abc
  m0_usage minmacs work wrap-up
  m0_usage minmacs tidy --mode unknown
  m0_usage minmacs review --model unknown
  m0_usage minmacs quiet hold 123 --for 10081
  m0_usage minmacs removal --waiting --delete --put-back
  m0_usage minmacs investigate --yes
  m0_usage minmacs where --port 65536 --go
  m0_usage minmacs restore --expert unknown
  m0_usage minmacs restore --list --limit 0
  m0_usage minmacs restore --list --limit=-1
  m0_usage minmacs restore --list --limit 5x
  m0_usage minmacs unattended invalid
  m0_usage minmacs apps quit
  m0_usage minmacs trees remove
  m0_usage workforest keep fixture --days 0
  m0_usage locohost close
  m0_usage locohost restart 65536
  m0_usage locohost keep 3000 --hours bad
  m0_cli check-menus
  check "M0: both Review Now menus and manual wakes preserve graph and stored reviews" 0 "$?"
  m0_cli check-permissions
  check "M0: direct permissions reads and previews work, but opening System Settings is refused" 0 "$?"
  # An empty home makes any cache or SQLite creation visible. The fixture
  # exits immediately on a socket request, snapshot read or graph review save.
  m0_cli_home="$m0_home/m0-reviews-$$"
  mkdir "$m0_cli_home"
  m0_cli check-reviews
  check "M0: socket requests and direct review handlers refuse before snapshots or writes" 0 "$?"
  m0_cli check-tools </dev/null
  check "M0: direct Investigate tools refuse without reading input or creating an audit" 0 "$?"
  m0_usage locohost review --port 0
  m0_usage minmacs trees review --mode bad
  m0_refused locohost review
  m0_refused minmacs trees review
  m0_refused minmacs worktrees review --fresh
  m0_refused workforest review
  m0_refused noonoo review
  m0_refused minmacs review
  m0_refused minmacs review --now --last
  m0_refused minmacs review --model opus
  m0_refused locohost review --dry-run=1
  m0_refused minmacs trees review --dry-run=true
  for m0_flag in --last --list --status --help -h; do
    m0_cli locohost review "$m0_flag" >"$m0_home/out"
    check "M0: locohost review $m0_flag reads without a snapshot" 0 "$?"
  done
  check "M0: a named expert's saved review is still readable" locohost \
    "$(m0_cli minmacs review locohost --json | json "j['reviews'][0]['expert']")"
  check "M0: trees review previews without sampling" workforest \
    "$(m0_cli minmacs trees review --dry-run --json | json "j['wouldStart'][0]")"
  check "M0: locohost review previews without sampling" locohost \
    "$(m0_cli locohost review --dry-run --json | json "j['wouldStart'][0]")"
  check "M0: review requests, queries and previews created no cache or SQLite files" "" "$(ls -A "$m0_cli_home")"
  unset m0_cli_home
  m0_refused minmacs clean "$m0_home/fixture"
  m0_refused minmacs clean --undo
  m0_refused minmacs clean --finished
  m0_refused minmacs insomnia set battery 95
  m0_refused minmacs insomnia hold "$$"
  m0_refused minmacs apps quit fixture
  m0_refused minmacs quiet hold "$$" --for 1
  m0_refused locohost close 3000
  m0_refused locohost restart 3000
  m0_refused locohost open 3000 --dry-run=1
  m0_refused locohost open 3000 --dry-run=true
  m0_refused locohost where 3000 -- --go
  m0_refused locohost where 3000 --port=--go
  m0_prefs="$m0_home/Preferences/no.guerrilla.minmacs.plist"
  cp "$m0_prefs" "$m0_home/prefs-before"
  # Exercise the shipped CLI as well as the production-guard fixture above.
  # The shell adds its own keep verb in MMMain, before dispatching CLI words.
  m0_production() {
    MINMACS_HOME="$m0_home" MINMACS_COLD=1 MINMACS_UNATTENDED=1 MINMACS_CLAUDE=/usr/bin/false MINMACS_CODEX=/usr/bin/false \
      perl -e 'alarm 10; exec @ARGV' "$BIN" "$@" >"$m0_home/out" 2>"$m0_home/err"
  }
  m0_production keep "$m0_home/fixture" --days bad
  check "M0: production keep validates its duration" "2 1" "$? $(grep -c '^usage:' "$m0_home/err")"
  m0_production keep "$m0_home/fixture" --days 1
  check "M0: production keep refuses a valid change" "3 1" "$? $(grep -c 'read-only during M0' "$m0_home/err")"
  m0_production mode locohost eager
  check "M0: production mode refuses a setter" "3 1" "$? $(grep -c 'read-only during M0' "$m0_home/err")"
  m0_production review locohost --now
  check "M0: production review refuses a model request" "3 1" "$? $(grep -c 'read-only during M0' "$m0_home/err")"
  MINMACS_HOME="$m0_home" MINMACS_COLD=1 "$m0_home/blocked" minmacs mode --json >"$m0_home/out"
  check "M0: mode lists all experts" "0 5" "$? $(json "len(j['experts'])" <"$m0_home/out")"
  MINMACS_HOME="$m0_home" MINMACS_COLD=1 "$m0_home/blocked" minmacs mode locohost --json >"$m0_home/out"
  check "M0: mode locohost reads its configured mode" "0 locohost proactive" \
    "$? $(json "j['expert']+' '+j['mode']" <"$m0_home/out")"
  MINMACS_HOME="$m0_home" MINMACS_COLD=1 "$m0_home/blocked" minmacs mode noo-noo --json >"$m0_home/out"
  check "M0: mode noo-noo reads the canonical expert's mode" "0 noonoo proactive" \
    "$? $(json "j['expert']+' '+j['mode']" <"$m0_home/out")"
  m0_refused minmacs mode noo-noo eager
  m0_refused minmacs mode locohost eager
  m0_refused minmacs mode idle
  m0_refused minmacs mode locohost workforest
  m0_refused minmacs mode locohost --port 3000
  m0_refused locohost mode --port 3000 --hours 1 EaGeR
  cmp -s "$m0_home/prefs-before" "$m0_prefs"
  check "M0: mode queries and refused setters leave preferences unchanged" 0 "$?"
  m0_refused locohost mode --port=3000
  m0_refused locohost mode --dry-run eager
  m0_refused workforest mode --json=1
  m0_refused locohost mode EaGeR
  m0_refused minmacs mode WorkForest PROACTIVE
  m0_refused minmacs mode WorkForest PROACTIVE --dry-run=1
  for m0_flag in --json --help -h; do
    MINMACS_HOME="$m0_home" MINMACS_COLD=1 "$m0_home/blocked" locohost mode "$m0_flag" >"$m0_home/out" 2>"$m0_home/err"
    check "M0: locohost mode $m0_flag still displays the mode" "0 1" "$? $(grep -c proactive "$m0_home/out")"
  done
  m0_cli locohost Mode PROACTIVE >"$m0_home/out" 2>"$m0_home/err"
  check "M0: an unknown mixed-case verb stays local" 2 "$?"
  check "M0: bare --dry-run still previews without opening a browser" "would open http://localhost:3000" \
    "$(m0_cli locohost open 3000 --dry-run)"

  fixture_run 30 python3 -I - "$m0_home" "$BIN" <<'PY'
import json, os, pathlib, sqlite3, subprocess, sys, time
home, binary = pathlib.Path(sys.argv[1]), sys.argv[2]
env = dict(os.environ, MINMACS_HOME=str(home), MINMACS_COLD="1", MINMACS_UNATTENDED="1")
holds = home / "quiet/holds.json"
holds.parent.mkdir(exist_ok=True)
started = subprocess.check_output(["ps", "-p", str(os.getpid()), "-o", "lstart="], text=True, env=dict(env, LC_ALL="C"))
key = f"{os.getpid()}:{int(time.mktime(time.strptime(started.strip())))}"
holds.write_text(json.dumps({"holds": {key: {"since": 1, "until": 2, "reason": "expired"}}}))
db = sqlite3.connect((home / "minmacs.sqlite").as_uri() + "?mode=ro", uri=True)
def state():
    return holds.read_bytes(), holds.stat().st_mtime_ns, db.execute("select count(*) from rows").fetchone()
before = state()
for verb in ("quiet", "device"):
    report = json.loads(subprocess.check_output([binary, verb, "--json"], env=env, timeout=10))
    quiet = report if verb == "quiet" else report["quiet"]
    assert quiet["active"] is False and quiet["holders"] == [], quiet
    assert state() == before, verb
PY
  check "M0: quiet and device hide expired holds without changing bytes, mtime or SQLite row count" 0 "$?"
  for m0_item in fixture Trash/old staged/fixture/item; do
    check "M0: $m0_item is still at its original path" keep "$(cat "$m0_home/$m0_item")"
  done
else
  tail -20 "$m0_home/build.log"
fi
