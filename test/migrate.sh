# ===== Migration from the five old apps, issue #37 and PLAN.md section 8 =====
# Sourced by test.sh after core. Builds test/migrate/tool.m with Core, the kit and the CLI under -DMM_TESTS.
# Fixtures only, all inside $MINMACS_HOME:
#   an old home with copies of the old apps' prefs and state files, a fixture repo for WorkForest's removed
#   worktree, Noo-Noo's store.db made with sqlite3, its LaunchAgent plist, and four app bundles with Info.plist only
#   test/migrate/fakecmd.sh in place of sudo, pmset and launchctl, and a fake power source and agent status
# A variable set in front of a shell function stays set after it in sh, so those runs sit in a subshell.
# Every tool run sits in a sandbox that refuses to read or write the real old apps' prefs, state files, LaunchAgent
# and apps, and the person's Trash, so a read that missed the fixture home fails instead of reading the real one.
# The only process this section starts is the fixture listener for one imported stop.

mg_dir=$(cd "$MINMACS_HOME" && mkdir -p "migrate$$" && cd "migrate$$" && pwd -P); testpath "$mg_dir"
mg_old="$mg_dir/old"
mg_tool="$mg_dir/tool"
mg_run_id=$$
mg_saved_home="$MINMACS_HOME"
mg_tab=$(printf '\t')

sh test/headless/senses-migrate.sh
check "migrate: the headless Senses and migration regressions pass" 0 "$?"

mg_cc="clang -fobjc-arc -O1 -Wall -Wextra -Wno-unused-parameter -mmacosx-version-min=14.0 -DMM_TESTS -ISources"
# shellcheck disable=SC2086
$mg_cc $(find Sources/Core Sources/UI Sources/CLI -name '*.m' | LC_ALL=C sort) test/migrate/tool.m \
  -framework Cocoa -framework IOKit -framework UserNotifications -framework QuartzCore -lsqlite3 \
  -o "$mg_tool" >"$mg_dir/build.log" 2>&1
mg_r=$?
check "migrate: the test tool builds" 0 "$mg_r"
check "migrate: Core builds with no warnings under -Wextra" 0 "$(grep -c 'warning:' "$mg_dir/build.log")"
[ "$mg_r" = 0 ] || tail -20 "$mg_dir/build.log"

# ----- The sandbox around every tool run -----
# The real paths are named from the account's home, REAL_HOME, at run time. The tool may not read or write any of them.
mg_real_files="$REAL_HOME/Library/Preferences/no.guerrilla.locohost.plist $REAL_HOME/Library/Preferences/no.guerrilla.workforest.plist
$REAL_HOME/Library/Preferences/no.guerrilla.insomnia.plist $REAL_HOME/Library/Preferences/io.noo-noo.app.plist
$REAL_HOME/Library/Preferences/no.guerrilla.minmacs.plist $REAL_HOME/Library/LaunchAgents/io.noo-noo.d.plist"
mg_real_dirs="$REAL_HOME/Library/Application Support/LocoHost|$REAL_HOME/Library/Application Support/WorkForest|$REAL_HOME/Library/Application Support/noo-noo|$REAL_HOME/Library/Application Support/MinMacs|$REAL_HOME/.config/noo-noo|$REAL_HOME/.Trash|/Applications/LocoHost.app|/Applications/WorkForest.app|/Applications/Insomnia.app|/Applications/Noo-Noo.app|$REAL_HOME/Applications/LocoHost.app|$REAL_HOME/Applications/WorkForest.app|$REAL_HOME/Applications/Insomnia.app|$REAL_HOME/Applications/Noo-Noo.app|$mg_dir/denied"
mg_profile="(version 1)(allow default)"
for f in $mg_real_files; do mg_profile="$mg_profile(deny file-read-data file-write* (literal \"$f\"))"; done
mg_ifs=$IFS; IFS='|'
for d in $mg_real_dirs; do mg_profile="$mg_profile(deny file-read-data file-write* (subpath \"$d\"))"; done
IFS=$mg_ifs
mg() { MINMACS_HOME="$mg_home" MINMACS_INSOMNIA_CMD="$ROOT/test/migrate/fakecmd.sh" MINMACS_LAUNCHCTL_CMD="$ROOT/test/migrate/fakecmd.sh" \
  sandbox-exec -p "$mg_profile" "$mg_tool" "$@"; }

mkdir -p "$mg_dir/denied"; echo probe >"$mg_dir/denied/probe"
mg_home="$mg_dir/probe-home"; mkdir -p "$mg_home"
check "migrate: the sandbox refuses a denied file" no "$(mg readable "$mg_dir/denied/probe" 2>/dev/null)"
check "migrate: and allows a fixture file" yes "$(mg readable "$ROOT/test/migrate/fakecmd.sh" 2>/dev/null)"

# ----- The old home -----
mg_git() { git -c user.name=Fixture -c user.email=fixture@example.com -c commit.gpgsign=false -c init.defaultBranch=main \
  -c advice.detachedHead=false "$@" >/dev/null 2>&1; }
mg_lib="$mg_old/Library"
mkdir -p "$mg_lib/Preferences" "$mg_lib/Application Support/LocoHost" "$mg_lib/Application Support/WorkForest" \
  "$mg_lib/Application Support/noo-noo" "$mg_lib/LaunchAgents" "$mg_old/.config/noo-noo" "$mg_old/Applications"
