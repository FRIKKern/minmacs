# Issue #15: Core Know. The registry, sessions, Where, MMRun and the fact cache. Sourced by test.sh.
# Fixtures only: fake agents from tools/fakeagent.c, fake session files and a fake Codex home under the agent homes
# test.sh sets, a fake pi home, and fake cmux and tmux CLIs. Every pid this section starts goes in procs.
# test/know/knowtool.m links all of Sources/Core, so every sample comes from the real Senses pass.

K="$MINMACS_HOME/know"
mkdir -p "$K/bin" "$K/proj/sub" "$CLAUDE_CONFIG_DIR/sessions" "$CLAUDE_CONFIG_DIR/projects/fixture" "$CODEX_HOME"
K=$(cd "$K" && pwd -P); testpath "$K"
KT="$K/knowtool"
clang -fobjc-arc -O1 -Wall -Wextra -Wno-unused-parameter -mmacosx-version-min=14.0 -DMM_TESTS -ISources \
  $(find Sources/Core -name '*.m' | LC_ALL=C sort) test/know/*.m -framework Cocoa -framework IOKit -framework UserNotifications \
  -lsqlite3 -o "$KT" >"$K/clang.log" 2>&1
check "the Know tool builds" 0 "$?"
check "the Know sources have no warnings under -Wextra" 0 "$(grep -c 'warning:' "$K/clang.log")"
"$KT" resilience
check "the Know resilience checks pass" 0 "$?"
# The fixtures run under names of their own, so nothing else that looks for a fakeagent can reach them.
# Other runs on this Mac start fake agents too, so the names carry this run's pid and stay under 16 characters.
KA="mmka$$"; KH="mmkh$$"; KC="mmkc$$"
clang -O1 tools/fakeagent.c -o "$K/bin/$KA" && clang -O1 tools/fakehost.c -o "$K/bin/$KH"
check "the fake agent and host build" 0 "$?"
cp "$K/bin/$KA" "$K/bin/$KC"
FAKE="$K/bin/$KA"; FHOST="$K/bin/$KH"
# The fixture rows of tools/fixtures and test/know/rows, with the process names changed to match.
python3 - "$K/rows" "$KA" "$KH" <<'PYEOF'
import glob, os, sys
for src in glob.glob("tools/fixtures/*.json") + glob.glob("tools/fixtures/*/*.json") + glob.glob("test/know/rows/*/*.json"):
    rel = os.path.relpath(src, "tools/fixtures") if src.startswith("tools/") else os.path.relpath(src, "test/know/rows")
    dst = os.path.join(sys.argv[1], rel)
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    open(dst, "w").write(open(src).read().replace('"fakeagent"', '"%s"' % sys.argv[2]).replace('"fakehost"', '"%s"' % sys.argv[3]))
PYEOF
R="$K/rows"
check "the renamed fixture rows pass the validator" 0 "$(python3 tools/validate_row.py "$R"/*.json "$R"/*/*.json >/dev/null; echo $?)"
mkdir -p "$K/badrows"; echo '[]' >"$K/badrows/a-list.json"; echo '{}' >"$K/badrows/b-next.json"
vout=$(python3 tools/validate_row.py "$K/badrows/a-list.json" "$K/badrows/b-next.json" 2>&1); vrc=$?
check "the validator prints FAIL for a row that is a list" 1 "$(printf '%s\n' "$vout" | grep -c '^FAIL .*a-list.json')"
check "the validator goes on to the next row after a list" 1 "$(printf '%s\n' "$vout" | grep -c 'b-next.json')"
check "the validator exits 1 with no traceback on a list row" "1 0" "$vrc $(printf '%s\n' "$vout" | grep -c Traceback)"
# A source that is a plain string, or evidence that is a number, must fail without a traceback.
mkdir -p "$K/badrows/src"
echo '{"id":"a-strsrc","confidence":"verified-locally","sources":["x",{"kind":"doc","evidence":5}]}' >"$K/badrows/src/a-strsrc.json"
echo '{}' >"$K/badrows/src/b-next.json"
sout=$(python3 tools/validate_row.py "$K/badrows/src/a-strsrc.json" "$K/badrows/src/b-next.json" 2>&1); src=$?
check "the validator prints FAIL for a string source and number evidence" "1 1" \
  "$(printf '%s\n' "$sout" | grep -c '^FAIL .*a-strsrc.json') $(printf '%s\n' "$sout" | grep -c 'every source needs evidence')"
check "the validator goes on to the next row after a string source" 1 "$(printf '%s\n' "$sout" | grep -c 'b-next.json')"
check "the validator exits 1 with no traceback on a string source" "1 0" "$src $(printf '%s\n' "$sout" | grep -c Traceback)"
# Python counts a bool as an int, so a floor_percent of true must still fail where the schema wants a number.
mkdir -p "$K/badrows/bool"
sed 's/"floor_percent": 0/"floor_percent": true/' test/know/rows/cpu/fake-cpu.json >"$K/badrows/bool/fake-cpu.json"
bout=$(python3 tools/validate_row.py "$K/badrows/bool/fake-cpu.json" 2>&1); brc=$?
check "the validator fails a row with true for a number" "1 1" \
  "$brc $(printf '%s\n' "$bout" | grep -c 'floor_percent: expected number')"
# NaN or Infinity is not JSON: MinMacs's NSJSONSerialization skips the row, so the validator must fail it too.
mkdir -p "$K/badrows/nan"
python3 -c "import json,sys; r=json.load(open(sys.argv[1])); r['working_signals'][0]['within_seconds']=float('nan'); json.dump(r, open(sys.argv[2],'w'))" \
  "$R/fake-agent.json" "$K/badrows/nan/fake-agent.json"
nout=$(python3 tools/validate_row.py "$K/badrows/nan/fake-agent.json" 2>&1); nrc=$?
check "the validator fails a row with NaN, which is not JSON" "1 1 0" \
  "$nrc $(printf '%s\n' "$nout" | grep -c 'not JSON: NaN is not allowed') $(printf '%s\n' "$nout" | grep -c Traceback)"
# 1e400 is valid JSON text, but Python reads it as infinity and NSJSONSerialization fails on it, so MinMacs skips the row.
mkdir -p "$K/badrows/inf"
python3 -c "import json,sys; r=json.load(open(sys.argv[1])); r['working_signals'][0]['within_seconds']=7; open(sys.argv[2],'w').write(json.dumps(r).replace('\"within_seconds\": 7', '\"within_seconds\": -1e400'))" \
  "$R/fake-agent.json" "$K/badrows/inf/fake-agent.json"
iout=$(python3 tools/validate_row.py "$K/badrows/inf/fake-agent.json" 2>&1); irc=$?
check "the validator fails a row with a number out of range" "1 1 0" \
  "$irc $(printf '%s\n' "$iout" | grep -c 'not JSON: -1e400 is out of range') $(printf '%s\n' "$iout" | grep -c Traceback)"
# An integer, with no fraction or exponent, is read apart from 1e400: NSJSONSerialization makes it an NSDecimalNumber
# and fails at 2^128 * 10^127 or more, about 3.4e165, which Python's json reads as an int. MinMacs skips that row, so
# the validator must fail it too, and pass a row whose integer is just under the limit, which MinMacs reads.
mkdir -p "$K/badrows/bigint" "$K/bigint-ok"
bigint() { python3 -c "import json,sys; r=json.load(open(sys.argv[1])); r['working_signals'][0]['within_seconds']=int(sys.argv[3]); json.dump(r, open(sys.argv[2],'w'))" \
  "$R/fake-agent.json" "$1/fake-agent.json" "$(python3 -c "print($2)")"; }
