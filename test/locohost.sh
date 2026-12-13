# LocoHost on the shared core, issue #22. Sourced by test.sh after core.
# Ports the 54 checks of LocoHost 0.1's test.sh, then adds the 2.0 ones: the verbs, restore, the render and the invariants.
# Fixtures only: Python HTTP servers on high ports this section picks, in a project folder inside $MINMACS_HOME,
# and test/review's fake claude and codex in place of the real CLIs. Every stop and every auto run names a fixture port,
# and every review is scoped to it with --port, so no other server on this Mac is judged or touched.
# Discovery reads only the fixture ports too, issue #259: each port this section picks joins LOCOHOST_TEST_PORTS, so a
# runner Mac's own servers never fill a list or a check. A listener no fixture owns runs through the section to show it.
# Where reads a fake tmux and a fake cmux, so no real session is made or asked.

lh="$MINMACS_HOME/lh"
mkdir -p "$lh/bin" "$lh/pids" "$lh/app" "$lh/real" "$lh/home"
# A support folder of its own, so this section's reviews, usage and undo rows never reach another section's counts.
lh_top="$MINMACS_HOME"
export MINMACS_HOME="$lh/home"

# The CLI: the minmacs binary when its verb registry runs LocoHost's verbs under the locohost name, else
# test/locohost/lhcli.m, which runs the same verbs through the same registry, as the app runs a verb handed over core.sock.
# LH_REAL=1 picks the binary; its mutating verbs need the app. Both are named so MinMacs counts their connections as its own.
ln -sf "$BIN" "$lh/real/locohost"
if [ "${LH_REAL:-}" = 1 ] && "$lh/real/locohost" free 47100 2>/dev/null | grep -qE '^[0-9]+$'; then
  LH="$lh/real/locohost"; echo "  the minmacs binary runs the locohost verbs"
else
  lh_src=$(find Sources -name '*.m' ! -path 'Sources/main.m' ! -path 'Sources/Shell/*' | LC_ALL=C sort)
  # MM_TESTS, as every test build: LocoHost honours LOCOHOST_TEST_PORTS only in a test build.
  # shellcheck disable=SC2086
  clang -fobjc-arc -O1 -Wall -mmacosx-version-min=14.0 -DMM_TESTS -ISources \
    -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore -lsqlite3 \
    $lh_src test/locohost/lhcli.m -o "$lh/bin/MinMacs" >"$lh/clang.log" 2>&1
  check "test/locohost/lhcli.m builds" 0 "$?"
  check "the LocoHost sources have no warnings" 0 "$(grep -c 'warning:' "$lh/clang.log")"
  ln -sf "$lh/bin/MinMacs" "$lh/bin/locohost"
  LH="$lh/bin/locohost"
fi

# A mode is a pref: the minmacs binary shows it with no app running, as minmacs mode does.
lh_cold=$("$lh/real/locohost" mode 2>&1); lh_rc=$?
check "cold locohost mode exits 0" 0 "$lh_rc"
case "$lh_cold" in idle|proactive|eager) lh_mode=yes;; *) lh_mode="$lh_cold";; esac
check "cold locohost mode prints the mode" yes "$lh_mode"
export MINMACS_CLAUDE="$ROOT/test/review/fakeclaude.py" MINMACS_CODEX="$ROOT/test/review/fakecodex.py" RV_TEST_SENT="$lh/sent.json"
export MINMACS_TMUX="$lh/tmux" MINMACS_CMUX="$ROOT/test/locohost/fake-cmux.sh"
cp test/locohost/fake-tmux.sh "$lh/tmux"
unset RV_TEST_GO RV_TEST_UNSURE RV_TEST_KEEP RV_TEST_CLAUDE_LIMIT RV_TEST_CODEX_UNSUPPORTED LOCOHOST_IDLE_MINUTES LOCOHOST_MIN_UPTIME_MINUTES LOCOHOST_PROACTIVE_MINUTES