cp test/migrate/legacy/prefs/*.plist "$mg_lib/Preferences/"
cp test/migrate/legacy/locohost/rules.json "$mg_lib/Application Support/LocoHost/"
cp test/migrate/legacy/workforest/*.json "$mg_lib/Application Support/WorkForest/"
cp test/migrate/legacy/noonoo/config.toml "$mg_old/.config/noo-noo/"
# LocoHost's closed.json: one stop whose restart command listens until the restore tool exits.
mg_restarted="$mg_dir/restarted-$mg_run_id"
mg_port=$("$PORT" free $((40000 + $$ % 9000)))
mg_stop="legacy.locohost.1793115056.$mg_port"
python3 - "$mg_port" "$mg_restarted" >"$mg_lib/Application Support/LocoHost/closed.json" <<'PY'
import json, shlex, sys

server = '''import os, socket, sys, time
parent = os.getppid()
with socket.socket() as listener:
    listener.bind(("127.0.0.1", int(sys.argv[1])))
    listener.listen()
    open(sys.argv[2], "w").close()
    deadline = time.monotonic() + 45
    while os.getppid() == parent and time.monotonic() < deadline:
        time.sleep(0.05)
'''
command = "exec " + " ".join(map(shlex.quote, [sys.executable, "-c", server, *sys.argv[1:]]))
print(json.dumps([dict(at=1793115056, port=int(sys.argv[1]), project="orbit-api", restart=command, by="Eager", why="quiet 1h")]))
PY
# WorkForest 0.1's removed.json: a worktree that 0.1 removed, with the .env it saved, from a fixture repo.
mg_repo="$mg_dir/repo"; mg_wt="$mg_dir/wt-feature"
mg_git init -q "$mg_repo"
( cd "$mg_repo" && printf '.env\n' >.gitignore && echo one >a.txt && mg_git add -A && mg_git commit -qm first )
mg_git -C "$mg_repo" worktree add -q -b feature "$mg_wt"
( cd "$mg_wt" && echo two >b.txt && mg_git add -A && mg_git commit -qm second )
mg_head=$(git -C "$mg_wt" rev-parse HEAD)
mg_git -C "$mg_repo" worktree remove "$mg_wt"
mkdir -p "$mg_lib/Application Support/WorkForest/removed/wf01/files"
echo "SECRET=fixture" >"$mg_lib/Application Support/WorkForest/removed/wf01/files/.env"
printf '[{"id": "wf01", "path": "%s", "repo": "%s", "branch": "feature", "head": "%s", "merged": "no", "at": 1793100000, "by": "you", "why": "done", "saved": [".env"], "skipped": [], "diskBytes": 1000, "branchDeleted": false}]\n' \
  "$mg_wt" "$mg_repo" "$mg_head" >"$mg_lib/Application Support/WorkForest/removed.json"
# Noo-Noo's store.db, two of its tables as schema.sql makes them.
sqlite3 "$mg_lib/Application Support/noo-noo/store.db" <<'SQL'
CREATE TABLE actions (id INTEGER PRIMARY KEY AUTOINCREMENT, ts DATETIME NOT NULL, module TEXT NOT NULL, op TEXT NOT NULL,
  target TEXT NOT NULL, size_bytes INTEGER NOT NULL DEFAULT 0, evidence_json TEXT NOT NULL DEFAULT '{}', outcome TEXT NOT NULL);
CREATE TABLE auto_clean_events (id INTEGER PRIMARY KEY AUTOINCREMENT, started_at_unix INTEGER NOT NULL, ended_at_unix INTEGER,
  trigger TEXT NOT NULL, outcome TEXT NOT NULL, skip_reason TEXT, target_path TEXT NOT NULL, module TEXT NOT NULL,
  target_size_bytes INTEGER NOT NULL, freed_bytes INTEGER NOT NULL DEFAULT 0, idle_days_at_decision INTEGER NOT NULL DEFAULT 0,
  suggestion_id TEXT NOT NULL, error_msg TEXT);
INSERT INTO actions (ts, module, op, target, size_bytes, outcome) VALUES ('2026-05-02 03:00:00+00:00', 'clean', 'clean', '/tmp/nn-fixture/node_modules', 2048, 'accepted');
INSERT INTO actions (ts, module, op, target, size_bytes, outcome) VALUES ('2026-05-03 03:00:00+00:00', 'clean', 'clean', '/tmp/nn-fixture/dist', 1024, 'dry-run');
INSERT INTO auto_clean_events (started_at_unix, trigger, outcome, target_path, module, target_size_bytes, freed_bytes, suggestion_id)
  VALUES (1793000000, 'daily', 'deleted', '/tmp/nn-fixture/.next', 'dev', 4096, 4096, 's1');
SQL
# Noo-Noo's LaunchAgent, as its install writes it.
cat >"$mg_lib/LaunchAgents/io.noo-noo.d.plist" <<'PL'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>Label</key><string>io.noo-noo.d</string>
<key>ProgramArguments</key><array><string>/usr/local/bin/noo-nood</string></array></dict></plist>
PL
# Four old apps, and one with an old name that is another app: only the four are offered.
mg_app() {
  mkdir -p "$mg_old/Applications/$1.app/Contents"
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>%s</string></dict></plist>\n' \
    "$2" >"$mg_old/Applications/$1.app/Contents/Info.plist"
}
mg_app LocoHost no.guerrilla.locohost; mg_app WorkForest no.guerrilla.workforest
mg_app Insomnia no.guerrilla.insomnia; mg_app Noo-Noo com.example.not-noo-noo
mg_sum() { (cd "$mg_old" && find . -type f ! -path './Applications/*' ! -path './Library/LaunchAgents/*' -print0 | LC_ALL=C sort -z | xargs -0 shasum | shasum | cut -d' ' -f1); }
mg_before=$(mg_sum)

# ----- The plan and the import -----
mg_home="$mg_dir/new"; mkdir -p "$mg_home"
mg plan "$mg_old" >"$mg_dir/plan.json" 2>"$mg_dir/plan.err"
check "migrate: the plan reads every old domain and file" 11 "$(json 'len(j["sources"])' <"$mg_dir/plan.json")"
check "migrate: the plan names each source it found" "insomnia,locohost,noonoo,workforest" "$(json '",".join(j["names"])' <"$mg_dir/plan.json")"
check "migrate: the plan writes nothing" 0 "$(find "$mg_home" -name '*.json' -o -name '*.sqlite' -o -name '*.plist' | grep -c .)"
mg import "$mg_old" >"$mg_dir/import.json" 2>"$mg_dir/import.err"
check "migrate: the import exits 0" 0 "$?"
check "migrate: the old files and prefs are unchanged" "$mg_before" "$(mg_sum)"
check "migrate: store.db gets no journal, WAL or shm file" 0 "$(ls "$mg_lib/Application Support/noo-noo" | grep -c -- '-')"
mg_pref() { /usr/libexec/PlistBuddy -c "Print :'$1'" "$mg_home/Preferences/no.guerrilla.minmacs.plist" 2>/dev/null; }
check "migrate: workforest.mode carries over" eager "$(mg_pref workforest.mode)"
check "migrate: workforest.reviewMinutes carries over" 90 "$(mg_pref workforest.reviewMinutes)"
check "migrate: workforest.model becomes review.model" sonnet "$(mg_pref review.model)"
check "migrate: WorkForest's fetch and CLI paths are left out" "" "$(mg_pref workforest.fetch)$(mg_pref workforest.claudePath)"
check "migrate: WorkForest's visible icon stays visible" true "$(mg_pref 'NSStatusItem Visible minmacs.workforest')"
check "migrate: Insomnia's lid mode carries over" true "$(mg_pref insomnia.lid)"
check "migrate: insomnia.lid.minBattery carries over" 30 "$(mg_pref insomnia.lid.minBattery)"
check "migrate: insomnia.lid.screenOff carries over" false "$(mg_pref insomnia.lid.screenOff)"
check "migrate: Insomnia's debug prefs, clocks and update check stay out" "" \
  "$(mg_pref insomnia.debug.lid)$(mg_pref insomnia.unpluggedAt)$(mg_pref insomnia.updateCheckedAt)"
check "migrate: Insomnia's hidden icon stays hidden" false "$(mg_pref 'NSStatusItem Visible minmacs.insomnia')"
check "migrate: Noo-Noo's hidden icon stays hidden" false "$(mg_pref 'NSStatusItem Visible minmacs.noonoo')"
check "migrate: LocoHost's hidden icon stays hidden" false "$(mg_pref 'NSStatusItem Visible minmacs.locohost')"
check "migrate: auto_clean off makes Noo-Noo idle" idle "$(mg_pref noonoo.mode)"
check "migrate: WorkForest's protect.paths becomes protect" "~/work/keep-this" "$(json '",".join(j["protect"])' <"$mg_home/workforest/rules.json")"
check "migrate: protect.branches keeps the person's own" "main,release-train" "$(json '",".join(j["protect.branches"])' <"$mg_home/workforest/rules.json")"
check "migrate: ignore.paths becomes ignore, caches stay" "~/work/scratch node_modules,.next" \
  "$(json '",".join(j["ignore"])+" "+",".join(j["caches"])' <"$mg_home/workforest/rules.json")"
check "migrate: WorkForest's and Noo-Noo's roots join the core rules" "~/code,~/Documents/GitHub,~/conductor/workspaces,~/work/forest-root" \
  "$(json '",".join(j["roots"])' <"$mg_home/core/rules.json")"
check "migrate: config.toml is kept whole" "45 524288000 2.5 ~/Library/Caches two" \
  "$(json '"%s %s %s %s %s" % (j["heuristics"]["idle_repos"]["min_idle_days"], j["heuristics"]["idle_repos"]["min_node_modules_bytes"], j["heuristics"]["cache_velocity"]["growth_multiplier"], j["scan"]["cache_roots"][0], j["offload"]["inline"]["b"])' <"$mg_home/noonoo/legacy-config.json")"
check "migrate: a comment inside an array is no value" "~/code,~/Documents/GitHub" "$(json '",".join(j["scan"]["roots"])' <"$mg_home/noonoo/legacy-config.json")"
mg_db="$mg_home/minmacs.sqlite"
check "migrate: the import reads store.db with the log rows, not in the plan it returns" 0 \
  "$(json 'len([r for r in j["rows"] if r["table"] == "legacy"])' <"$mg_dir/import.json")"
check "migrate: Noo-Noo's actions and auto cleans join the log as history" "3 0" \
  "$(sqlite3 -separator ' ' "$mg_db" "SELECT (SELECT COUNT(*) FROM rows WHERE tbl='legacy' AND expert='noonoo'), (SELECT COUNT(*) FROM rows WHERE tbl='undo' AND expert='noonoo');")"
check "migrate: a history row keeps its time and outcome" "1777690800 accepted" \
  "$(sqlite3 -separator ' ' "$mg_db" "SELECT CAST(json_extract(body, '\$.at') AS INTEGER), state FROM rows WHERE rid='legacy.noonoo.action.1';")"
check "migrate: the last WorkForest review joins the review history" 1 "$(sqlite3 "$mg_db" "SELECT COUNT(*) FROM rows WHERE tbl='review' AND expert='workforest';")"
check "migrate: the WorkForest removal becomes an undo row" "remove done manual" \
  "$(sqlite3 -separator ' ' "$mg_db" "SELECT json_extract(body, '\$.kind'), state, json_extract(body, '\$.by') FROM rows WHERE rid='legacy.workforest.wf01';")"
check "migrate: the expert's own import will skip it" legacy.workforest.wf01 "$(json 'j["wf01"]' <"$mg_home/workforest/legacy-removed.json")"
check "migrate: the LocoHost stop becomes an undo row" "stop eager" \
  "$(sqlite3 -separator ' ' "$mg_db" "SELECT json_extract(body, '\$.kind'), json_extract(body, '\$.by') FROM rows WHERE rid='$mg_stop';")"
mg_marks=$(/usr/libexec/PlistBuddy -c "Print :core.migrated" "$mg_home/Preferences/no.guerrilla.minmacs.plist" 2>/dev/null | grep -c ' = ')
check "migrate: each source is recorded" 4 "$mg_marks"

# ----- Every old restore record restores through MMUndo -----
check "migrate: the LocoHost record can restore" "stop True" "$(mg record "$mg_stop" | json '"%s %s" % (j["kind"], j["canRestore"])')"
check "migrate: restore of the LocoHost stop runs its command" ok "$(mg restore "$mg_stop")"
mg_i=0; while [ ! -e "$mg_restarted" ] && [ $mg_i -lt 100 ]; do sleep 0.1; mg_i=$((mg_i+1)); done
check "migrate: and the server's command ran" yes "$([ -e "$mg_restarted" ] && echo yes || echo no)"
check "migrate: restore of the WorkForest removal" ok "$(mg restore legacy.workforest.wf01)"
check "migrate: the worktree is back at its commit" "$mg_head" "$(git -C "$mg_wt" rev-parse HEAD 2>/dev/null)"
check "migrate: with the .env 0.1 saved" "SECRET=fixture" "$(cat "$mg_wt/.env" 2>/dev/null)"
check "migrate: and 0.1's copy stays where it was" yes "$([ -f "$mg_lib/Application Support/WorkForest/removed/wf01/files/.env" ] && echo yes || echo no)"
check "migrate: the record is restored" restored "$(mg record legacy.workforest.wf01 | json 'j["state"]')"

# ----- The follow-up: the lid, the LaunchAgent and the old apps -----
mkdir -p "$mg_home/migrate-fake"; echo 1 >"$mg_home/migrate-fake/lid"
(MIGRATE_AGENT_STATUS=1 mg followup "$mg_old" yes "$mg_dir/asked.log") >"$mg_dir/follow.json" 2>"$mg_dir/follow.err"
check "migrate: the follow-up exits 0" 0 "$?"
# The import carried lid mode over, so the Insomnia expert owns the override now. It may want it on, with the lid
# shut and an agent at work, so the follow-up writes nothing.
check "migrate: with lid mode carried over, the expert owns the live override" "lid mode owns it 1" \
  "$(json 'j["insomnia.lid"]["state"]' <"$mg_dir/follow.json") $(cat "$mg_home/migrate-fake/lid")"
check "migrate: and no pmset command runs" "" "$(grep -v launchctl "$mg_home/migrate-fake/log")"
check "migrate: one confirm for the agent and one for the apps" 2 "$(grep -c . "$mg_dir/asked.log")"
check "migrate: the agent's status comes from SMAppService" 1 "$(json 'j["noonoo.agent"]["status"]' <"$mg_dir/follow.json")"
check "migrate: on yes the agent is stopped with launchctl bootout" "/bin/launchctl bootout gui/$(id -u) $mg_lib/LaunchAgents/io.noo-noo.d.plist" \
  "$(grep launchctl "$mg_home/migrate-fake/log")"
check "migrate: and its plist goes to the test Trash" "no yes" \
  "$([ -e "$mg_lib/LaunchAgents/io.noo-noo.d.plist" ] && echo yes || echo no) $(ls "$mg_home/Trash" 2>/dev/null | grep -q 'io.noo-noo.d' && echo yes || echo no)"
check "migrate: the apps confirm names the old apps" "Move the Old Apps to the Trash?" "$(sed -n 2p "$mg_dir/asked.log" | cut -f1)"
check "migrate: and only the three with their own bundle id" "Insomnia,LocoHost,WorkForest" \
  "$(json '",".join(sorted(a["name"] for a in j["apps"]))' <"$mg_dir/follow.json")"
check "migrate: each goes to the test Trash" "trashed trashed trashed" "$(json '" ".join(a["state"] for a in j["apps"])' <"$mg_dir/follow.json")"
check "migrate: the app with another bundle id stays" yes "$([ -d "$mg_old/Applications/Noo-Noo.app" ] && echo yes || echo no)"
check "migrate: the follow-up writes no error" "" "$(cat "$mg_dir/follow.err")"
mg_ok=""
for mg_rid in $(json '" ".join(a["rid"] for a in j["apps"])' <"$mg_dir/follow.json"); do mg_ok="$mg_ok $(mg restore "$mg_rid")"; done
check "migrate: restore puts each app back" " ok ok ok" "$mg_ok"
check "migrate: the three apps are back" "yes yes yes" "$(for a in LocoHost WorkForest Insomnia; do [ -f "$mg_old/Applications/$a.app/Contents/Info.plist" ] && echo yes || echo no; done | xargs)"
mg_agentrid=$(json 'j["noonoo.agent"]["rid"]' <"$mg_dir/follow.json")
check "migrate: restore puts the agent's plist back" ok "$(mg restore "$mg_agentrid")"
check "migrate: the plist is back" yes "$([ -f "$mg_lib/LaunchAgents/io.noo-noo.d.plist" ] && echo yes || echo no)"
check "migrate: the old files and prefs are still unchanged" "$mg_before" "$(mg_sum)"

# ----- A second launch does nothing -----
cp "$mg_home/migrate-fake/log" "$mg_dir/log.before"
echo 1 >"$mg_home/migrate-fake/lid"
mg_rows=$(sqlite3 "$mg_db" 'SELECT COUNT(*) FROM rows;')
mg import "$mg_old" >"$mg_dir/import2.json" 2>/dev/null
check "migrate: a second import plans nothing" "0 0 0 0" "$(json '"%d %d %d %d" % (len(j["prefs"]), len(j["files"]), len(j["rows"]), len(j["sources"]))' <"$mg_dir/import2.json")"
(MIGRATE_AGENT_STATUS=1 mg followup "$mg_old" yes "$mg_dir/asked.log") >"$mg_dir/follow2.json" 2>/dev/null
check "migrate: a second follow-up asks nothing" "2 []" "$(grep -c . "$mg_dir/asked.log") $(json 'json.dumps(j["asked"])' <"$mg_dir/follow2.json")"
check "migrate: and writes no lid override, even with it on" "" "$(diff "$mg_dir/log.before" "$mg_home/migrate-fake/log")"
check "migrate: and does not touch the agent or the apps again" "yes yes" \
  "$([ -f "$mg_lib/LaunchAgents/io.noo-noo.d.plist" ] && echo yes || echo no) $([ -d "$mg_old/Applications/LocoHost.app" ] && echo yes || echo no)"
check "migrate: and adds no log row" "$mg_rows" "$(sqlite3 "$mg_db" 'SELECT COUNT(*) FROM rows;')"

# A repaired Noo-Noo config adds its roots to the core rules WorkForest already populated.
mg_retry_old="$mg_dir/retry-old"
mg_retry_cfg="$mg_retry_old/.config/noo-noo/config.toml"
mg_retry_wf="$mg_retry_old/Library/Application Support/WorkForest"
mg_home="$mg_dir/retry-new"
mkdir -p "$mg_home" "$(dirname "$mg_retry_cfg")" "$mg_retry_wf"
printf '%s\n' '{"roots":["~/forest"]}' >"$mg_retry_wf/rules.json"
printf '\377\n' >"$mg_retry_cfg"
mg import "$mg_retry_old" >"$mg_dir/retry-first.json" 2>"$mg_dir/retry-first.err"
check "migrate: Noo-Noo's unreadable config leaves WorkForest's roots" "~/forest" \
  "$(json '",".join(j["roots"])' <"$mg_home/core/rules.json")"
check "migrate: only WorkForest is marked after the config read fails" "1 0" \
  "$(mg_pref core.migrated | grep -c 'workforest =') $(mg_pref core.migrated | grep -c 'noonoo =')"

printf '%s\n' '[scan' 'roots = ["~/noonoo"]' >"$mg_retry_cfg"
mg import "$mg_retry_old" >"$mg_dir/retry-malformed.json" 2>"$mg_dir/retry-malformed.err"
check "migrate: an unclosed scan header is reported as unreadable" unreadable \
  "$(json 'next(iter(j.get("errors", {}).values()), "")' <"$mg_dir/retry-malformed.json")"
check "migrate: an unclosed scan header leaves Noo-Noo retryable" "~/forest 0" \
  "$(json '",".join(j["roots"])' <"$mg_home/core/rules.json") $(mg_pref core.migrated | grep -c 'noonoo =')"

printf '%s\n' '[scan]' 'roots = ["~/noonoo", "~/forest"]' '[worktrees]' 'roots = ["~/noonoo-worktrees"]' >"$mg_retry_cfg"
printf '%s\n' '{"roots":"~/keep"}' >"$mg_home/core/rules.json"
mg import "$mg_retry_old" >"$mg_dir/retry-blocked.json" 2>"$mg_dir/retry-blocked.err"
check "migrate: an incompatible roots value is kept and Noo-Noo stays retryable" "~/keep 0" \
  "$(json 'j["roots"]' <"$mg_home/core/rules.json") $(mg_pref core.migrated | grep -c 'noonoo =')"

printf '%s\n' '{"roots":["~/forest","~/mine"],"protect":["~/keep"],"_defaults":{"roots":["~/mine"]}}' >"$mg_home/core/rules.json"
mg import "$mg_retry_old" >"$mg_dir/retry-second.json" 2>"$mg_dir/retry-second.err"
check "migrate: repaired scan and worktree roots join the existing roots once" "~/forest,~/mine,~/noonoo,~/noonoo-worktrees" \
  "$(json '",".join(j["roots"])' <"$mg_home/core/rules.json")"
check "migrate: adding Noo-Noo roots preserves other core settings" "~/keep ~/mine" \
  "$(json '",".join(j["protect"])+" "+",".join(j["_defaults"]["roots"])' <"$mg_home/core/rules.json")"
check "migrate: Noo-Noo is marked after its roots are saved" 1 "$(mg_pref core.migrated | grep -c 'noonoo =')"

# ----- No: the person keeps the agent and the apps, and is not asked again -----
mg_home="$mg_dir/new-no"; mkdir -p "$mg_home/migrate-fake"; echo 0 >"$mg_home/migrate-fake/lid"
: >"$mg_dir/asked-no.log"
mg import "$mg_old" >/dev/null 2>&1
(MIGRATE_AGENT_STATUS=2 mg followup "$mg_old" no "$mg_dir/asked-no.log") >"$mg_dir/follow-no.json" 2>/dev/null
check "migrate: an override that is already off is left alone" "already off" "$(json 'j["insomnia.lid"]["state"]' <"$mg_dir/follow-no.json")"
check "migrate: and no lid command runs" no "$([ -s "$mg_home/migrate-fake/log" ] && echo yes || echo no)"
check "migrate: on no the agent and the apps stay" "kept kept,kept,kept" \
  "$(json 'j["noonoo.agent"]["state"] + " " + ",".join(a["state"] for a in j["apps"])' <"$mg_dir/follow-no.json")"
check "migrate: the LocoHost and Insomnia apps are still there" "yes yes" \
  "$([ -d "$mg_old/Applications/LocoHost.app" ] && echo yes || echo no) $([ -d "$mg_old/Applications/Insomnia.app" ] && echo yes || echo no)"
(MIGRATE_AGENT_STATUS=2 mg followup "$mg_old" yes "$mg_dir/asked-no.log") >/dev/null 2>&1
check "migrate: no is asked once too" 2 "$(grep -c . "$mg_dir/asked-no.log")"

# ----- D3: the app asks nobody. Each part keeps a way back, so the answer is yes, and what stayed is a notice -----
mg_home="$mg_dir/new-unasked"; mkdir -p "$mg_home/migrate-fake"; echo 0 >"$mg_home/migrate-fake/lid"
mg import "$mg_old" >/dev/null 2>&1
(MIGRATE_AGENT_STATUS=1 perl -e 'alarm shift; exec @ARGV' 60 env MINMACS_HOME="$mg_home" MINMACS_INSOMNIA_CMD="$ROOT/test/migrate/fakecmd.sh" \
  MINMACS_LAUNCHCTL_CMD="$ROOT/test/migrate/fakecmd.sh" sandbox-exec -p "$mg_profile" "$mg_tool" followup-unasked "$mg_old" </dev/null) >"$mg_dir/follow-unasked.json" 2>/dev/null
check "D3: the unasked follow-up ends on its own, within a minute" 0 "$?"
check "D3: it moves the agent and the old apps to the Trash, asking nobody" "removed trashed,trashed,trashed" \
  "$(json 'j["noonoo.agent"]["state"] + " " + ",".join(a["state"] for a in j["apps"])' <"$mg_dir/follow-unasked.json")"
check "D3: each record says the move from the old apps did it, not a person" "migration migration migration" \
  "$(for mg_rid in $(json '" ".join(a["rid"] for a in j["apps"])' <"$mg_dir/follow-unasked.json"); do mg record "$mg_rid" | json 'j["by"]'; done | xargs)"
mg_ok=""
for mg_rid in $(json '" ".join([a["rid"] for a in j["apps"]] + [j["noonoo.agent"]["rid"]])' <"$mg_dir/follow-unasked.json"); do mg_ok="$mg_ok $(mg restore "$mg_rid")"; done
check "D3: and Undo puts each back" " ok ok ok ok" "$mg_ok"
# A Trash that cannot take them: what stayed is one row of the log's notice table.
mg_home="$mg_dir/new-unasked-fail"; mkdir -p "$mg_home/migrate-fake"; echo 0 >"$mg_home/migrate-fake/lid"; : >"$mg_home/Trash"
mg import "$mg_old" >/dev/null 2>&1
(MIGRATE_AGENT_STATUS=1 perl -e 'alarm shift; exec @ARGV' 60 env MINMACS_HOME="$mg_home" MINMACS_INSOMNIA_CMD="$ROOT/test/migrate/fakecmd.sh" \
  MINMACS_LAUNCHCTL_CMD="$ROOT/test/migrate/fakecmd.sh" sandbox-exec -p "$mg_profile" "$mg_tool" followup-unasked "$mg_old" </dev/null) >"$mg_dir/follow-fail-unasked.json" 2>/dev/null
check "D3: with a Trash that takes nothing the apps stay" "failed,failed,failed" "$(json '",".join(a["state"] for a in j["apps"])' <"$mg_dir/follow-fail-unasked.json")"
check "D3: and what stayed is one notice, with no alert" "1 Some Old Apps Stayed" \
  "$(sqlite3 "$mg_home/minmacs.sqlite" "SELECT COUNT(*) FROM rows WHERE tbl='notice';") $(sqlite3 "$mg_home/minmacs.sqlite" "SELECT json_extract(body, '$.title') FROM rows WHERE tbl='notice';")"
check "D3: the old apps are still in place" "yes yes yes" "$(for a in LocoHost WorkForest Insomnia; do [ -d "$mg_old/Applications/$a.app" ] && echo yes || echo no; done | xargs)"

# ----- A lid the old lid mode never set, and a failed write -----
mg_home="$mg_dir/new-other"; mkdir -p "$mg_home/migrate-fake" "$mg_dir/other/Library/Preferences"; echo 1 >"$mg_home/migrate-fake/lid"
printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>insomnia.lid</key><false/></dict></plist>\n' \
  >"$mg_dir/other/Library/Preferences/no.guerrilla.insomnia.plist"
mg followup "$mg_dir/other" no >"$mg_dir/follow-other.json" 2>/dev/null
check "migrate: an override another tool set stays on" "lid mode was off 1" \
  "$(json 'j["insomnia.lid"]["state"]' <"$mg_dir/follow-other.json") $(cat "$mg_home/migrate-fake/lid")"
mg_home="$mg_dir/new-runs"; mkdir -p "$mg_home/migrate-fake"; echo 1 >"$mg_home/migrate-fake/lid"
mkdir -p "$mg_dir/lid-home/Library/Preferences"; cp test/migrate/legacy/prefs/no.guerrilla.insomnia.plist "$mg_dir/lid-home/Library/Preferences/"
(MIGRATE_RUNNING=no.guerrilla.insomnia mg followup "$mg_dir/lid-home" no) >"$mg_dir/follow-runs.json" 2>/dev/null
check "migrate: while Insomnia.app runs it keeps its override" "waits 1" \
  "$(json 'j["insomnia.lid"]["state"]' <"$mg_dir/follow-runs.json") $(cat "$mg_home/migrate-fake/lid")"
mg_home="$mg_dir/new-fail"; mkdir -p "$mg_home/migrate-fake"; echo 1 >"$mg_home/migrate-fake/lid"; touch "$mg_home/migrate-fake/fail"
mg followup "$mg_dir/lid-home" no >"$mg_dir/follow-fail.json" 2>/dev/null
check "migrate: a refused write waits for the next launch" waits "$(json 'j["insomnia.lid"]["state"]' <"$mg_dir/follow-fail.json")"
rm -f "$mg_home/migrate-fake/fail"
mg followup "$mg_dir/lid-home" no >"$mg_dir/follow-fail2.json" 2>/dev/null
check "migrate: and the next launch turns it off" "off 0" "$(json 'j["insomnia.lid"]["state"]' <"$mg_dir/follow-fail2.json") $(cat "$mg_home/migrate-fake/lid")"
check "migrate: through the one pmset command, and nothing touches the sudoers rule" "/usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0" \
  "$(sort -u "$mg_home/migrate-fake/log")"
mg_lidrid=$(json 'j["insomnia.lid"]["rid"]' <"$mg_dir/follow-fail2.json")
check "migrate: the lid write has an undo record" "lid insomnia done guard" "$(mg record "$mg_lidrid" | json '"%s %s %s %s" % (j["kind"], j["expert"], j["state"], j["by"])')"

# ----- The support folder 1.2 left, as the support folder of 2.0 -----
# 1.2 kept rules.json and rules.json.lock at the top of the same folder 2.0 uses. The import runs there while another
# thread serves and stops core.sock, and a third makes folders, as at the app's first start. Once core.sock was bound
# under a process-wide umask of 0177, and a folder another thread made in that moment was born 0600, with no x bit.
mg_v12="$mg_dir/v12"; mg_v12s="$mg_v12/Library/Application Support/MinMacs"
mkdir -p "$mg_v12/Library/Preferences" "$mg_v12s"
cp test/store/legacy/minmacs/rules.json "$mg_v12s/rules.json"; : >"$mg_v12s/rules.json.lock"
chmod 644 "$mg_v12s/rules.json" "$mg_v12s/rules.json.lock"
# Put both socket fixtures directly under the unique test home. With macOS's
# default TMPDIR, even migrate<pid>/s/core.sock can exceed sun_path's 104 bytes.
mg_home="$MINMACS_HOME_P/mg-s"; ln -s "$mg_v12s" "$mg_home"
mg import-serve "$mg_v12" 150 >"$mg_dir/v12.out" 2>"$mg_dir/v12.err"
check "migrate: 1.2's folder: the import beside core.sock runs" 0 "$?"
check "migrate: 1.2's folder: 1.2's rules come over" yes "$([ -s "$mg_v12s/minmacs/rules.json" ] && echo yes || echo no)"
check "migrate: 1.2's folder: core.sock is 0600 and answers" "socket 600 answers" "$(cat "$mg_dir/v12.out")"
check "migrate: 1.2's folder: every folder made is 0700 or 0755, none without x" "" \
  "$(find "$mg_v12s" -type d -exec stat -f '%Lp %N' {} + | grep -vE '^(700|755) ' | head -3)"
check "migrate: 1.2's folder: it made folders to check" yes "$([ "$(find "$mg_v12s/race" -type d | grep -c .)" -gt 500 ] && echo yes || echo no)"
check "migrate: 1.2's folder: no folder of the socket is left" "" "$(ls -a "$mg_v12s" | grep -E '^\.s[0-9]+$')"
check "migrate: 1.2's files stay as they were" "644 644" "$(stat -f '%Lp' "$mg_v12s/rules.json") $(stat -f '%Lp' "$mg_v12s/rules.json.lock")"
# A process-wide umask change can race other threads in MinMacs.app. Rev 3 §3 L82 requires
# standalone minmacsd and minmacs-act to set umask(077) at startup, before it starts any threads.
check "migrate: nothing in MinMacs.app sets the umask" 0 \
  "$(grep -rn 'umask(' Sources | grep -Ev '^Sources/(Daemon/minmacsd_main\.c|Actor/minmacs_act_main\.m):' | grep -v '^[^:]*:[0-9]*: *//' | grep -c .)"