bigint "$K/badrows/bigint" '2**128 * 10**127'
bigint "$K/bigint-ok" '-(2**128 * 10**127 - 1)'
gout=$(python3 tools/validate_row.py "$K/badrows/bigint/fake-agent.json" 2>&1); grc=$?
check "the validator fails a row with an integer out of NSJSONSerialization's range" "1 1 0" \
  "$grc $(printf '%s\n' "$gout" | grep -c 'not JSON: the integer 340282366920... of 166 digits is out of range') $(printf '%s\n' "$gout" | grep -c Traceback)"
check "the validator passes a row with an integer just under that range" 0 \
  "$(python3 tools/validate_row.py "$K/bigint-ok/fake-agent.json" >/dev/null 2>&1; echo $?)"
# A typo in a working signal must fail, or the registry quietly falls back to its defaults.
mkdir -p "$K/badrows/typo"
python3 -c "import json,sys; r=json.load(open(sys.argv[1])); r['working_signals'][0]['within_second']=5; json.dump(r, open(sys.argv[2],'w'))" \
  "$R/fake-agent.json" "$K/badrows/typo/fake-agent.json"
tout=$(python3 tools/validate_row.py "$K/badrows/typo/fake-agent.json" 2>&1); trc=$?
check "the validator fails a working signal with an unknown key" "1 1" \
  "$trc $(printf '%s\n' "$tout" | grep -c 'unknown key within_second')"
# Two equal keys: Python's json keeps the last, MinMacs's NSJSONSerialization the first, so the validator would pass a
# row MinMacs reads otherwise. Here the first confidence is not in the enum and the last is.
mkdir -p "$K/badrows/dup"
python3 -c "import json,sys; r=json.load(open(sys.argv[1])); t=json.dumps(r); open(sys.argv[2],'w').write('{\"confidence\": \"bogus\", ' + t[1:])" \
  "$R/fake-agent.json" "$K/badrows/dup/fake-agent.json"
dout=$(python3 tools/validate_row.py "$K/badrows/dup/fake-agent.json" 2>&1); drc=$?
check "the validator fails a row with a duplicate key" "1 1 0" \
  "$drc $(printf '%s\n' "$dout" | grep -c "not JSON: duplicate key 'confidence'") $(printf '%s\n' "$dout" | grep -c Traceback)"
# "\ud800" is a lone surrogate: Python's json reads it into a string, NSJSONSerialization fails on it, so MinMacs skips
# the row. Here it sits in a process name, a string in a list, which no object hook sees.
mkdir -p "$K/badrows/surrogate"
python3 -c "import json,sys; r=json.load(open(sys.argv[1])); r['surfaces'][0]['process']['names']=['fake\ud800']; json.dump(r, open(sys.argv[2],'w'))" \
  "$R/fake-agent.json" "$K/badrows/surrogate/fake-agent.json"
uout=$(python3 tools/validate_row.py "$K/badrows/surrogate/fake-agent.json" 2>&1); urc=$?
check "the validator fails a row with a lone surrogate" "1 1 0" \
  "$urc $(printf '%s\n' "$uout" | grep -c 'not JSON: lone surrogate') $(printf '%s\n' "$uout" | grep -c Traceback)"
# A session id from argv is a name, never a pattern or a path, in the reference probe as in MMRegistry's
# LiteralSessionID: `claude --resume '*'` must not read another session's transcript as its own.
mkdir -p "$K/transcripts/p"; : >"$K/transcripts/p/real.jsonl"
check "the reference probe reads a transcript only by a literal session id" "real:yes *:no ?eal:no [r]eal:no ../p/real:no ..:no :no" \
  "$(python3 -I -B - "$PWD/tools" "$K/transcripts" <<'PYEOF'
import sys; sys.path.insert(0, sys.argv[1]); import agents_probe
row = {"session_store": {"per_session": sys.argv[2] + "/*/{session_id}.jsonl"}}
print(" ".join("%s:%s" % (s, "no" if agents_probe.transcript_age(row, s)[0] is None else "yes")
               for s in ("real", "*", "?eal", "[r]eal", "../p/real", "..", "")))
PYEOF
)"
# Only a regular file is a transcript, in the reference probe as in MMRegistry's TranscriptAge: a dangling link or a
# folder the per_session glob matches is skipped, and the probe neither crashes nor counts the folder as written.
mkdir -p "$K/transcripts/q/folder.jsonl"; : >"$K/transcripts/q/file.jsonl"
ln -s "$K/transcripts/q/gone" "$K/transcripts/q/dangling.jsonl"
check "the reference probe skips a dangling link and a folder where a transcript should be" "file:yes dangling:no folder:no" \
  "$(python3 -I -B - "$PWD/tools" "$K/transcripts" <<'PYEOF' 2>&1
import sys; sys.path.insert(0, sys.argv[1]); import agents_probe
row = {"session_store": {"per_session": sys.argv[2] + "/q/{session_id}.jsonl"}}
print(" ".join("%s:%s" % (s, "no" if agents_probe.transcript_age(row, s)[0] is None else "yes")
               for s in ("file", "dangling", "folder")))
PYEOF
)"
# The reference probe writes a project under the home with ~, as MMInvestigate's Tilde: a sibling folder whose name
# starts with the home's, or the home's path again deeper down, is not the home.
check "the reference probe shortens only the home and paths inside it to ~" "~ ~/p /h/mmbobby/p /x/h/mmbob/p ~/a/h/mmbob" \
  "$(HOME=/h/mmbob python3 -I -B - "$PWD/tools" <<'PYEOF'
import sys; sys.path.insert(0, sys.argv[1]); import agents_probe
print(" ".join(agents_probe.tilde(p) for p in ("/h/mmbob", "/h/mmbob/p", "/h/mmbobby/p", "/x/h/mmbob/p", "/h/mmbob/a/h/mmbob")))
PYEOF
)"
# CLAUDE_CONFIG_DIR and CODEX_HOME move ~/.claude/ and ~/.codex/ in a row's presence and per_session globs, in the
# reference probe as in MMRegistry's AgentPath; unset or empty, the home's own folder is read.
mkdir -p "$K/moved/home/.claude/projects/q" "$K/moved/claude/projects/p" "$K/moved/codex/sessions"
: >"$K/moved/claude/projects/p/real.jsonl"; : >"$K/moved/home/.claude/projects/q/old.jsonl"
check "the reference probe reads a moved Claude or Codex home where CLAUDE_CONFIG_DIR and CODEX_HOME put it" \
  "real:yes old:no codex:present nothing:absent | real:no old:yes codex:absent" \
  "$(HOME="$K/moved/home" CLAUDE_CONFIG_DIR="$K/moved/claude" CODEX_HOME="$K/moved/codex" python3 -I -B - "$PWD/tools" <<'PYEOF'