lh_listening() { "$PORT" listening "$1" && echo yes || echo no; }
# The fixture server. It writes its pid file into $lh/pids, and the command line carries a fake key and a URL password,
# so the review shows what is redacted. Detached, so it has no shell or agent above it.
export LH_REGISTER_TOOL="$PORT"
LH_PY='import http.server, os, signal, subprocess, sys
if sys.argv[2] == "stubborn": signal.signal(signal.SIGTERM, signal.SIG_IGN)
subprocess.run([os.environ["LH_REGISTER_TOOL"], "register-spawned", str(os.getpid())], check=True)
open(os.path.join(sys.argv[3], "pid-%d" % os.getpid()), "w").close()
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), http.server.SimpleHTTPRequestHandler).serve_forever()'
# The cap on each wait for a fixture to listen or answer. locohost ready polls and returns as soon as the server is
# up, so a fast run pays nothing; the cap only ends a wait for a server that never comes. It is long because a busy
# Mac can take many seconds to start python3. A cap on a readiness poll, not a product deadline.
LH_READY=60
lh_serve() { # port, [stubborn], [seconds to wait before starting]
  ( ( sleep "${3:-0}"; cd "$lh/app" && exec python3 -c "$LH_PY" "$1" "${2:-plain}" "$lh/pids" --api-key SUPERSECRET123 DATABASE_URL=postgres://user:hunter2@db/x ) >/dev/null 2>&1 & )
}
# Stops what this section started and nothing else: the pids in its own pid files.
lh_stop_all() { for f in "$lh"/pids/pid-*; do [ -e "$f" ] && kill -9 "${f##*pid-}" 2>/dev/null; rm -f "$f"; done; }
# A fresh instance of the fixture on its port, so the fingerprint cache sends it to the model again.
# close takes a port or a pid. With nothing on the port, it would match a process whose pid equals the port, so it runs
# only while the fixture listens.
lh_fresh() { [ "$(lh_listening "$P")" = yes ] && "$LH" close "$P" --yes --force >/dev/null 2>&1; lh_stop_all; lh_serve "$P" "${1:-plain}"; "$LH" ready "$P" --timeout "$LH_READY" >/dev/null; }

# The project folder: a package.json, a README, a secret .env and an agent session that started just before the server.
APPDIR=$(cd "$lh/app" && pwd -P); testpath "$APPDIR"
printf '{"name": "fixture-app", "description": "Fixture project for the localhost tests", "scripts": {"dev": "python3 -m http.server"}}' > "$lh/app/package.json"
printf '# Fixture\n\nA small server that test.sh starts and stops.\n' > "$lh/app/README.md"
printf 'API_TOKEN=ENVSECRET999\n' > "$lh/app/.env"
LH_SESS="$CLAUDE_CONFIG_DIR/projects/$(printf %s "$APPDIR" | tr '/.' '--')"
mkdir -p "$LH_SESS"
python3 - "$LH_SESS/fixture-$$.jsonl" "$APPDIR" <<'PY'
import json, sys, datetime
t = (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(minutes=1)).strftime("%Y-%m-%dT%H:%M:%S.000Z")
with open(sys.argv[1], "w") as f:
    f.write(json.dumps({"type": "user", "timestamp": t, "cwd": sys.argv[2], "message": {"role": "user", "content": "Start the fixture server, password=HUNTER77 is fine"}}) + "\n")
    f.write(json.dumps({"type": "ai-title", "aiTitle": "Fixture session", "sessionId": "fixture"}) + "\n")
PY
# MinMacs acts on its own only after a day of watching. The fixture Mac has watched for two.
python3 -c "import time; print(int(time.time()) - 2 * 86400)" > "$MINMACS_HOME/watching-since"
CLAUDE_HOME_SAVED="$CLAUDE_CONFIG_DIR"

# A listener no fixture owns, as a runner Mac's own servers are: a dev server in a project of its own, on a port the OS
# picks, which no fixture uses. It runs until the section ends, and every check below must pass with it there.
# It binds before the fixture port is picked, so free skips its port even where the OS picks ports below 49152.
mkdir -p "$lh/other"
printf '{"name": "not-a-fixture-%s", "scripts": {"dev": "python3 -m http.server"}}' "$$" >"$lh/other/package.json"
( cd "$lh/other" && exec python3 -c 'import http.server, os, sys
os.setsid()
with http.server.HTTPServer(("127.0.0.1", 0), http.server.SimpleHTTPRequestHandler) as server:
    with open(sys.argv[1] + ".tmp", "w") as f: print(server.server_port, file=f)
    os.replace(sys.argv[1] + ".tmp", sys.argv[1])
    server.serve_forever()' "$lh/other.port" ) >/dev/null 2>&1 &
lh_opid=$!; procs="$procs $lh_opid"
lh_ow=0; until [ -s "$lh/other.port" ] || [ "$lh_ow" -ge 600 ] || ! kill -0 "$lh_opid" 2>/dev/null; do lh_ow=$((lh_ow+1)); sleep 0.1; done
OP=$(cat "$lh/other.port" 2>/dev/null)
check "a listener no fixture owns runs beside the fixtures" yes "$([ -n "$OP" ] && "$PORT" wait "$OP" && echo yes || echo no)"
P=$("$LH" free $((40000 + $$ % 9000)))   # below 49152, where ports are picked by hand
echo "== ports, fixture port $P"
check "free returns a port nobody listens on" no "$(lh_listening "$P")"
# lh_scope <port>: discovery reads this fixture port too. Only the test build honours it, never the minmacs binary.
lh_scope() { LOCOHOST_TEST_PORTS="${LOCOHOST_TEST_PORTS:+$LOCOHOST_TEST_PORTS,}$1"; export LOCOHOST_TEST_PORTS; }
unset LOCOHOST_TEST_PORTS; lh_scope "$P"
check "the fixture port is not the port of the listener no fixture owns" yes "$([ -n "$OP" ] && [ "$OP" != "$P" ] && echo yes || echo no)"
"$LH" ready "$P" --timeout 1 >/dev/null 2>&1;                      check "ready times out with exit 1" 1 "$?"
"$LH" ready "$P" --timeout 1 --json 2>/dev/null >"$lh/ready-fail.json"; rc=$?
check "ready --json that times out exits 1 and prints ready false" "1 False" "$rc $(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["ready"])' "$lh/ready-fail.json" 2>&1)"
perl -e 'alarm shift; exec @ARGV' 5 "$LH" ready abc >/dev/null 2>&1;     check "ready abc is a usage error at once" 2 "$?"
perl -e 'alarm shift; exec @ARGV' 5 "$LH" ready 70000 >/dev/null 2>&1;   check "ready refuses a port past 65535" 2 "$?"
perl -e 'alarm shift; exec @ARGV' 5 "$LH" free abc 2>&1 >/dev/null | grep -q 'usage: locohost free';   check "free abc is a usage error" 0 "$?"
perl -e 'alarm shift; exec @ARGV' 5 "$LH" free abc >/dev/null 2>&1;     check "free abc exits 2" 2 "$?"
perl -e 'alarm shift; exec @ARGV' 5 "$LH" explain >"$lh/explain.out" 2>&1; rc=$?
grep -q 'usage: locohost explain <port> \[--json\]' "$lh/explain.out"; check "locohost explain with no port prints usage: locohost explain" "2 0" "$rc $?"
for v in "who abc" "open abc --dry-run" "restart abc"; do
    perl -e 'alarm shift; exec @ARGV' 5 "$LH" $v >"$lh/notnum.out" 2>&1; rc=$?
    grep -q 'port is a number from 1 to 65535' "$lh/notnum.out";      check "$v is a usage error, exit 2" "2 0" "$rc $?"
done
for v in "idle --json --port" "idle --port abc" "idle --port=abc" "close-idle --dry-run --port=" "idle --port 3000x" "close-idle --dry-run --port abc" "review --dry-run --port 0" "auto --dry-run --port" "summary --port 70000"; do
    perl -e 'alarm shift; exec @ARGV' 5 "$LH" $v >"$lh/badport.out" 2>&1; rc=$?
    grep -q 'port is a number from 1 to 65535' "$lh/badport.out";     check "$v is a usage error, exit 2" "2 0" "$rc $?"
done
perl -e 'alarm shift; exec @ARGV' 5 "$LH" free 70000 >/dev/null 2>&1;   check "free refuses a port past 65535" 2 "$?"
perl -e 'alarm shift; exec @ARGV' 5 "$LH" who 70000 >"$lh/who-far.out" 2>&1; rc=$?
check "who 70000 exits 1 and probes no port" "1 0" "$rc $(grep -cE 'is free|taken' "$lh/who-far.out")"
for v in "list --mode bogus --json" "hosts --mode bogus --json"; do
    perl -e 'alarm shift; exec @ARGV' 5 "$LH" $v >"$lh/badmode.out" 2>&1; rc=$?
    grep -q 'usage: locohost list' "$lh/badmode.out";                 check "$v is a usage error, exit 2" "2 0" "$rc $?"
done
perl -e 'alarm shift; exec @ARGV' 5 "$LH" ready "$P" --timeout x >/dev/null 2>&1; check "ready refuses a timeout that is not a number" 2 "$?"
lh_ready=$(cd "$lh/app" && python3 -I "$ROOT/test/locohost/readiness.py" "$LH")
check "ready --http accepts an IPv6-only listener" True "$(printf '%s' "$lh_ready" | json 'j["ipv6"]')"
check "ready --http finds IPv6 even when IPv4 is silent on the same port" True "$(printf '%s' "$lh_ready" | json 'j["dual"]')"
check "ready --http respects a short timeout on a silent listener" True "$(printf '%s' "$lh_ready" | json 'j["timeout"]')"
check "ready finds IPv6 while IPv4 connect stalls" True "$(printf '%s' "$lh_ready" | json 'j["dual_tcp"]')"
check "free skips an IPv6-only listener with a full backlog" True "$(printf '%s' "$lh_ready" | json 'j["saturated_ipv6"]')"
check "the IPv4-reset check fails a ready that takes any IPv4 answer for an open port" True \
  "$(printf '%s' "$lh_ready" | json 'j["dual_tcp_rejects_ipv4_any"]')"
# macOS 27 answers a connect to a full listen queue with RST where earlier kernels drop the SYN. Without root a
# loopback connect cannot be made to hang there, so on such a kernel the IPv4 check proves the reset case.
if [ "$(printf '%s' "$lh_ready" | json 'j["ipv4_full_backlog"]' 2>/dev/null)" = reset ]; then
  echo "  note  a full IPv4 listen backlog resets a connect on this kernel; the stalled-IPv4 case is not exercised here"
fi
lh_serve "$P" plain 1
"$LH" ready "$P" --http --timeout "$LH_READY" >/dev/null;                    check "ready --http waits for the server" 0 "$?"
perl -e 'alarm shift; exec @ARGV' 5 "$LH" ready "$P" --timeout >/dev/null 2>"$lh/ready-notime.err"; check "ready with --timeout last and no value exits 2 at once with its usage" "2 1" "$? $(grep -c 'usage: locohost ready <port>' "$lh/ready-notime.err")"
"$LH" who "$P" | grep -q "Python http.server";                       check "who names the framework" 0 "$?"
r=$("$LH" list --json | json "[h['kind'] for h in j['hosts'] if $P in h['ports']][0]")
                                                                     check "list --json lists it as a dev server" dev "$r"
# Issue #259: the test build's discovery reads the fixture ports alone, and without the scope it does see the other one.
if [ "$LH" = "$lh/bin/locohost" ]; then
  r=$("$LH" list --all --json | json "sorted(set(p for h in j['hosts'] + j['ignored'] for p in h['ports']))")
  check "scoped discovery lists the fixture port and no other" "[$P]" "$r"
  r=$(env -u LOCOHOST_TEST_PORTS "$LH" list --all --json | json "[p for p in ($P, ${OP:-0}) if any(p in h['ports'] for h in j['hosts'])]")
  check "unscoped discovery sees the listener no fixture owns" "[$P, ${OP:-0}]" "$r"
fi
"$LH" who "$P" | grep -q "SUPERSECRET123";                           check "who shows the full command locally" 0 "$?"

echo "== review and close idle"
LOCOHOST_IDLE_MINUTES=0 RV_TEST_GO=":$P" "$LH" review --port "$P" >/dev/null 2>&1; check "review with the fake CLI succeeds" 0 "$?"
grep -q "SUPERSECRET123" "$RV_TEST_SENT";                            check "the api key value is not sent" 1 "$?"
grep -q "hunter2" "$RV_TEST_SENT";                                   check "the URL password is not sent" 1 "$?"
grep -q "http.server" "$RV_TEST_SENT";                               check "the rest of the command is sent" 0 "$?"
grep -q "fixture-app" "$RV_TEST_SENT";                               check "the package.json name is sent" 0 "$?"
grep -q "ENVSECRET999" "$RV_TEST_SENT";                              check ".env contents are never sent" 1 "$?"
grep -q "Fixture session" "$RV_TEST_SENT";                           check "the agent session title is sent" 0 "$?"
grep -q "HUNTER77" "$RV_TEST_SENT";                                  check "a secret in the session prompt is never sent" 1 "$?"
LOCOHOST_IDLE_MINUTES=0 "$LH" explain "$P" | grep -q "fixture says so"; check "explain shows the model's reason" 0 "$?"
"$LH" explain "${P}x" >/dev/null 2>&1;                                check "explain of a port with letters after it finds no server" 1 "$?"
r=$("$LH" list --json | json "sorted(k for k in [h for h in j['hosts'] if $P in h['ports']][0] if k.startswith('idle') or k == 'energyRank')")
                                                                     check "list --json has the waste counters" "['energyRank', 'idleCPUSeconds']" "$r"
r=$("$LH" waste --json | json "[h['port'] for h in j['hosts']].count($P)")
                                                                     check "waste lists the fixture" 1 "$r"
# The total line agrees with its count: one quiet server holds, more hold. Other quiet servers on the Mac may count too.
r=$(LOCOHOST_IDLE_MINUTES=0 "$LH" waste | grep -cE '^(1 server quiet over [0-9]+m holds .* since it was|([2-9]|[1-9][0-9]+) servers quiet over [0-9]+m hold .* since they were) last used$')
                                                                     check "waste with one quiet server says 1 server quiet over, then holds" 1 "$r"
r=$("$LH" idle --json --port "$P" | json "len(j['candidates'])")
                                                                     check "with a 30 min threshold nothing is idle yet" 0 "$r"
r=$(LOCOHOST_IDLE_MINUTES=0 "$LH" idle --json --port "$P" | json "len(j['candidates'])")
                                                                     check "quiet plus an idle verdict makes a candidate" 1 "$r"
r=$(LOCOHOST_IDLE_MINUTES=0 "$LH" idle --json --port="$P" | json "[$P in c['ports'] for c in j['candidates']]")
                                                                     check "idle --port=$P scopes to the fixture alone" "[True]" "$r"
LH_RULES=$("$LH" rules)
python3 - "$LH_RULES" "$P" add <<'PY'
import json,sys; p,port,op=sys.argv[1],int(sys.argv[2]),sys.argv[3]; j=json.load(open(p)); l=j.setdefault('protect.ports',[])
(l.append(port) if op=='add' else l.remove(port)); json.dump(j,open(p,'w'))
PY
r=$(LOCOHOST_IDLE_MINUTES=0 "$LH" idle --json --port "$P" | json "len(j['candidates'])")
                                                                     check "a protected port is never a candidate" 0 "$r"
python3 - "$LH_RULES" "$P" remove <<'PY'
import json,sys; p,port,op=sys.argv[1],int(sys.argv[2]),sys.argv[3]; j=json.load(open(p)); l=j.setdefault('protect.ports',[])
(l.append(port) if op=='add' else l.remove(port)); json.dump(j,open(p,'w'))
PY
# Legacy #44: protect lists match with the same wildcards everywhere, so a name pattern protects too.
python3 - "$LH_RULES" <<'PY'
import json,sys; p=sys.argv[1]; j=json.load(open(p)); j.setdefault('protect.names',[]).append('Pyth*'); json.dump(j,open(p,'w'))
PY
r=$(LOCOHOST_IDLE_MINUTES=0 "$LH" idle --json --port "$P" | json "len(j['candidates'])")
                                                                     check "a protect.names pattern with * protects it" 0 "$r"
python3 - "$LH_RULES" <<'PY'
import json,sys; p=sys.argv[1]; j=json.load(open(p)); j['protect.names'].remove('Pyth*'); json.dump(j,open(p,'w'))
PY
LOCOHOST_IDLE_MINUTES=0 "$LH" close-idle --yes --port "$P" >/dev/null; check "close-idle --yes stops it, exit 0" 0 "$?"
check "and the port is free" no "$(lh_listening "$P")"
"$LH" stopped --json | grep -q "http.server";                       check "stopped keeps its restart command" 0 "$?"

echo "== Sol when Opus is out of usage"
lh_stop_all; lh_serve "$P"; "$LH" ready "$P" --timeout "$LH_READY" >/dev/null
# The idle verdict above was for the stopped instance. The new one on the same port and folder has the same finding id.
r=$(LOCOHOST_IDLE_MINUTES=0 "$LH" idle --json --port "$P" | json "len(j['candidates'])")
                                                                     check "a verdict for an earlier instance makes no candidate" 0 "$r"
r=$("$LH" list --json | json "'review' in [h for h in j['hosts'] if $P in h['ports']][0]")
                                                                     check "and list --json shows no verdict for it" False "$r"
r=$("$LH" explain "$P" | grep -c "fixture says so")
                                                                     check "and explain shows no earlier reason" 0 "$r"
RV_TEST_CLAUDE_LIMIT=1 OPENAI_API_KEY=sk-test "$LH" review --model auto --port "$P" --json >"$lh/luna.json" 2>/dev/null
r=$(json "j['model']" <"$lh/luna.json");                             check "auto falls back to Sol, without the API key" gpt-6.1-sol "$r"
r=$(json "'usage limit' in (j['note'] or '')" <"$lh/luna.json");     check "and notes why Opus was skipped" True "$r"
grep -q "SUPERSECRET123" "$RV_TEST_SENT";                            check "the api key value is not sent to Sol" 1 "$?"
lh_fresh
r=$("$LH" review --model luna --port "$P" --json | json "j['model']")
                                                                     check "OpenAI is always Sol: an old luna pref asks Sol" gpt-6.1-sol "$r"

echo "== modes, every auto run names the fixture port, so no other server is judged or stopped"
export LOCOHOST_IDLE_MINUTES=0 LOCOHOST_MIN_UPTIME_MINUTES=0
# A mode acts only when it is the mode set, as MMRunAction checks again right before it stops anything.
lh_plan() { lh_m=$1; shift; "$LH" mode "$lh_m" >/dev/null; "$LH" auto --mode "$lh_m" --port "$P" --json "$@" | json "j['plan'][0]['stop'] if j['plan'] else 'none'"; }
lh_why() { "$LH" auto --mode "$1" --port "$P" --dry-run --json | json "j['plan'][0]['why']"; }
# A session counts for a server only when it was active up to 60 s before the server started. Mark it active now,
# so a slow runner that reaches this point minutes after the section began still links the two.
python3 - "$LH_SESS/fixture-$$.jsonl" "$APPDIR" <<'PY'
import json, sys, datetime
t = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
with open(sys.argv[1], "a") as f:
    f.write(json.dumps({"type": "user", "timestamp": t, "cwd": sys.argv[2], "message": {"role": "user", "content": "Keep the fixture server up"}}) + "\n")
PY
lh_fresh
r=$(RV_TEST_GO=":$P" "$LH" review --mode eager --port "$P" --json | json "'Fixture summary: 1 items.' in j['summary']")
                                                                     check "the review writes a summary" True "$r"
# The reason itself is the value, so a failure shows which rule spoke first.
r=$(lh_why eager | cut -c1-28);                                       check "eager keeps a server whose agent session is active" "its agent session was active" "$r"
export CLAUDE_CONFIG_DIR="$MINMACS_HOME/no-sessions"   # from here on no session, so the mode decides
# A dry run with --review sends nothing. A fresh instance before each, so a model call would send it past the cache.
for v in auto close-idle; do
  lh_fresh
  RV_TEST_SENT="$lh/dry-sent-$v.json" "$LH" "$v" --model haiku --port "$P" --dry-run --review >/dev/null 2>&1
                                                                     check "$v --dry-run --review exits 0" 0 "$?"
  check "$v --dry-run --review sends nothing to a model" 0 "$(find "$lh" -maxdepth 1 -name "dry-sent-$v.json*" | wc -l | tr -d ' ')"
done
RV_TEST_GO=":$P" "$LH" review --mode proactive --port "$P" >/dev/null 2>&1
r=$(lh_plan idle);                                                   check "idle mode stops nothing" False "$r"
r=$(lh_plan proactive);                                              check "proactive waits for a long quiet" False "$r"
r=$(LOCOHOST_PROACTIVE_MINUTES=0 lh_plan proactive);                 check "proactive stops sure idle after the wait" True "$r"
r=$("$LH" stopped --json | json "j[0]['by']");                       check "stopped records the mode" proactive "$r"
check "and the port is free" no "$(lh_listening "$P")"
# A dry run names the mode it would set and sets nothing.
r="$("$LH" mode eager --dry-run 2>&1) / $("$LH" mode 2>&1)"
                                                                     check "mode --dry-run prints the mode it would set and keeps proactive" "eager / proactive" "$r"
r="$("$LH" mode eager --dry-run --json | json "j['expert'], j['mode'], j['dryRun']") / $("$LH" mode --json | json "j['mode'], j['dryRun']")"
                                                                     check "mode --dry-run --json says expert, mode and dryRun, and keeps proactive" "locohost eager True / proactive False" "$r"
r=$("$LH" open "$P" --dry-run --json | json "j['url'], j['opened'], j['dryRun']")
                                                                     check "open --dry-run --json says the URL and opens nothing" "http://localhost:$P False True" "$r"

lh_fresh
RV_TEST_UNSURE=":$P" RV_TEST_KEEP=":$P" "$LH" review --mode eager --port "$P" >/dev/null 2>&1
r=$(python3 -c "
import json,sys
hit=False
for line in open('$RV_TEST_SENT.judge'):
    line=line.strip()
    if not line: continue
    j=json.loads(line)
    hit = hit or any($P in f.get('ports',[]) for b in j.get('blocks',[]) for f in b.get('f',[]))
print(hit)")
                                                                     check "eager sends an unsure server to the judge" True "$r"
r=$(lh_plan eager --dry-run);                                        check "the judge keeps it when it shows evidence" False "$r"
r=$(lh_why eager | python3 -c "import sys; print(sys.stdin.read().startswith('evidence'))")
                                                                     check "and says what the evidence is" True "$r"
lh_fresh
RV_TEST_UNSURE=":$P" "$LH" review --mode eager --port "$P" >/dev/null 2>&1
r=$(LOCOHOST_MIN_UPTIME_MINUTES=30 lh_plan eager);                   check "eager never stops a server started minutes ago" False "$r"
r=$(lh_plan eager);                                                  check "eager stops it without evidence" True "$r"
check "and the port is free" no "$(lh_listening "$P")"
r=$("$LH" stopped --json | json "j[0]['by']");                       check "stopped records the mode" eager "$r"
"$LH" restart "$P" >/dev/null;                                       check "restart starts it again from its recorded command" 0 "$?"
"$LH" ready "$P" --http --timeout "$LH_READY" >/dev/null;                     check "and it answers again" 0 "$?"
RV_TEST_GO=":$P" "$LH" review --mode eager --port "$P" >/dev/null 2>&1
"$LH" keep "$P" four --dry-run >/dev/null 2>&1;                       check "keep refuses hours that are not a number" 2 "$?"
"$LH" keep "$P" --hours x --dry-run >/dev/null 2>&1;                 check "keep refuses --hours that is not a number" 2 "$?"
"$LH" keep "$P" --dry-run --hours >/dev/null 2>&1;                   check "keep with --hours last and no value exits 2" 2 "$?"
r=$("$LH" keep "$P" 1 --dry-run | cut -c1-5);                         check "keep --dry-run says what it would do" would "$r"
r=$(lh_plan eager --dry-run);                                        check "and keeps nothing" True "$r"
"$LH" keep "$P" 1 >/dev/null
"$LH" keep "$P" four >/dev/null 2>&1;                                check "a typo in hours exits 2" 2 "$?"
r=$("$LH" auto --mode eager --port "$P" --json | json "j['plan'][0]['why'].startswith('kept by you')")
                                                                     check "keep holds it back from eager" True "$r"
"$LH" keep "$P" 0 >/dev/null
r=$(lh_plan eager --dry-run);                                        check "and releasing it hands it back to the mode" True "$r"
"$LH" mode proactive >/dev/null
unset LOCOHOST_IDLE_MINUTES LOCOHOST_MIN_UPTIME_MINUTES
export CLAUDE_CONFIG_DIR="$CLAUDE_HOME_SAVED"

echo "== an agent that serves a port of its own"
# Claude Code's binary is named by its version and listens on a local port. A listener the registry knows as an agent
# is that agent's own port: named by the agent, and never stopped as an idle dev server, whatever its port. Before,
# such a listener below 49152 was a dev server named by its binary, and Eager and Close Idle stopped the agent.
# The fixture agent runs under a name of this run's own, from a user row in this section's support folder.
lh_an="lhagent$$"
clang -O1 tools/fakeagent.c -o "$lh/bin/$lh_an"
mkdir -p "$MINMACS_HOME/registry/agents"
sed "s/\"fakeagent\"/\"$lh_an\"/; s/\"fake-agent\"/\"lh-agent\"/; s/\"Fake Agent\"/\"Fixture Agent\"/" tools/fixtures/fake-agent.json >"$MINMACS_HOME/registry/agents/lh-agent.json"
check "the fixture agent's row passes the validator" 0 "$(python3 tools/validate_row.py "$MINMACS_HOME/registry/agents/lh-agent.json" >/dev/null 2>&1; echo $?)"
AP=$("$LH" free $((P + 1))); lh_scope "$AP"
( (cd "$lh/app" && exec "$lh/bin/$lh_an" --listen "$AP" --pidfile "$lh/agent.pid") >/dev/null 2>&1 & )
"$LH" ready "$AP" --timeout "$LH_READY" >/dev/null;                            check "the fixture agent listens on a port below 49152" "0 yes" "$? $([ "$AP" -lt 49152 ] && echo yes || echo no)"
lh_apid=$(cat "$lh/agent.pid" 2>/dev/null); procs="$procs $lh_apid"
"$PORT" register-spawned "$lh_apid"
check "the protected fixture agent is registered for the stop checks" 0 "$?"
lh_ah() { "$LH" list --json | json "(lambda h: ' | '.join(str(h[k]) for k in ('kind', 'framework', 'agent', 'agentPid', 'launcher')))([h for h in j['hosts'] if $AP in h['ports']][0])"; }
r=$(lh_ah)
check "it is listed as the agent's own port, named by the agent, its own agent, and not started by itself" "agent | Fixture Agent | Fixture Agent | $lh_apid | no" \
  "$(printf '%s' "$r" | awk -F' [|] ' '{ printf "%s | %s | %s | %s | %s", $1, $2, $3, $4, (index($5, "Fixture Agent") ? "yes" : "no") }')"
"$LH" who "$AP" | grep -q "Fixture Agent, its own port";              check "who says whose port it is" 0 "$?"
export LOCOHOST_IDLE_MINUTES=0 LOCOHOST_MIN_UPTIME_MINUTES=0
RV_TEST_SENT="$lh/sent-agent.json" RV_TEST_GO=":$AP" "$LH" review --mode eager --port "$AP" >/dev/null 2>&1; check "a review of it runs" 0 "$?"
check "a rule keeps it before the model is asked" no "$([ -s "$lh/sent-agent.json" ] && grep -q "$AP" "$lh/sent-agent.json" && echo yes || echo no)"
r=$("$LH" idle --json --port "$AP" | json "len(j['candidates'])");  check "it is never an idle candidate" 0 "$r"
"$LH" mode eager >/dev/null
r=$("$LH" auto --mode eager --port "$AP" --json | json "len([x for x in j['plan'] if x['stop']])"); check "Eager plans no stop of it" 0 "$r"
"$LH" close-idle --yes --port "$AP" >/dev/null 2>&1
"$LH" mode proactive >/dev/null
check "and after Eager and Close Idle the agent still runs and listens" "yes yes" \
  "$(kill -0 "$lh_apid" 2>/dev/null && echo yes || echo no) $(lh_listening "$AP")"
unset LOCOHOST_IDLE_MINUTES LOCOHOST_MIN_UPTIME_MINUTES
# Stop only the fixture: its pid, checked by its own name first.
[ -n "$lh_apid" ] && [ "$(ps -o comm= -p "$lh_apid" 2>/dev/null | xargs basename 2>/dev/null)" = "$lh_an" ] && kill "$lh_apid" 2>/dev/null
procs=$(printf '%s' "$procs" | sed "s/ $lh_apid\$//; s/ $lh_apid / /")
rm -f "$MINMACS_HOME/registry/agents/lh-agent.json" "$lh/agent.pid"

echo "== where a server runs"
W=$("$LH" free $((P + 1))); lh_scope "$W"
# A shell that stays above the server, as a tmux pane's shell does. The fake tmux names that shell's pid as a pane.
( ( cd "$lh/app" && exec sh -c "python3 -c '$LH_PY' $W plain '$lh/pids' & echo \$\$ > '$lh/pane.pid'; wait" ) >/dev/null 2>&1 & )
"$LH" ready "$W" --timeout "$LH_READY" >/dev/null
printf '%s\t%%7\tlocohost-test-%s\t0\tfixture\t0\n' "$(cat "$lh/pane.pid")" "$$" > "$lh/tmux.panes"
r=$("$LH" where "$W" --json | json "j.get('kind','none')")
check "where names the tmux pane a server runs in" tmux "$r"
# Go To from the menu runs tmux, which can take seconds. It must run off main, so the menu's main thread never waits.
if [ "$LH" = "$lh/bin/locohost" ]; then
  : >"$lh/tmux.goto"; echo 2 >"$lh/tmux.slow"
  r=$("$lh/bin/MinMacs" _gotime "$W" 2>/dev/null)
  rm -f "$lh/tmux.slow"
  check "Go To from the menu returns to main at once" yes "$([ -n "$r" ] && [ "$r" -lt 10 ] && echo yes || echo no)"
  check "  and still selects the pane, off main" 1 "$(grep -c '^select-pane' "$lh/tmux.goto")"
  : >"$lh/tmux.goto"
  r=$("$LH" where "$W" --go --json | json "j.get('went')")
  check "where --go --json says it went" True "$r"
  check "  and selects the pane" 1 "$(grep -c '^select-pane' "$lh/tmux.goto")"
fi
kill "$(cat "$lh/pane.pid")" 2>/dev/null
lh_stop_all

echo "== a failed review closes nothing"
lh_fresh
RV_TEST_CLAUDE_LIMIT=1 MINMACS_CODEX=/usr/bin/false "$LH" review --model auto --port "$P" >/dev/null 2>&1
                                                                     check "both models failing exits 1" 1 "$?"
MINMACS_CLAUDE=/usr/bin/false "$LH" review --model haiku --port "$P" >/dev/null 2>&1; check "review reports failure with exit 1" 1 "$?"
r=$(LOCOHOST_IDLE_MINUTES=0 "$LH" idle --json --port "$P" | json "len(j['candidates'])")
                                                                     check "and nothing is a candidate" 0 "$r"
"$LH" close "$P" --yes >/dev/null;                                   check "close <port> --yes stops one server" 0 "$?"

echo "== a server that ignores SIGTERM"
lh_stop_all; lh_serve "$P" stubborn; "$LH" ready "$P" --timeout "$LH_READY" >/dev/null
"$LH" close "$P" --yes >/dev/null; rc=$?;                            check "close leaves it running, exit 1" 1 "$rc"
check "still listening" yes "$(lh_listening "$P")"
"$LH" close "$P" --yes --force >/dev/null;                           check "close --force kills it, exit 0" 0 "$?"
check "and the port is free" no "$(lh_listening "$P")"

echo "== D3: nobody at the terminal, and nothing waits"
# script gives a command a TTY of its own, so a check can tell a person at a terminal from none. Its input stays
# open a few seconds with nothing in it, since script ends its command when its own input ends. Each run has a limit.
lh_t() { perl -e 'alarm shift; exec @ARGV' 30 "$@"; }
lh_up() { lh_stop_all; lh_serve "$P"; "$LH" ready "$P" --timeout "$LH_READY" >/dev/null; }
lh_up
lh_t "$LH" close "$P" </dev/null >/dev/null 2>&1;                    check "D3: close with no TTY and no --yes stops it as --yes does" "0 no" "$? $(lh_listening "$P")"
lh_up
lh_t "$LH" close "$P" --force </dev/null >"$lh/force.out" 2>&1;      check "D3: close --force with nobody there is refused, exit 2, and the server runs" "2 yes" "$? $(lh_listening "$P")"
check "D3: and it says to add --yes for SIGKILL" 1 "$(grep -c 'nobody is at the terminal to confirm it. Add --yes' "$lh/force.out")"
lh_t env MINMACS_UNATTENDED=0 "$LH" close "$P" </dev/null >/dev/null 2>&1
                                                                     check "D3: MINMACS_UNATTENDED=0 with no TTY reads nothing and refuses, exit 2" "2 yes" "$? $(lh_listening "$P")"
sleep 10 | lh_t script -q /dev/null "$LH" close "$P" >"$lh/tty.out" 2>&1; lh_rc=$?
# The minmacs binary asks at its own TTY. test/locohost/lhcli.m runs the verb as the app does, where no TTY is at hand,
# so a person there is told to add --yes.
if [ "$LH" = "$lh/bin/locohost" ]; then lh_want="2 0 yes"; else lh_want="1 1 yes"; fi
check "D3: a person at a TTY is still asked, or told to add --yes, and nothing stops" "$lh_want" "$lh_rc $(grep -c 'y/N' "$lh/tty.out") $(lh_listening "$P")"
sleep 10 | lh_t env MINMACS_UNATTENDED=1 script -q /dev/null "$LH" close "$P" >"$lh/tty1.out" 2>&1
check "D3: MINMACS_UNATTENDED=1 at a TTY asks nothing and stops it" "0 0 no" "$? $(grep -c 'y/N' "$lh/tty1.out") $(lh_listening "$P")"
lh_up
lh_t env LOCOHOST_IDLE_MINUTES=0 "$LH" close-idle --port "$P" </dev/null >/dev/null 2>&1
check "D3: close-idle with no TTY and no --yes ends within its limit" yes "$([ $? -lt 128 ] && echo yes || echo no)"
lh_stop_all

echo "== 2.0: verbs, restore and the core"
"$LH" verbs >"$lh/verbs.txt" 2>/dev/null || "$lh/bin/locohost" verbs >"$lh/verbs.txt" 2>/dev/null
for v in hosts where review restore; do
  check "MMExpert registers the $v verb" yes "$(cut -f1 "$lh/verbs.txt" | grep -qx "$v" && echo yes || echo no)"
done
check "every 1.x verb is registered" 0 "$(for v in list who explain ready free waste summary auto mode idle close-idle close open stopped restart keep rules; do cut -f1 "$lh/verbs.txt" | grep -qx "$v" || echo "$v"; done | grep -c .)"
check "the 1.x verbs say so in their usage" 0 "$(awk -F'\t' '$1!="hosts" && $1!="where" && $1!="review" && $1!="restore" && $1!="legacyName" && $1!="registered" && $3 !~ /^locohost /' "$lh/verbs.txt" | grep -c .)"
check "the legacy name is locohost" locohost "$(awk -F'\t' '$1=="legacyName" {print $2}' "$lh/verbs.txt")"
check "LocoHost registers itself with Core" yes "$(awk -F'\t' '$1=="registered" {print $2}' "$lh/verbs.txt")"
lh_stop_all; lh_serve "$P"; "$LH" ready "$P" --timeout "$LH_READY" >/dev/null
r=$("$LH" hosts "$P" --json | json "j['framework']");                check "hosts <port> explains one port" "Python http.server" "$r"
check "hosts <port> names no LocoHost" 0 "$("$LH" hosts "$P" | grep -c LocoHost)"
r=$("$LH" hosts "$P" --json | json "'SUPERSECRET123' in json.dumps(j['reviewFacts'])")
                                                                     check "and what the review would get is redacted" False "$r"
r=$("$LH" hosts --json | json "any($P in h['ports'] for h in j['hosts'])"); check "hosts lists every localhost" True "$r"
# A second fixture in a folder whose name is too long for the project column, so the row cuts it.
LH_LONG="$lh/a-project-folder-with-a-name-far-too-long-for-its-column"
mkdir -p "$LH_LONG"; LP=$("$LH" free $((P + 7))); lh_scope "$LP"
( ( cd "$LH_LONG" && exec python3 -c "$LH_PY" "$LP" plain "$lh/pids" ) >/dev/null 2>&1 & )
"$LH" ready "$LP" --timeout "$LH_READY" >/dev/null
# Each column of the text table starts where its header does, counted in characters, for every row.
r=$("$LH" hosts | python3 -c "
import sys
lines = sys.stdin.read().split('\n')
head = lines[0]
cols = [head.index(w) for w in ('what', 'project', 'up ', 'state', 'started by')]
rows = [l for l in lines[1:] if l[3:4].isdigit()]
bad = [l for l in rows if any(len(l) > c and (l[c - 1] != ' ' or l[c] == ' ') for c in cols)]
long = [l for l in rows if l[3:].startswith('$LP ')]
print('%d %d %s' % (len(rows) > 1, len(bad), 'cut' if long and '\u2026' in long[0][cols[1]:cols[2]] else 'whole'))")
check "hosts: every column starts under its header, a cut name too" "1 0 cut" "$r"
if [ "$LH" = "$lh/bin/locohost" ]; then
  # The menu, cards, badge and label on the main thread read what the snapshot holds: no undo log, no keeps file.
  check "the menu on main reads no undo log and no keeps file" "0 0" "$("$lh/bin/MinMacs" _menureads 2>/dev/null | cut -d' ' -f1,2)"
  # DESIGN.md: no parentheses in shown words. An app named "T3 Code (Beta)" that started a server reads "T3 Code Beta"
  # in its row and card, the rest of the row as before, and the host still stores the app's own name.
  "$lh/bin/MinMacs" _parens >"$lh/parens.json" 2>/dev/null
  pq() { json "$1" <"$lh/parens.json"; }
  check "a launcher with parentheses gives rows and cards with none" "[]" "$(pq "j['parens']")"
  check "the service row names the app without them, the rest unchanged" "['T3 Code Beta', '100 MB', 'up 1m']" "$(pq "j['rows']['locohost:server:svc']")"
  check "the dev row's client reads the same way" "['Python', '20 MB', 'in Firefox Beta']" "$(pq "j['rows']['locohost:server:dev']")"
  check "the card says who started it without them" "1m, started by python3 -c · T3 Code Beta" "$(pq "j['cards']['locohost:server:dev']['Up']")"
  check "and where it is open" "20 MB · 0% CPU · open in Firefox Beta" "$(pq "j['cards']['locohost:server:dev']['Uses']")"
  check "the host still stores the app's own name" "postgres · T3 Code (Beta) ['Firefox (Beta)']" "$(pq "j['stored']['launcher'] + ' ' + str(j['stored']['clients'])")"
fi
"$LH" close 1 --yes --dry-run >/dev/null 2>"$lh/nohost.err"; rc=$?
check "close with no localhost there exits 1 and names the list command" "1 1" "$rc $(grep -c '^no localhost on 1\. See locohost list\.$' "$lh/nohost.err")"
"$LH" close "$P" --yes --dry-run >/dev/null;                         check "close --dry-run exits 0" 0 "$?"
check "and stops nothing" yes "$(lh_listening "$P")"
"$LH" close "$P" --yes >/dev/null
rid=$("$LH" restore --json | json "[x['rid'] for x in j if x['port'] == $P][0]")
check "restore lists the stop with its record id" yes "$([ -n "$rid" ] && echo yes || echo no)"
# The port of a stop that can still be undone is not free: a server put there would make its Restore fail.
r=$("$LH" free "$P" --json 2>/dev/null | json "j['port'] > $P and any(x['port'] == $P and x['rid'] == '$rid' for x in j['skipped'])")
check "locohost: free skips the port of a restorable stopped server" "True 1" "$r $("$LH" free "$P" 2>&1 >/dev/null | grep -c "^skipped :$P, kept for ")"
# The list only reads the undo log, so it runs with no app; starting one again still needs the app.
MINMACS_COLD=1 "$lh/real/locohost" restore --json >"$lh/coldrestore.json" 2>/dev/null; rc=$?
r=$(json "any(x['rid'] == '$rid' for x in j)" <"$lh/coldrestore.json" 2>/dev/null)
check "cold, restore with no argument exits 0 and lists the stop" "0 True" "$rc $r"
MINMACS_COLD=1 "$lh/real/locohost" restore "$P" >/dev/null 2>&1;     check "cold, restore <port> needs the app" 3 "$?"
# close checks its words before it asks for the app (a39cdafa4); the shell fixture's fake close cannot show that.
MINMACS_COLD=1 "$lh/real/locohost" close >/dev/null 2>"$lh/close.err"; check "cold, locohost close with no port exits 2 with its usage" "2 1" "$? $(grep -c '^usage: locohost close' "$lh/close.err")"
"$LH" restore "$rid" >/dev/null;                                     check "restore <record id> starts it again" 0 "$?"
"$LH" ready "$P" --http --timeout "$LH_READY" >/dev/null;                     check "and it answers again" 0 "$?"
r=$("$LH" stopped --json | json "[x['state'] for x in j if x['rid'] == '$rid'][0]"); check "the record reads restored" restored "$r"
"$LH" restore "$rid" >/dev/null 2>&1;                                check "a second restore of the same record is refused" 1 "$?"
r=$("$LH" restore "$rid" --dry-run 2>/dev/null); rc=$?
check "a dry run of a restored record exits 1 and says why" "1 would not restore $rid: its record is restored" "$rc $r"
r=$("$LH" restore nosuch --dry-run 2>&1); rc=$?
check "locohost restore nosuch --dry-run names the list command" "1 1" "$rc $(printf '%s\n' "$r" | grep -c 'no stopped server has record nosuch\. locohost restore with no argument lists them\.')"
r=$(python3 -c "import sqlite3; c=sqlite3.connect('$MINMACS_HOME/minmacs.sqlite'); print(c.execute(\"select count(*) from rows where tbl='undo' and expert='locohost'\").fetchone()[0] > 0)" 2>&1)
check "stops are undo records in Core's log" True "$r"
# Legacy #48: no registry row declares socket_activity. LocoHost decides socket activity from Senses' sockets.
check "no registry row declares socket_activity" 0 "$(grep -l socket_activity registry/agents/*.json registry/schema.json | grep -c .)"
check "the expert never runs lsof, nettop, ps or pmset" 0 "$(grep -nE '"[^"]*(lsof|nettop|pmset|/bin/ps)[^"]*"' Sources/Experts/LocoHost/*.m | grep -c .)"
check "the expert lists no processes or sockets itself" 0 "$(grep -nE 'proc_listpids|PROC_PIDLISTFDS|KERN_PROC_ALL|proc_pidfdinfo' Sources/Experts/LocoHost/*.m | grep -c .)"
# Invariant 2: the CLI's cold facts come from Sources/CLI. LocoHost has no fact source of its own and takes no sample.
check "the expert has no fact source and takes no sample" 0 "$(grep -nE 'MMFactSource|sampleNow|factsFor:\(uint64_t|freshFactsFor' Sources/Experts/LocoHost/*.m | grep -c .)"
check "the expert prints only through MMArgs" 0 "$(grep -nE '(^|[^a-zA-Z_])printf\(' Sources/Experts/LocoHost/*.m | grep -vE '\[y/N\]|initWithData:d' | grep -c .)"
# Git facts come from Core's repo index. LocoHost reads no git file and runs no git.
check "the expert reads no git file and runs no git" 0 "$(grep -nE '"HEAD"|/\.git|gitdir|MMGit\(|ls-files|@"index"' Sources/Experts/LocoHost/*.m | grep -c .)"
check "MMLHGitOf reads the repo index's worktree and facts" "1 1" \
  "$(grep -c 'MMRepoIndex.shared worktreeAt:' Sources/Experts/LocoHost/MMLHScan.m) $(grep -c 'MMRepoIndex.shared factsFor:wt wait:NO' Sources/Experts/LocoHost/MMLHScan.m)"
check "the expert never asks the model itself" 0 "$(grep -nE 'MMModel|claudePath|codexPath|NSTask' Sources/Experts/LocoHost/*.m | grep -c .)"
check "the expert never signals a process itself" 0 "$(grep -nE '[^a-zA-Z_]kill\(' Sources/Experts/LocoHost/*.m | grep -c .)"
check "the expert names no .env file in its code" 0 "$(grep -nE '@"[^"]*\.env("|[^a-zA-Z])' Sources/Experts/LocoHost/*.m | grep -c .)"
echo "-- a project file that is a named pipe, issue #96"
. ./test/locohost/pipes.sh
lh_stop_all

echo "== the menu and cards, rendered"
lh_r="$lh/render"
if BUILD_DIR="$lh/render-build" tools/render.sh "$lh_r" >"$lh/render.log" 2>&1; then lh_ok=0; else lh_ok=1; tail -20 "$lh/render.log"; fi
check "tools/render.sh passes every DESIGN.md check" 0 "$lh_ok"
check "the LocoHost menu follows DESIGN.md rules 3 and 4" 1 "$(grep -c '^ok    locohost: the menu follows' "$lh_r/checks.txt" 2>/dev/null)"
check "the LocoHost cards follow the card rules" 0 "$(grep -E '^FAIL  locohost' "$lh_r/checks.txt" 2>/dev/null | grep -c .)"
lh_png=0
for m in light dark contrast-light contrast-dark; do [ -s "$lh_r/locohost-menu-$m.png" ] && lh_png=$((lh_png+1)); done
check "the LocoHost menu renders in light, dark and Increase Contrast" 4 "$lh_png"
check "every LocoHost card renders in four appearances" 0 "$(for c in $(ls "$lh_r" | grep -v contrast | sed -n 's/^locohost-card-\(.*\)-light\.png$/\1/p'); do for m in dark contrast-light contrast-dark; do [ -s "$lh_r/locohost-card-$c-$m.png" ] || echo "$c-$m"; done; done | grep -c .)"
procs="$procs $(ls "$lh/pids" 2>/dev/null | sed 's/pid-//' | tr '\n' ' ')"
lh_stop_all
check "the listener no fixture owns ran through the whole section" yes "$(kill -0 "$lh_opid" 2>/dev/null && [ -n "$OP" ] && "$PORT" listening "$OP" && echo yes || echo no)"
# Stop only the listener this section started: its own pid, then take it back out of procs.
kill "$lh_opid" 2>/dev/null; wait "$lh_opid" 2>/dev/null
procs=$(printf '%s' "$procs" | sed "s/ $lh_opid\$//; s/ $lh_opid / /")
unset MINMACS_CLAUDE MINMACS_CODEX RV_TEST_SENT MINMACS_TMUX MINMACS_CMUX LOCOHOST_TEST_PORTS LH_REGISTER_TOOL
export MINMACS_HOME="$lh_top"