# ----- The repair at Core's start -----
# A test home with the folder the owner's Mac had, core at 0600, an expert folder and core/trashed at 0600 below it, a
# 0600 folder of another user's, a link to a 0600 folder, and what a recovery folder saved, at 0600, which is the
# person's. Only MinMacs's own real folders are set, to 0700, and one notice says so; a second start finds nothing.
mg_home="$mg_dir/repair"; mkdir -p "$mg_home/core/trashed" "$mg_home/noonoo/recovery/r1/saved" "$mg_home/others" "$mg_dir/linked" "$mg_home/locohost"
chmod 600 "$mg_home/noonoo/recovery/r1/saved" "$mg_home/others" "$mg_dir/linked"
ln -s "$mg_dir/linked" "$mg_home/link"
chmod 600 "$mg_home/core/trashed"; chmod 600 "$mg_home/core"; chmod 600 "$mg_home/locohost"
mg repair >"$mg_dir/repair.json" 2>"$mg_dir/repair.err"
check "migrate: repair: the 0600 folders of MinMacs's own are set, the parent first" "core,core/trashed,locohost" \
  "$(json '",".join(j["first"])' <"$mg_dir/repair.json")"
check "migrate: repair: to 0700" "700 700 700" "$(stat -f '%Lp' "$mg_home/core") $(stat -f '%Lp' "$mg_home/core/trashed") $(stat -f '%Lp' "$mg_home/locohost")"
check "migrate: repair: another user's folder, a link's folder and what a recovery folder saved stay 0600" "600 600 600" \
  "$(stat -f '%Lp' "$mg_home/others") $(stat -f '%Lp' "$mg_dir/linked") $(stat -f '%Lp' "$mg_home/noonoo/recovery/r1/saved")"