import os, sys; sys.path.insert(0, sys.argv[1]); import agents_probe
row = {"session_store": {"per_session": "~/.claude/projects/*/{session_id}.jsonl"}}
seen = lambda: ["%s:%s" % (s, "no" if agents_probe.transcript_age(row, s)[0] is None else "yes") for s in ("real", "old")]
there = lambda name, p: "%s:%s" % (name, "absent" if agents_probe.row_absent({"presence": [p]}) else "present")
out = seen() + [there("codex", "~/.codex/sessions"), there("nothing", "~/.claude/nothing")]
os.environ["CLAUDE_CONFIG_DIR"] = ""; del os.environ["CODEX_HOME"]
print(" ".join(out + ["|"] + seen() + [there("codex", "~/.codex/sessions")]))
PYEOF
)"
# A transcript dated after now is no write, in the reference probe as in MMRegistry, which fires transcript_write only
# for an age from 0 to within_seconds: a clock set back must not keep a session working until the clock catches up.
mkdir -p "$K/transcripts/w"; : >"$K/transcripts/w/now.jsonl"; : >"$K/transcripts/w/later.jsonl"; : >"$K/transcripts/w/old.jsonl"
check "the reference probe counts no transcript write dated after now" "now:yes later:no old:no" \
  "$(python3 -I -B - "$PWD/tools" "$K/transcripts" <<'PYEOF' 2>&1
import os, sys, time; sys.path.insert(0, sys.argv[1]); import agents_probe
w = sys.argv[2] + "/w/"
os.utime(w + "later.jsonl", (time.time() + 3600,) * 2); os.utime(w + "old.jsonl", (time.time() - 3600,) * 2)
row = {"session_store": {"per_session": w + "{session_id}.jsonl"},
       "working_signals": [{"signal": "transcript_write", "within_seconds": 30}]}
surface = {"session_id_args": ["--resume"]}
def fires(sid):
    p = dict(pid=2, cpu=0.0, kids=[], argv=["fake", "--resume", sid])
    return "%s:%s" % (sid, "yes" if agents_probe.signals(row, surface, p, {2: p}, {})[0] else "no")
print(" ".join(fires(s) for s in ("now", "later", "old")))
PYEOF
)"
# An empty string is in no argument, path or assertion name, in the reference probe as in MMRegistry, whose
# containsString: never finds "": a row entry "" must not claim every process, or every sleep assertion, as its own.
check "the reference probe finds an empty path_contains, args_contain or assertion name nowhere" \
  "path:no args:no name:no | path:yes args:yes name:yes" \
  "$(python3 -I -B - "$PWD/tools" <<'PYEOF' 2>&1
import sys; sys.path.insert(0, sys.argv[1]); import agents_probe
p = dict(pid=2, cpu=0.0, kids=[], name="agent", argv=["/opt/mmx/agent", "--go"])
yes = lambda x: "yes" if x else "no"
path = lambda s: yes(agents_probe.matches({"process": {"path_contains": [s]}}, p))
args = lambda s: yes(agents_probe.matches({"process": {"names": ["agent"], "args_contain": [s]}}, p))
name = lambda s: yes(agents_probe.signals({"working_signals": [{"signal": "power_assertion", "name": s}]}, {}, p, {2: p},
                                          {2: ["PreventUserIdleSystemSleep"]})[0])
print("path:%s args:%s name:%s | path:%s args:%s name:%s" % (path(""), args(""), name(""), path("/opt/mmx/"), args("--go"), name("idle")))
PYEOF
)"

# Starts a fixture in the background and adds its pid to procs. The pid lands in $LAST.
start() { "$@" & LAST=$!; procs="$procs $LAST"; }
stop() { kill "$1" 2>/dev/null; wait "$1" 2>/dev/null; }
# The state, signal or why of one pid in `knowtool agents` output.
of() { python3 -c "import json,sys; a=[x for x in json.load(sys.stdin)['agents'] if x['pid']==int(sys.argv[1])]; print(a[0]['$2'] if a else 'absent')" "$1"; }
# Claude Code writes procStart in UTC, so the fixture does too.
pstart() { LC_ALL=C TZ=UTC ps -o lstart= -p "$1" | sed 's/^ *//;s/  */ /g'; }
statusfile() { # pid status [procStart]
  printf '{"pid":%s,"sessionId":"sess-%s","cwd":"%s","startedAt":%s000,"procStart":"%s","version":"2.1.311","kind":"interactive","status":"%s","statusUpdatedAt":%s000}\n' \
    "$1" "$1" "$K/proj" "$(date +%s)" "${3:-$(pstart "$1")}" "$2" "$(date +%s)" >"$CLAUDE_CONFIG_DIR/sessions/$1.json"
}

echo "-- registry rows"
bundled="$APP/Contents/Resources/registry/agents"
valid=0; for r in registry/agents/*.json; do python3 tools/validate_row.py "$r" >/dev/null 2>&1 && valid=$((valid+1)); done
check "the bundle ships every row the validator passes" "$valid" "$(ls "$bundled" | wc -l | tr -d ' ')"
check "MMRegistry loads every bundled row" "$valid" "$("$KT" rows "$bundled" | json "j['count']")"
mkdir -p "$K/userrows"
python3 -c "import json,sys; r=json.load(open(sys.argv[1])); r['name']='Claude Code, user row'; json.dump(r, open(sys.argv[2],'w'))" \
  registry/agents/claude-code.json "$K/userrows/claude-code.json"
check "a user row replaces the bundled row with its id" "claude-code=Claude Code, user row" \
  "$("$KT" rows "$bundled" "$K/userrows" | json "[x for x in j['rows'] if x.startswith('claude-code=')][0]")"
norm() { python3 -c "import os,sys; print(os.path.normpath(sys.argv[1]))" "$1"; }
MH=$(norm "$MINMACS_HOME")
check "the user's rows are read from the support folder" "$MH/registry/agents" "$("$KT" rows | json "__import__('os').path.normpath(j['defaults'][-1])")"
echo '{"id": "broken"' >"$K/userrows/broken.json"
check "a broken row file is skipped" "$((valid))" "$("$KT" rows "$bundled" "$K/userrows" | json "j['count']")"
mkdir -p "$K/skiprows"; cp registry/agents/claude-code.json "$K/skiprows/a-good.json"; echo '{"id": "b-bad"' >"$K/skiprows/b-notjson.json"
python3 -c "import json,sys; r=json.load(open(sys.argv[1])); r['id']='c-nosurf'; del r['surfaces']; json.dump(r, open(sys.argv[2],'w'))" \
  registry/agents/claude-code.json "$K/skiprows/c-nosurfaces.json"
check "know: a row that is not JSON and a row with no surfaces are listed as skipped with why, and the good row still loads" \
  "claude-code | b-notjson.json: it is not JSON, c-nosurfaces.json: it has no surfaces list" \
  "$("$KT" rows "$K/skiprows" | json "' '.join(x.split('=')[0] for x in j['rows']) + ' | ' + ', '.join(j['skipped'])")"

echo "-- working, waiting and idle signals per row, against tools/agents_probe.py"
state() { "$KT" agents --rows "$1" | of "$2" state; }
ref() { python3 tools/agents_probe.py --json --rows "$1" | of "$2" state; }
both() { check "$1" "$2" "$(state "$3" "$4")"; check "  the reference probe agrees" "$2" "$(ref "$3" "$4")"; }
start "$FAKE" --work 8; FA=$LAST; sleep 1
both "a fake agent mid-turn is working" working "$R" "$FA"
check "  its signal is the caffeinate child" caffeinate "$("$KT" agents --rows "$R" | of "$FA" signal)"
sleep 9
both "the fake agent after its turn is idle" idle "$R" "$FA"
check "  with no signal" none "$("$KT" agents --rows "$R" | of "$FA" signal)"
stop "$FA"
check "a fake agent that is gone is not found" absent "$(state "$R" "$FA")"
start "$FAKE"; FA=$LAST; sleep 1
both "presence: a missing path keeps a bare-name match out" absent "$R/presence-missing" "$FA"
both "presence: an existing path lets it through" idle "$R/presence-here" "$FA"
both "no_outside_signal: no signal reads unknown" unknown "$R/unknown" "$FA"
stop "$FA"
start "$FAKE" --work 8 --w self; FA=$LAST; sleep 1
both "caffeinate -w with its own pid counts" working "$R/watch" "$FA"
stop "$FA"
start "$FAKE" --work 8 --w other; FA=$LAST; sleep 1
both "caffeinate -w with another pid does not" idle "$R/watch" "$FA"
stop "$FA"
start "$FHOST" "$FAKE" --work 8; FH=$LAST
# The host starts its agent itself. Wait until it has, so the agent's pid is known and stopped below.
# The host binary runs here for the first time, and a busy Mac can take more than a second to start it.
hosted() { FHA=""; kh_i=0; while [ -z "$FHA" ] && [ $kh_i -lt 100 ]; do FHA=$(pgrep -P "$1" "$KA"); [ -n "$FHA" ] || sleep 0.1; kh_i=$((kh_i+1)); done; }
hosted "$FH"; procs="$procs $FHA"; sleep 1
both "an agent under a host is reported once, as the host" working "$R/host" "$FH"
check "  the host lists the agent it hosts" "fake-agent:working" \
  "$("$KT" agents --rows "$R/host" | python3 -c "import json,sys; a=[x for x in json.load(sys.stdin)['agents'] if x['pid']==$FH][0]; print(','.join('%s:%s' % (h['id'], h['state']) for h in a.get('hosted', [])))")"
# Only this check's two pids count. Any other process on the Mac that matches the fixture rows says nothing about folding.
check "  and the hosted agent is not listed apart" "fake-host:$FH" \
  "$("$KT" agents --rows "$R/host" | json "','.join('%s:%d' % (a['id'], a['pid']) for a in j['agents'] if a['pid'] in ($FH, ${FHA:-0}))")"
sleep 9
both "the host after the hosted turn ended is idle" idle "$R/host" "$FH"
stop "$FH"; stop "$FHA"
start "$FAKE"; FA=$LAST; sleep 1

echo "-- the status file ranks first, TESTS.md question 9"
cpu() { "$KT" agents --rows "$R/cpu" | of "$FA" "$1"; }
check "with no status file the tree CPU signal fires" tree_cpu "$(cpu signal)"
statusfile "$FA" idle
check "status idle with tree CPU over the floor comes out idle" idle "$(cpu state)"
check "  and the status file decided it" status_file "$(cpu signal)"
statusfile "$FA" busy;    check "status busy is working" working "$(cpu state)"
statusfile "$FA" busy "$(LC_ALL=C ps -o lstart= -p "$FA" | sed 's/^ *//;s/  */ /g')"
check "a procStart in local time is read too" status_file "$(cpu signal)"
statusfile "$FA" waiting; check "status waiting is waiting" waiting "$(cpu state)"
statusfile "$FA" shell;   check "status shell is idle with a background shell" "idle:status file shell: idle with a background shell" "$(cpu state):$(cpu why)"
statusfile "$FA" thinking; check "an unknown status word is unknown" unknown "$(cpu state)"
statusfile "$FA" idle "Thu Jan  1 01:00:00 2015"
check "a status file whose procStart is another process is ignored" tree_cpu "$(cpu signal)"
check "the session takes its id from the status file" "sess-$FA" "$(statusfile "$FA" busy; cpu session)"
rm -f "$CLAUDE_CONFIG_DIR/sessions/$FA.json"
# MMRegistry reads a signal's numbers only from an NSNumber, so a wrong-typed one falls back to the default.
mkdir -p "$K/badrows/wrongtype"
python3 -c "import json,sys; r=json.load(open(sys.argv[1])); r['working_signals'][0].update(floor_percent=[3], within_seconds='x'); json.dump(r, open(sys.argv[2],'w'))" \
  "$R/cpu/fake-cpu.json" "$K/badrows/wrongtype/fake-cpu.json"
wout=$("$KT" agents --rows "$K/badrows/wrongtype" 2>/dev/null); wrc=$?
check "an agent row with a list for floor_percent does not crash detection" "0 fake-cpu" \
  "$wrc $(printf '%s' "$wout" | python3 -c "import json,sys; a=[x for x in json.load(sys.stdin)['agents'] if x['pid']==$FA]; print(a[0]['id'] if a else 'absent')" 2>/dev/null)"

echo "-- a state_file waiting signal, shaped as OpenHands's base_state.json"
SFD="$CLAUDE_CONFIG_DIR/statefile-fixture/sf$$"; mkdir -p "$SFD/events"
start "$FAKE" --session "sf$$"; SF=$LAST; sleep 1
sf() { "$KT" within 5 agents --rows "$R/statefile" | of "$SF" "$1"; }
check "with no state file the row's working signal decides" "working:tree_cpu" "$(sf state):$(sf signal)"
printf '{"execution_status": "waiting_for_confirmation", "id": "sf"}\n' >"$SFD/base_state.json"
check "a state file holding the row's waiting value is waiting, over the working signal" \
  "waiting:state_file:state file base_state.json waiting_for_confirmation" "$(sf state):$(sf signal):$(sf why)"
printf '{"execution_status": "running"}\n' >"$SFD/base_state.json"
check "another value leaves the state as before" "working:tree_cpu" "$(sf state):$(sf signal)"
rm -f "$SFD/base_state.json"; mkfifo "$SFD/base_state.json"
check "a state file that is a named pipe is never opened, and the read returns" "working:tree_cpu" "$(sf state):$(sf signal)"
rm -f "$SFD/base_state.json"
stop "$SF"

echo "-- sessions"
TS=$(date -u -v-10M +%Y-%m-%dT%H:%M:%S.000Z)
printf '{"type":"user","cwd":"%s","gitBranch":"fixture-branch","timestamp":"%s","message":{"role":"user","content":"hi"}}\n{"type":"ai-title","aiTitle":"Fixture \\"title\\""}\n' \
  "$K/proj" "$TS" >"$CLAUDE_CONFIG_DIR/projects/fixture/sess-transcript.jsonl"
statusfile "$FA" busy
printf '{"pid":999999,"sessionId":"sess-dead","cwd":"/nowhere","startedAt":1,"procStart":"Thu Jan  1 01:00:00 2015","status":"busy"}\n' >"$CLAUDE_CONFIG_DIR/sessions/999999.json"
mkdir -p "$K/pi/sessions/--fixture--"
printf '{"type":"session","version":3,"id":"pi-uuid-1","timestamp":"%s","cwd":"%s"}\n' "$TS" "$K/proj/sub" >"$K/pi/sessions/--fixture--/2026-10-27T10-00-00-000Z_pi-uuid-1.jsonl"
python3 test/know/codexdb.py "$CODEX_HOME" "$K/proj" completed
export PI_CODING_AGENT_DIR="$K/pi"
S=$("$KT" sessions --pid "$FA" --id sess-transcript --latest-in "$K/proj/sub" --open-at "$(date +%s)" --folders "$K/proj")
sj() { printf '%s' "$S" | json "$1"; }
check "a transcript gives the session, cwd, branch and title" "claude-code|$K/proj|fixture-branch|Fixture \"title\"" \
  "$(sj "'|'.join([j['withID'][k] for k in ('agent','cwd','branch','title')])")"