check "migrate: repair: the link stays a link" yes "$([ -L "$mg_home/link" ] && echo yes || echo no)"
check "migrate: repair: a second start finds nothing to set" "" "$(json '",".join(j["second"])' <"$mg_dir/repair.json")"
check "migrate: repair: one notice, which names the folders" "1 MinMacs Opened Its Own Folders Again Its folders core, core/trashed and locohost had lost the owner's permission to open them, so nothing could be written there. MinMacs set them to 0700 again." \
  "$(json '"%d %s" % (len(j["notices"]), j["notices"][0])' <"$mg_dir/repair.json")"
mg_home="$mg_dir/repair-ok"; mkdir -p "$mg_home/core/trashed"; chmod 755 "$mg_home/core"
mg repair >"$mg_dir/repair-ok.json" 2>/dev/null
check "migrate: repair: folders that open are left as they are, and say nothing" "0 0 755" \
  "$(json '"%d %d" % (len(j["first"]), len(j["notices"]))' <"$mg_dir/repair-ok.json") $(stat -f '%Lp' "$mg_home/core")"
check "migrate: Core's store queue checks M0 before repairing folders, before any other work" yes \
  "$(awk '/dispatch_async\(MMQueue\(@"core", @"store"/ { store=1; next }
          !store || /^[[:space:]]*(\/\/|$)/ { next }
          store == 1 && /if \(!MMLegacyEffectsAllowed\(\)\) return;/ { store=2; next }
          { if (store == 2 && /MMRepairedOwnFolders\(MMRepairOwnFolders\(\)\);/) print "yes"; exit }' Sources/Core/MMCore.m)"

# ----- A umask the process inherited, issue #179 -----
# The app or the CLI may start under a umask that takes the owner's bits, such as 0177 from a shell. Every folder of
# MinMacs's own is still made with the owner's rwx, so the Trash list is written, a move to the Trash goes through, and
# core.sock answers. Nothing here sets the umask in Core: the tool takes it as a parent would pass it on.
mg_home="$MINMACS_HOME_P/mg-u"; mkdir -p "$mg_dir/u-items"; echo one >"$mg_dir/u-items/a.txt"
mg trash-start 0177 "$mg_dir/u-items/a.txt" >"$mg_dir/u.json" 2>"$mg_dir/u.err"
check "migrate: umask 0177: the Trash list can be written" "" "$(json 'j["before"]' <"$mg_dir/u.json")"
check "migrate: umask 0177: a move to the Trash goes through and is listed" "moved a.txt listed 1 gone" \
  "$(json 'j["move"]' <"$mg_dir/u.json") $([ -e "$mg_dir/u-items/a.txt" ] && echo left || echo gone)"
check "migrate: umask 0177: core.sock answers" answers "$(json 'j["socket"]' <"$mg_dir/u.json")"
check "migrate: umask 0177: every folder it made has the owner's rwx" "" \
  "$(find "$mg_home" -type d -exec stat -f '%Lp %N' {} + | grep -vE '^7[0-7][0-7] ' | head -3)"