check "forPid finds the live status file" "sess-$FA|busy|True" "$(sj "'|'.join(str(j['forPid'][k]) for k in ('id','live','stillWorking'))")"
check "a status file whose pid is gone is not live" "0|None" "$(sj "'|'.join(str(x[k]) for x in j['all'] if x['id']=='sess-dead' for k in ('pid','live'))")"
check "the Codex thread is read with immutable=1 when there is no -shm file" "codex|Fixture thread|fixture-branch|completed" \
  "$(sj "'|'.join(str(x[k]) for x in j['all'] if x['id']=='thread-live' for k in ('agent','title','branch','live'))")"
check "  and the fixture left no -shm file" no "$([ -e "$CODEX_HOME/state_5.sqlite-shm" ] && echo yes || echo no)"
# A plain mode=ro open fails on such a file with the SQLite on this Mac (TESTS.md question 10), but works with the
# SQLite on the CI runner. The reader must work either way, so the check above is the one that counts.
check "an archived Codex thread is left out" 0 "$(sj "len([x for x in j['all'] if x['id']=='thread-old'])")"
check "only the fixture's Codex threads are read, from CODEX_HOME" 1 "$(sj "len([x for x in j['all'] if x['agent']=='codex'])")"
check "a pi session comes from PI_CODING_AGENT_DIR" "pi|$K/proj/sub" "$(sj "'|'.join(str(x[k]) for x in j['all'] if x['id']=='pi-uuid-1' for k in ('agent','cwd'))")"
check "latestIn finds the newest session inside a folder" pi-uuid-1 "$(sj "j['latestIn']['id']")"
check "openAt finds a session open now in the folder" "$K/proj" "$(sj "j['openAt']['cwd']")"
check "a read that found sessions names no reason they went unread" "None|None|None" \
  "$(sj "'|'.join(str(j['unread'][k]) for k in ('claude-code','codex','pi'))")"
# Issue #183: a session folder macOS will not open is no silence. The read says why, so an agent's story can say it.
mkdir -p "$K/pi-shut/sessions"; chmod 000 "$K/pi-shut/sessions"
U=$(PI_CODING_AGENT_DIR="$K/pi-shut" "$KT" sessions)
chmod 755 "$K/pi-shut/sessions"
check "a sessions folder macOS will not open says why, and the others say nothing" "macOS did not let MinMacs open its folder|None" \
  "$(printf '%s' "$U" | json "'|'.join(str(j['unread'][k]) for k in ('pi','codex'))")"
U=$(PI_CODING_AGENT_DIR="$K/pi-none" "$KT" sessions)
check "  and a harness that is not here is no fault" None "$(printf '%s' "$U" | json "str(j['unread']['pi'])")"
check "the sessions cache is kept in the support folder" yes "$([ -s "$MINMACS_HOME/sessions.json" ] && echo yes || echo no)"

ks_stamp=$(stat -f '%i %m' "$MINMACS_HOME/sessions.json")
PI_CODING_AGENT_DIR="$K/pi-none" "$KT" sessions >/dev/null
check "an unchanged cold session read keeps the cache inode and mtime" "$ks_stamp" "$(stat -f '%i %m' "$MINMACS_HOME/sessions.json")"

echo "-- a big transcript's facts come from its bytes, issue #52"
# 1.5 MB with two-byte characters, so the 64 KB head and the 512 KB tail are cut inside a character, the last aiTitle
# line is cut short, and the title that counts is the last whole one in the tail.
python3 - "$CLAUDE_CONFIG_DIR/projects/fixture/sess-big.jsonl" "$K/proj/é dir" "$TS" <<'PY'
import json, sys
path, cwd, ts = sys.argv[1:4]
with open(path, 'w', encoding='utf-8') as f:
    f.write(json.dumps({"type": "user", "cwd": cwd, "gitBranch": "br\"anch", "timestamp": ts}, ensure_ascii=False) + "\n")
    f.write(json.dumps({"type": "ai-title", "aiTitle": "first title"}) + "\n")
    for i in range(9000): f.write(json.dumps({"type": "assistant", "message": "é" * 77 + " \"aiTitle\": x"}, ensure_ascii=False) + "\n")
    f.write(json.dumps({"type": "ai-title", "aiTitle": "Café \"nuit\" \\ fin"}, ensure_ascii=False) + "\n")
    f.write('{"type":"ai-title","aiTitle":"cut sho')
PY
BS=$("$KT" sessions --id sess-big)
check "  the cwd and branch from the head, escapes undone" "$K/proj/é dir|br\"anch" "$(printf '%s' "$BS" | json "j['withID']['cwd']+'|'+j['withID']['branch']")"
check "  the last whole aiTitle in the tail, in UTF-8" 'Café "nuit" \ fin' "$(printf '%s' "$BS" | json "j['withID']['title']")"
rm -f "$CLAUDE_CONFIG_DIR/projects/fixture/sess-big.jsonl"

echo "-- what a session did in its last hour, from the tail the title is read from"
python3 - "$CLAUDE_CONFIG_DIR/projects/fixture/sess-acts.jsonl" "$K/proj" <<'PY'
import json, sys, datetime
path, cwd = sys.argv[1:3]
now = datetime.datetime.now(datetime.timezone.utc)
def ts(mins): return (now - datetime.timedelta(minutes=mins)).strftime("%Y-%m-%dT%H:%M:%S.000Z")
def tool(mins, name, inp): return {"type": "assistant", "timestamp": ts(mins), "message": {"content": [{"type": "tool_use", "id": "t", "name": name, "input": inp}]}}
with open(path, "w") as f:
    f.write(json.dumps({"type": "user", "cwd": cwd, "timestamp": ts(200)}) + "\n")
    f.write(json.dumps(tool(150, "Edit", {"file_path": cwd + "/old.m", "old_string": "a", "new_string": "b"})) + "\n")
    f.write(json.dumps(tool(40, "Bash", {"command": "echo \"type\":\"tool_use\" file_path"})) + "\n")
    f.write(json.dumps(tool(30, "Edit", {"file_path": cwd + "/a.m", "old_string": "a", "new_string": "b"})) + "\n")
    f.write(json.dumps(tool(20, "Write", {"file_path": cwd + "/b \"q\".m", "content": "x"})) + "\n")
    f.write(json.dumps(tool(10, "Edit", {"file_path": cwd + "/a.m", "old_string": "b", "new_string": "c"})) + "\n")
    f.write(json.dumps({"type": "user", "timestamp": ts(5), "message": {"content": "thanks"}}) + "\n")
    f.write('{"type":"assistant","timestamp":"' + ts(1) + '","message":{"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"/cut')
PY
AS=$("$KT" sessions --id sess-acts)
check "  tool uses and files edited in the hour before its newest whole line, the old edit and the unfinished line left out" \
  "4|$K/proj/a.m,$K/proj/b \"q\".m|None" \
  "$(printf '%s' "$AS" | json "'|'.join([str(j['withID']['toolUses']), ','.join(j['withID']['edited']), str(j['withID']['activityFrom'])])")"
rm -f "$CLAUDE_CONFIG_DIR/projects/fixture/sess-acts.jsonl"

echo "-- a file Know reads that is a named pipe, a socket or a device, issue #96"
. ./test/know/pipes.sh

echo "-- Codex turns, TESTS.md question 10"
stop "$FA"
# Use the shipped Codex row with the fixture's name, so a real host row cannot fold the fixture into its own tree.
mkdir -p "$K/codexrows"
python3 - "$bundled/codex.json" "$K/codexrows/codex.json" "$KC" <<'PYEOF'
import json, sys

with open(sys.argv[1]) as source:
    row = json.load(source)
for surface in row['surfaces']:
    process = surface.get('process', {})
    if 'codex' in process.get('names', []):
        process['names'] = [sys.argv[3]]
with open(sys.argv[2], 'w') as dest:
    json.dump(row, dest)
PYEOF
( cd "$K/proj" && exec "$K/bin/$KC" ) & CX=$!; procs="$procs $CX"; sleep 1
codexstate() { "$KT" agents --rows "$K/codexrows" | of "$CX" "$1"; }
check "a fake codex process matches the codex row" codex "$(codexstate id)"
check "  newest turn completed: the row signals decide, and it is idle" idle "$(codexstate state)"
python3 test/know/codexdb.py "$CODEX_HOME" "$K/proj" inProgress
check "newest turn inProgress: working, from the Codex event signal" "working:event" "$(codexstate state):$(codexstate signal)"
python3 test/know/codexdb.py "$CODEX_HOME" "$K/proj" completed
python3 -u test/know/codexdb.py "$CODEX_HOME" --hold 20 inProgress >"$K/hold.out" & HOLD=$!; procs="$procs $HOLD"
for i in 1 2 3 4 5 6 7 8 9 10; do grep -q held "$K/hold.out" 2>/dev/null && break; sleep 0.3; done
check "while Codex holds the file the -shm file exists" yes "$([ -e "$CODEX_HOME/thread_history_1.sqlite-shm" ] && echo yes || echo no)"
check "  and mode=ro reads the live turn" "working:event" "$(codexstate state):$(codexstate signal)"
stop "$HOLD"; stop "$CX"

echo "-- Hermes turns, from its turn lease"
# The bundled row, with its presence moved to the fixture home, so the bare name hermes counts on any Mac.
export HERMES_HOME="$K/hermes"; mkdir -p "$HERMES_HOME" "$K/hermesrows"
python3 -c "import json,sys; r=json.load(open(sys.argv[1])); r['presence']=[sys.argv[2]]; json.dump(r, open(sys.argv[3],'w'))" \
  registry/agents/hermes.json "$HERMES_HOME" "$K/hermesrows/hermes.json"
cp "$K/bin/$KA" "$K/bin/hermes"
( cd "$K/proj" && exec "$K/bin/hermes" ) & HX=$!; procs="$procs $HX"; sleep 1
hermesstate() { "$KT" agents --rows "$K/hermesrows" | of "$HX" "$1"; }
check "a fake hermes process matches the hermes row, idle with no lease" "hermes:idle" "$(hermesstate id):$(hermesstate state)"
python3 test/know/hermesdb.py "$HERMES_HOME/state.db" "$HX" 300
check "a live lease for its pid: working, from the lease" "working:hermes turn lease held" "$(hermesstate state):$(hermesstate why)"
python3 test/know/hermesdb.py "$HERMES_HOME/state.db" "$HX" -10
check "an expired lease leaves it idle" idle "$(hermesstate state)"
python3 test/know/hermesdb.py "$HERMES_HOME/profiles/work/state.db" "$HX" 300
check "a live lease in a profile's state.db counts too" working "$(hermesstate state)"
check "  the reader asks for the lease table alone, never sessions or messages" "1 0" \
  "$(grep -c 'SELECT holder, expires_at FROM session_turn_leases"' Sources/Core/Know/MMSessions.m) $(grep -cE 'FROM +(messages|sessions)([^_a-z]|$)' Sources/Core/Know/MMSessions.m)"
stop "$HX"; unset HERMES_HOME

echo "-- cmux events, behind a flag, TESTS.md question 8 and research track E"
cp test/know/fake-cmux.sh "$K/cmux"; chmod +x "$K/cmux"
export MINMACS_CMUX="$K/cmux"
start "$FAKE"; FA=$LAST; sleep 1
SEQ=0
frame() { # name occurred_at
  SEQ=$((SEQ+1))
  printf '{"seq":%s,"name":"agent.hook.%s","category":"agent","source":"claude","occurred_at":"%s","payload":{"session_id":"cmux-sess","cwd":"%s","_ppid":%s,"tool_input":"SECRET","tool_name":"Bash"}}\n' \
    "$SEQ" "$1" "$2" "$K/proj" "$FA" >>"$K/cmux.frames"
}
NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
: >"$K/cmux.frames"; frame UserPromptSubmit "$NOW"; frame PreToolUse "$NOW"
check "with the flag off nothing is read" "cmux events are off|0" "$("$KT" events 1 | json "j['reason']+'|'+str(len(j['events']))")"
export MINMACS_CMUX_EVENTS=1
E=$("$KT" events 2)
check "with the flag on the reader gets each agent event" "PreToolUse|claude-code|cmux-sess|$FA" \
  "$(printf '%s' "$E" | json "'|'.join(str(j['events'][-1][k]) for k in ('event','agent','session','ppid'))")"
check "  and keeps no tool input" 0 "$(printf '%s' "$E" | grep -c SECRET)"
check "the reader asks for the agent category with a cursor in the support folder" yes \
  "$(python3 -c "import os,sys; a=open(sys.argv[1]).read().split(); i=a.index('--cursor-file'); print('yes' if a[1:3]==['--category','agent'] and os.path.normpath(a[i+1])==sys.argv[2]+'/cmux.cursor' and '--reconnect' in a else a)" "$K/cmux.args" "$MH")"
ev() { "$KT" agents --rows "$R/cpu" --events 1.5 | of "$FA" "$1"; }
check "a tool event ranks above tree CPU: working" "working:event" "$(ev state):$(ev signal)"
frame Notification "$NOW"
check "a Notification event is waiting" waiting "$(ev state)"
frame Stop "$NOW"
check "a Stop event is idle, over the tree CPU signal" "idle:event" "$(ev state):$(ev signal)"
: >"$K/cmux.frames"; frame PreToolUse 2015-01-01T00:00:00Z
check "an event from before the process started is ignored" tree_cpu "$(ev signal)"
stop "$FA"
unset MINMACS_CMUX_EVENTS

echo "-- Where, ported from LocoHost's Where.m"
cp test/know/fake-tmux.sh "$K/tmux"; chmod +x "$K/tmux"
export MINMACS_TMUX="$K/tmux"
start "$FHOST" "$FAKE"; FH=$LAST; sleep 1
FA=$(pgrep -P "$FH" "$KA"); procs="$procs $FA"
printf '%s\t%%7\tfixture-session\t1\tfixture-window\t0\n' "$FH" >"$K/tmux.panes"
# cmux top --format tsv: three columns MinMacs does not read, then type, id, parent and title.
printf 'x\tx\tx\twindow\twindow:1 WIN-UUID\t\tMain\nx\tx\tx\tworkspace\tworkspace:1 WS-UUID\twindow:1 WIN-UUID\tProject\nx\tx\tx\tsurface\tsurface:2 SURF-UUID\tworkspace:1 WS-UUID\t\342\227\220 repo check\nx\tx\tx\tprocess\t%s\tsurface:2 SURF-UUID\tfakehost\n' "$FH" >"$K/cmux.top"
W=$("$KT" where "$FA")
check "a pane whose shell is above the pid is the tmux place" "tmux|%7|fixture-window" "$(printf '%s' "$W" | json "'|'.join(j['place'][k] for k in ('kind','target','tab'))")"
check "  tmux is asked before cmux" tmux "$(printf '%s' "$W" | json "j['place']['kind']")"
start "$FHOST" "$FAKE"; FH2=$LAST; sleep 1
FA2=$(pgrep -P "$FH2" "$KA"); procs="$procs $FA2"
printf '%s\t%%8\tfixture-session\t1\tfixture-window-2\t0\n' "$FH2" >>"$K/tmux.panes"
WP=$("$KT" where-prune "$FA2")
check "Where caches the place of a live pid" "tmux|True" "$(printf '%s' "$WP" | json "j['kind']+'|'+str(j['cachedBefore'])")"
check "  and drops it once that pid is gone" False "$(printf '%s' "$WP" | json "j['cachedAfter']")"
check "Where returns no cached place for a pid that just exited" False "$(printf '%s' "$WP" | json "j['returnedAfter']")"
stop "$FH2"; stop "$FA2"
printf '%s\t%%7\tfixture-session\t1\tfixture-window\t0\n' "$FH" >"$K/tmux.panes"
: >"$K/tmux.panes"
W=$("$KT" where "$FA")
check "with no tmux pane the cmux tab is the place" "cmux|cmux, repo check|WS-UUID|SURF-UUID|WIN-UUID" \
  "$(printf '%s' "$W" | json "'|'.join(j['place'][k] for k in ('kind','label','workspace','surface','window'))")"