check "migrate: umask 0177: and is 0700, so the umask still holds the rest" "" \
  "$(find "$mg_home" -type d -exec stat -f '%Lp %N' {} + | grep -vE '^700 ' | head -3)"
check "migrate: umask 0177: it made the folders to check" yes \
  "$([ -d "$mg_home/core/trashed" ] && [ -d "$mg_home/Trash" ] && echo yes || echo no)"
mg_home="$mg_dir/u022"; mkdir -p "$mg_dir/u022-items"; echo one >"$mg_dir/u022-items/a.txt"
mg trash-start 022 "$mg_dir/u022-items/a.txt" >"$mg_dir/u022.json" 2>/dev/null
check "migrate: umask 022: folders are 0755 as before, core/trashed 0700" "755 755 700" \
  "$(stat -f '%Lp' "$mg_home") $(stat -f '%Lp' "$mg_home/core") $(stat -f '%Lp' "$mg_home/core/trashed")"
check "migrate: nothing in Core makes a support folder past MMMakeFolders" "" \
  "$(grep -rn 'createDirectoryAtPath' Sources/Core/Store Sources/Core/Runtime Sources/Core/Review | head -3)"
# Act makes folders with mkdir, mkdirat and Foundation too: each is MMMakeFolders, or is followed within two lines by
# MMOwnerOpensMadeFolder, or asks for 0700 itself, as the Trash list does. Code only a test build has is left out.
check "migrate: nothing in Act makes a folder past MMMakeFolders or MMOwnerOpensMadeFolder" "" \
  "$(awk '
    FNR == 1 { if (n) print at; n = 0; t = 0 }
    /^#(ifdef[ \t]+MM_TESTS|if[ \t]+defined\(MM_TESTS\))/ { t = 1 }
    /^#(else|endif)/ { t = 0 }
    n && /MMOwnerOpensMadeFolder/ { n = 0 }
    n { if (--n == 0) print at }
    !t && /createDirectoryAt(Path|URL)|mkdtemp\(|(^|[^A-Za-z_])mkdir(at)?\(/ && !/MMOwnerOpensMadeFolder|NSFilePosixPermissions: @0700/ {
      if (n) print at; at = FILENAME ":" FNR; n = 2 }
    END { if (n) print at }' Sources/Core/Act/*.m | head -3)"

# A put-back under umask 0177 into folders of the person's that are gone: each is made again 0700, not 0600, so the
# file it puts back can be read.
mg_home="$mg_dir/pb"; mkdir -p "$mg_dir/pb-items/p/q"; echo one >"$mg_dir/pb-items/p/q/a.txt"; mg_pb_mode=$(stat -f '%Lp' "$mg_dir/pb-items")
mg put-back 0177 "$mg_dir/pb-items" p/q/a.txt >"$mg_dir/pb.json" 2>"$mg_dir/pb.err"
check "migrate: umask 0177: a put-back into gone folders goes through and the file reads back" "moved|one" \
  "$(json '"%s|%s%s" % (j["trash"], j.get("restore", ""), j.get("text", ""))' <"$mg_dir/pb.json")"
check "migrate: umask 0177: the folders it made again are 0700" "700 700" \
  "$(stat -f '%Lp' "$mg_dir/pb-items/p") $(stat -f '%Lp' "$mg_dir/pb-items/p/q")"
check "migrate: the folder above, which was there, is left as it was" "$mg_pb_mode" "$(stat -f '%Lp' "$mg_dir/pb-items")"

# A folder a build before #180 left at 0600: Core's start sets it back, and the Trash move that was refused goes through.
mg_home="$mg_dir/u-old"; mkdir -p "$mg_home/core" "$mg_dir/u-old-items"; chmod 600 "$mg_home/core"; echo one >"$mg_dir/u-old-items/a.txt"
mg trash-start 022 "$mg_dir/u-old-items/a.txt" repair >"$mg_dir/u-old.json" 2>"$mg_dir/u-old.err"
check "migrate: a 0600 core: before the repair the Trash list is named as unwritable" \
  "MinMacs could not write its own list of what it sends to the Trash, so the item stays where it is" "$(json 'j["before"]' <"$mg_dir/u-old.json")"
check "migrate: a 0600 core: and the move is refused, so the item stays where it is" \
  "MinMacs could not write its own list of what it sends to the Trash, so the item stays where it is" "$(json 'j["first"]' <"$mg_dir/u-old.json")"
check "migrate: a 0600 core: the repair sets core" core "$(json '",".join(j["fixed"])' <"$mg_dir/u-old.json")"
check "migrate: a 0600 core: after it the list can be written and the move goes through" "| moved a.txt listed 1 gone 700" \
  "$(json 'j["after"]' <"$mg_dir/u-old.json")| $(json 'j["move"]' <"$mg_dir/u-old.json") $([ -e "$mg_dir/u-old-items/a.txt" ] && echo left || echo gone) $(stat -f '%Lp' "$mg_home/core")"

# ----- The app -----
mg_home="$mg_dir/probe-home"
check "migrate: only the real app migrates, never a test home" "yes no no" "$(mg wanted)"
check "migrate: Info.plist adds the insomnia scheme" insomnia \
  "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleURLTypes:0:CFBundleURLSchemes:2' "$APP/Contents/Info.plist" 2>/dev/null)"
check "migrate: insomnia:// goes to the Insomnia expert" "expert insomnia" "$(mg route 'insomnia://lid-off')"
check "migrate: the shell runs the follow-up off main, asking nobody" 1 "$(grep -c 'MMMigrateFollowUpUnasked(nil)' Sources/Shell/MMShell.m)"
check "D3: the shell shows no alert for the migration" 0 "$(grep -cE 'NSAlert|runModal' Sources/Shell/MMShell.m)"
check "migrate: the shell skips it in a test home and headless" 1 "$(grep -c '!self.headless && MMMigrateWanted' Sources/Shell/MMShell.m)"
check "migrate: nothing in the migration deletes a file for good" 0 \
  "$(grep -nE 'removeItemAt|unlink\(|rmdir\(|emptyTrash|rm -rf' Sources/Core/Store/MMMigrate.m | grep -c .)"
check "migrate: the release binary has no agent status fake" 0 "$(nm "$BIN" 2>/dev/null | grep -c MMUseNooNooAgentStatus)"
check "migrate: the release binary has no folder owner fake" 0 "$(nm "$BIN" 2>/dev/null | grep -c MMUseFolderOwner)"

MINMACS_HOME="$mg_saved_home"