: >"$K/cmux.goto"
"$KT" goto "$FA" >/dev/null
check "Go to focuses the cmux tab through the cmux CLI" "focus-panel --panel SURF-UUID --workspace WS-UUID --window WIN-UUID" "$(tail -1 "$K/cmux.goto")"
check "where with wait NO returns the last answer, then a fresh one" "None|cmux" \
  "$("$KT" where-later "$FA" | json "str(j['first'])+'|'+j['later']['kind']")"
: >"$K/cmux.top"
check "outside tmux and cmux the place is a terminal tab or an app" yes \
  "$("$KT" where "$FA" | json "'yes' if j['place'] is None or j['place']['kind'] in ('terminal','iterm','app') else j['place']['kind']")"
stop "$FH"; stop "$FA"
check "a pid that is gone has no place" None "$("$KT" where "$FA" | json "j['place']")"
unset MINMACS_TMUX MINMACS_CMUX PI_CODING_AGENT_DIR

echo "-- MMRun and MMFactCache"
R=$("$KT" run)
rv() { printf '%s\n' "$R" | sed -n "s/^$1=//p"; }
check "MMRun returns output and status" "hello:0:1" "$(rv output):$(rv status):$(rv didRun)"
check "MMRun feeds stdin" "from stdin" "$(rv stdin)"
check "MMRun starts from a clean environment plus env" "unset added" "$(rv clean_env)"
check "MMRun returns stderr and the exit status" "err:3" "$(rv stderr):$(rv exit_status)"
check "MMRun runs in cwd" /usr "$(rv cwd)"
check "MMRun stops a child past its time limit" "1:-1:1" "$(rv timed_out):$(rv timed_out_status):$(rv stopped_within_2s)"
check "MMRun kills a child that ignores SIGTERM" 1 "$(rv term_ignored_killed_within_3s)"
check "MMRun survives a child that never reads its input" 0 "$(rv unread_input_status)"
check "MMRun reports input the child did not read" 1 "$(rv unread_input_incomplete)"
check "MMRun discards partial output on a pipe read error" 1 "$(rv read_capture_failed)"
check "MMRun discards partial output on a poll error" 1 "$(rv poll_capture_failed)"
check "MMRun returns when a grandchild holds the pipes past the limit" 1 "$(rv held_pipes_return_within_3s)"
check "MMRun reports a tool that did not run" "0:-1" "$(rv missing_didRun):$(rv missing_status)"
check "MMRun drains unwanted output without retaining it" 1 "$(rv discarded_output)"
echo "-- MMSizer, TESTS.md question 11"
SZ="$K/sizes"; mkdir -p "$SZ/f" "$SZ/h" "$SZ/hout" "$SZ/p" "$SZ/q" "$SZ/q2"
head -c 65536 /dev/urandom >"$SZ/f/one"; cp -c "$SZ/f/one" "$SZ/f/clone"
head -c 65536 /dev/urandom >"$SZ/h/x"; ln "$SZ/h/x" "$SZ/hout/xlink"
head -c 65536 /dev/urandom >"$SZ/p/base"; cp -c "$SZ/p/base" "$SZ/p/part"
head -c 4096 /dev/urandom | dd of="$SZ/p/part" bs=4096 seek=3 conv=notrunc 2>/dev/null
head -c 65536 /dev/urandom >"$SZ/q/a"; cp -c "$SZ/q/a" "$SZ/q2/b"
sleep 0.2   # TESTS.md question 11: refcounts may lag a moment after a change
szq() { "$KT" sizer quick "$1" | json "'%d %d' % (j['allocated'], j['freed'])"; }
sze() { "$KT" sizer exact "$@" | json "j['freed']"; }
check "quick: a file and its full clone free one copy" "131072 65536" "$(szq "$SZ/f")"
check "exact: a file and its full clone free one copy" 65536 "$(sze "$SZ/f")"
check "quick: a hard link outside the walk keeps the inode" "65536 0" "$(szq "$SZ/h")"
check "exact: a hard link outside the roots keeps the inode" 0 "$(sze "$SZ/h")"
check "exact: with both links in the roots the inode is freed" 65536 "$(sze "$SZ/h" "$SZ/hout")"
check "quick: a clone whose twin is outside frees nothing" "65536 0" "$(szq "$SZ/q")"
check "exact: a clone whose twin is outside frees nothing" 0 "$(sze "$SZ/q")"
check "exact: a clone and its twin together free one copy" 65536 "$(sze "$SZ/q" "$SZ/q2")"
# APFS copies a changed stretch whole, 16 KB on this Mac, so d is read from the part and the rest is checked against it.
SZD=$(sze "$SZ/p/part")
check "exact: a partial clone alone frees only its changed stretch" yes "$([ "$SZD" -gt 0 ] && [ "$SZD" -lt 65536 ] && echo yes || echo "$SZD")"
check "exact: a partial clone and its base free the whole union" $((65536 + SZD)) "$(sze "$SZ/p")"
check "quick: the estimate counts the pair low, as question 11 found" $((2 * SZD)) "$(szq "$SZ/p" | cut -d' ' -f2)"
check "a missing root is one error" 1 "$("$KT" sizer quick "$SZ/none" | json "j['errors']")"
# Issue #352: quick keeps only hard-linked inodes and one entry per clone family, and gives what keeping every inode
# gave. A tree of plain files, hard links in and out, and clones in and out. shared counts the files whose freed share
# a file outside can move, so a disk walk of a tree with none can be vouched for by the folder watch.
mkdir -p "$SZ/mix/a/b" "$SZ/mixout"
for i in 1 2 3 4 5 6 7 8; do head -c $((i * 3000)) /dev/urandom >"$SZ/mix/a/b/p$i"; done
head -c 20000 /dev/urandom >"$SZ/mix/a/hin"; ln "$SZ/mix/a/hin" "$SZ/mix/hin2"
head -c 20000 /dev/urandom >"$SZ/mix/a/hout"; ln "$SZ/mix/a/hout" "$SZ/mixout/hout2"
head -c 40000 /dev/urandom >"$SZ/mix/cin"; cp -c "$SZ/mix/cin" "$SZ/mix/a/cin2"
head -c 40000 /dev/urandom >"$SZ/mix/cout"; cp -c "$SZ/mix/cout" "$SZ/mixout/cout2"
mkdir -p "$SZ/plain/x"; for i in 1 2 3; do head -c 9000 /dev/urandom >"$SZ/plain/x/f$i"; done
sleep 0.2
szs() { "$KT" sizer quick "$1" | json "'%s %d' % (j['sameAsAllInodes'], j['shared'])"; }
check "quick: the lean tally matches every inode kept, for a clone pair" "True 2" "$(szs "$SZ/f")"
check "  for a hard link outside" "True 1" "$(szs "$SZ/h")"
check "  for a partial clone" "True 2" "$(szs "$SZ/p")"
check "  for a clone whose twin is outside" "True 1" "$(szs "$SZ/q")"
check "  for plain files, hard links and clones in and out together" "True 6" "$(szs "$SZ/mix")"
check "  and plain files share nothing" "True 0" "$(szs "$SZ/plain")"

# Independent cold writers sharing one cache, as the CLI and app do. Even a plausible name
# and a dead pid do not prove the origin of an old file.
fixture_run 30 python3 -I - "$KT" "$K/cache-$$" <<'PYEOF'
import json, os, pathlib, subprocess, sys, uuid
tool, root = sys.argv[1], pathlib.Path(sys.argv[2])
root.mkdir()
env = dict(os.environ, MINMACS_HOME=str(root))
def write(k):
    return subprocess.Popen([tool, "cache-writer", str(k)], env=env)
def temp(pid):
    return root / ("git.json.tmp.%d.%s" % (pid, str(uuid.uuid4()).upper()))
first = write(0)
assert first.wait() == 0
dead = temp(first.pid)
dead.write_text("partial")
live = temp(os.getpid())
live.touch()
link = temp(first.pid)
link.symlink_to(live)
unrelated = root / "git.json.tmp.0.unrelated"
unrelated.touch()
writers = [write(k) for k in range(1, 13)]
assert all(p.wait() == 0 for p in writers)
assert dead.read_text() == "partial" and live.exists() and link.is_symlink() and unrelated.exists()
for f in (dead, live, link, unrelated):
    f.unlink()
cache = root / "git.json"
assert set(json.loads(cache.read_text())) == {str(i) for i in range(13)}
before = cache.stat()
assert write(0).wait() == 0
assert os.path.samestat(before, cache.stat()) and before.st_mtime_ns == cache.stat().st_mtime_ns
assert not list(root.glob("*.tmp.*")) and not list(root.glob("*.sb-*"))
PYEOF
check "concurrent cold writers merge, leave all old temps alone and skip an identical write" 0 "$?"

MINMACS_HOME="$K/cursor-$$" "$KT" cursor
check "git drops and status invalidations precede the folder cursor after a clock rollback and failed save" 0 "$?"
MINMACS_HOME="$K/delayed-$$" "$KT" delayed-writer
check "a persisted git drop rejects delayed and equal-time status writes but accepts a fresh one" 0 "$?"
MINMACS_HOME="$K/delayed-status-$$" "$KT" delayed-status-writers
check "a git status drop at 105 survives writers at 100, 102 and 105, then accepts 110" 0 "$?"
MINMACS_HOME="$K/pruned-status-$$" "$KT" pruned-status-writers
check "pruning preserves pending and persisted git drops at 105, rejects 102 and accepts 110" 0 "$?"
MINMACS_HOME="$K/repeated-drops-$$" "$KT" repeated-status-drops
check "a second git status drop keeps the history, beats a status saved between the two, and goes whole on a clock rollback" 0 "$?"
MINMACS_HOME="$K/history-refresh-$$" "$KT" history-refresh
check "a history refresh keeps the live git status observation time across a flush" 0 "$?"
git init -q -b main "$K/identical-$$/checkout" && MINMACS_HOME="$K/identical-$$" "$KT" within 15 identical-status-refresh
check "an unchanged git status refreshed from 90 to 110 rejects a delayed writer at 102" 0 "$?"
git init -q -b main "$K/in-flight-$$/checkout" && MINMACS_HOME="$K/in-flight-$$" "$KT" within 15 in-flight-status
check "a git drop at 105 survives a status sampled at 100 and stored at 110, then a new sample at 110 wins" 0 "$?"
C=$("$KT" cache)
cv() { printf '%s\n' "$C" | sed -n "s/^$1=//p"; }
check "the fact cache computes with wait YES" v1 "$(cv wait_yes_computes)"
check "  a matching fingerprint is not computed again" v1 "$(cv same_fingerprint_is_cached)"
check "  a new fingerprint is computed again" "1:v2" "$(cv changed_reports_yes):$(cv new_fingerprint_recomputes)"
check "  wait NO returns nil, then fills in the background" "nil:v3" "$(cv wait_no_miss_returns_nil):$(cv wait_no_fills_in_background)"
check "  a stale read returns the old value now and the fresh one later" "v3:v4" "$(cv stale_read_returns_old_value):$(cv then_the_fresh_one)"
check "  forget drops keys that are gone" nil "$(cv forget_drops_dead_keys)"
check "  persist keeps values across instances" v2 "$(cv persist_survives_a_new_instance)"
check "  background computes respect writes and drops made while they wait" "new:nil" "$(cv pending_compute_respects_edits)"
check "  maxAge expires a value" second "$(cv max_age_expires)"
check "  the cache file is in the support folder" yes "$([ -s "$MINMACS_HOME/know-check.json" ] && echo yes || echo no)"

printf '%s\n' '{"good":{"fp":"one","at":1,"value":"kept"},"bad":{"fp":"two","at":{},"value":"wrong"},"truncated":{"fp":"three","value":"wrong"}}' \
  >"$MINMACS_HOME/know-corrupt.json"
check "the fact cache skips malformed entries and keeps valid neighbors" "kept|None|None" \
  "$("$KT" kept-cache | json "'|'.join(str(j[k]) for k in ('valid','corrupt','truncated'))")"
printf '%s' '{"good":{"fp":"one","at":1,"value":"unfinished"}' >"$MINMACS_HOME/know-corrupt.json"
check "truncated fact cache JSON is discarded" None "$("$KT" kept-cache | json "j['valid']")"

mkdir -p "$MINMACS_HOME/workforest"
printf '%s\n' '{"fixture\nnone":{"at":1,"head":"","pull":null},"fixture\ncorrupt":{"at":1,"head":"","pull":{"number":{}}}}' \
  >"$MINMACS_HOME/workforest/pulls.json"
check "a corrupt pull entry is unknown and an explicit empty answer is kept" "nothing|none" \
  "$("$KT" kept-pulls | json "j['corrupt']+'|'+j['valid']")"
check "a gh answer that exceeds the result limit is rejected" False "$("$KT" kept-pulls | json "j['overLimit']")"

mkdir -p "$K/remote"
mkfifo "$K/remote/pipe.json"
printf '%s\n' '{"id":"fixture","name":"Fixture","kind":"listener","server":{"names":["absent"]},"available":[{"when":"launchd","label":"fixture","default":"enabled"}]}' \
  >"$K/remote/fixture.json"
kr=$("$KT" within 2 remote-rows "$K/remote")
check "remote row loading skips a named pipe without waiting" "1|1" "$(printf '%s' "$kr" | json "str(j['rows'])+'|'+str(j['rejected'])")"
check "a launchd host can be available without its server process" "True|0" "$(printf '%s' "$kr" | json "str(j['available'])+'|'+str(j['server'])")"
check "no Know check wrote outside MINMACS_HOME's support folder" no "$([ -e "$REAL_HOME/Library/Application Support/MinMacs/know-check.json" ] && echo yes || echo no)"
