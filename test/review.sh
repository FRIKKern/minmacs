# Issues #17, #32, #33, #34 and #36: the review broker. Sourced by test.sh after core.
# Builds test/review/rv.m with Sources/Core and runs it against the fake CLIs in test/review, ported from LocoHost.
# The real claude and codex are never run: MINMACS_CLAUDE and MINMACS_CODEX always name a fake or a path that fails.
# Every file the broker writes goes to $MINMACS_HOME/review, and every fixture lives in $MINMACS_HOME/rv.

. "$ROOT/test/privacy/check.sh"
. "$ROOT/test/cli/check.sh"

rv_dir="$MINMACS_HOME/rv"
mkdir -p "$rv_dir"
RV="$rv_dir/rv"
# The flags of build.sh, for this machine's arch only. Every Core .m goes in, so the merged Store and Graph are used once they land.
if clang -DMM_TESTS -fobjc-arc -O2 -Wall -mmacosx-version-min=14.0 -ISources \
     -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore -lsqlite3 \
     $(find Sources/Core -name '*.m' | LC_ALL=C sort) test/review/rv.m -o "$RV" >"$rv_dir/clang.log" 2>&1; then
  check "test/review/rv.m builds with no warnings" 0 "$(grep -c "warning:" "$rv_dir/clang.log")"
else
  check "test/review/rv.m builds" 0 1
  tail -20 "$rv_dir/clang.log"
fi

export MINMACS_CLAUDE="$ROOT/test/review/fakeclaude.py" MINMACS_CODEX="$ROOT/test/review/fakecodex.py"
export RV_TEST_SENT="$rv_dir/sent.json"
rv_app="$rv_dir/fixture-app"
mkdir -p "$rv_app"
printf 'API_TOKEN=ENVSECRET999\n' >"$rv_app/.env"
rv_fx() { rv_n=$1; shift; python3 -I test/review/fixture.py "$rv_dir/$rv_n.json" "$rv_n" "$@"; }   # expert folder [--move part]...
rv_fresh() { rm -f "$RV_TEST_SENT" "$RV_TEST_SENT".*; }
rv_get() { json "$1" <"$rv_dir/out.json"; }
rv_sent() { python3 -c "
import json, sys
calls = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
j = calls[-1]
items = [f for c in calls for b in c['blocks'] for f in b['f']]
print($1)" "$RV_TEST_SENT"; }

echo "  -- checks without a model"
"$RV" unit >"$rv_dir/unit.out" 2>&1
check "rv unit runs" 0 "$?"
rv_tab=$(printf '\t')
while IFS="$rv_tab" read -r rv_n rv_w rv_g; do check "$rv_n" "$rv_w" "$rv_g"; done <"$rv_dir/unit.out"

echo "  -- review with the fake CLI, LocoHost's checks"
rv_fx lh "$(cd "$rv_app" && pwd -P)" >/dev/null; rv_fresh
RV_TEST_GO="#dev" ANTHROPIC_API_KEY=sk-ant-test "$RV" review "$rv_dir/lh.json" >"$rv_dir/out.json"
check "review with the fake CLI succeeds, without the API key" 0 "$?"
grep -q "SUPERSECRET123" "$RV_TEST_SENT";                        check "the api key value is not sent" 1 "$?"
grep -q "hunter2" "$RV_TEST_SENT";                               check "the URL password is not sent" 1 "$?"
grep -q "http.server" "$RV_TEST_SENT";                           check "the rest of the command is sent" 0 "$?"
grep -q "fixture-app" "$RV_TEST_SENT";                           check "the package.json name is sent" 0 "$?"
grep -q "ENVSECRET999" "$RV_TEST_SENT";                          check ".env contents are never sent" 1 "$?"
grep -q "Fixture session" "$RV_TEST_SENT";                       check "the agent session title is sent" 0 "$?"
grep -q "HUNTER77" "$RV_TEST_SENT";                              check "a secret in the session prompt is redacted" 1 "$?"
grep -qF "$REAL_HOME/" "$RV_TEST_SENT";                               check "the home folder is never sent" 1 "$?"
grep -qF '"~/Documents/fixture-app"' "$RV_TEST_SENT";            check "a path in the home folder is sent as ~" 0 "$?"
check "null facts are dropped, false and zero are sent" "['dirty', 'locked']" "$(rv_sent "sorted(k for f in items for k in f if k in ('locked', 'dirty', 'pr'))")"
check "one block per workstream, and one without an owner" 3 "$(rv_sent "len(j['blocks'])")"
check "the input is compact JSON with sorted keys" True \
  "$(python3 -c "import json,sys; l=open(sys.argv[1]).readline().strip(); print(l == json.dumps(json.loads(l), sort_keys=True, separators=(',', ':'), ensure_ascii=False))" "$RV_TEST_SENT")"
check "the facts come before now" True "$(python3 -c "import sys; l=open(sys.argv[1]).readline(); print(l.index('\"blocks\"') < l.index('\"now\"'))" "$RV_TEST_SENT")"
check "every finding gets a verdict" 5 "$(rv_get "len(j['verdicts'])")"
check "the verdict is in the expert's words" "idle go" "$(rv_get "' '.join(v['word'] + ' ' + v['kind'] for k, v in j['verdicts'].items() if k.endswith('#dev'))")"
check "and the others in its keep word" "in_use" "$(rv_get "sorted(set(v['word'] for k, v in j['verdicts'].items() if not k.endswith('#dev')))[0]")"
check "the review writes a summary, totals from code" "5 findings: 4 in use, 1 idle. Fixture summary: 5 items." "$(rv_get "j['summary']")"
check "one call for five findings" 1 "$(rv_get "len(j['calls'])")"
check "uncached is input, cache writes and output" 360 "$(rv_get "j['calls'][0]['uncached']")"
check "cache writes are split by TTL" "100 200 1000 30" "$(rv_get "' '.join(str(j['calls'][0][k]) for k in ('cache_write_5m', 'cache_write_1h', 'cache_read', 'thinking'))")"
check "the list cost is the CLI's" 0.0001 "$(rv_get "j['calls'][0]['list_cost_usd']")"
check "the budget counts the call" 360 "$(rv_get "j['uncached_today']")"
check "the call ran in its own folder" yes "$(python3 -c "import json,sys; c=json.loads(open(sys.argv[1]).readline()); print('yes' if '/review/calls/call.' in c['cwd'] else c['cwd'])" "$RV_TEST_SENT.calls")"
check "and the folder is gone after" no "$(python3 -c "import json,os,sys; c=json.loads(open(sys.argv[1]).readline()); print('yes' if os.path.exists(c['cwd']) else 'no')" "$RV_TEST_SENT.calls")"
check "the first review of the day asks a five minute cache" 5m "$(python3 -c "import json,sys; print(json.loads(open(sys.argv[1]).readline())['ttl'])" "$RV_TEST_SENT.calls")"
check "the review is saved, and lastFor reads it" True "$(rv_get "j['last_matches']")"

echo "  -- private text in finding IDs and facts"
rv_fx privatenames "$rv_app" >/dev/null; rv_fresh
python3 -I - "$rv_dir/privatenames.json" "$REAL_HOME" <<'PY'
import json
import sys
from pathlib import Path

path = Path(sys.argv[1])
fixture = json.loads(path.read_text())
home = Path(sys.argv[2])
account = str(home) if str(home.parent) in ("/Users", "/System/Volumes/Data/Users") else "/Users/Fixture"
dev, api = fixture["findings"][:2]
dev["id"] = f"privatenames:server:{account}-fixture-build-agent/code#dev"
api["id"] = f"privatenames:server:{home}/fixture-code#api"
dev["facts"]["command"] = "export DATABASE_PASSWORD=fixture-first,fixture-second=fixture-third"
dev["facts"]["agent_session"]["first_prompt"] = '{"password":\n  "fixture-json-value"}'
dev["facts"]["project"]["description"] = "password:\n  fixture-yaml-first\n  fixture-yaml-second\nmode: test"
path.write_text(json.dumps(fixture))
PY
"$RV" review "$rv_dir/privatenames.json" --model opus --batch 2 --judge >"$rv_dir/out.json"
check "review: the fake model answers for all original finding IDs" "5 5" \
  "$(rv_get "str(j['review_decided'].get('model')) + ' ' + str(len(j['verdicts']))")"
check "review: private IDs are aliased in the review, judge and summary" True "$(python3 -I - "$RV_TEST_SENT" <<'PY'
import json
import sys
from pathlib import Path

def ids(suffix):
    calls = [json.loads(line) for line in Path(sys.argv[1] + suffix).read_text().splitlines()]
    return [f['id'] for c in calls for f in (c['lines'] if 'lines' in c else [f for b in c['blocks'] for f in b['f']])]

print(all(len(sent) == 5 and sum(i.startswith('mm-review-item-') for i in sent) == 2
          for sent in (ids(''), ids('.judge'), ids('.summary'))))
PY
)"
check "review: the judge's replies attach to the exact original IDs" True "$(python3 -I - "$rv_dir/privatenames.json" "$rv_dir/out.json" <<'PY'
import json
import sys

with open(sys.argv[1]) as f:
    original = {finding['id'] for finding in json.load(f)['findings']}
with open(sys.argv[2]) as f:
    verdicts = json.load(f)['verdicts']
print(set(verdicts) == original and all(v['decided_by'] == 'judge' for v in verdicts.values()))
PY
)"
check "review: shell, JSON and YAML secrets are redacted in outbound facts" True \
  "$(rv_sent "any(f.get('command') == 'export DATABASE_PASSWORD=<redacted>' and
                f['agent_session']['first_prompt'] == '{\"password\":\\n  \"<redacted>\"}' and
                f['project']['description'] == 'password:\\n  <redacted>\\nmode: test' for f in items)")"

echo "  -- the fingerprint cache"
rv_fresh
"$RV" review "$rv_dir/lh.json" >"$rv_dir/out.json"
check "an unchanged finding is not sent again" 0 "$(rv_get "len(j['calls'])")"
check "and the CLI never ran" no "$([ -e "$RV_TEST_SENT.calls" ] && echo yes || echo no)"
check "its verdict is carried over in its own words" "idle 5" "$(rv_get "[v['word'] for k, v in j['verdicts'].items() if k.endswith('#dev')][0] + ' ' + str(j['decided'].get('cache'))")"
check "nothing moved, so the words of the summary stay" "5 findings: 4 in use, 1 idle. Fixture summary: 5 items." "$(rv_get "j['summary']")"
rv_fx lh "$(cd "$rv_app" && pwd -P)" --move "#api" >/dev/null; rv_fresh
"$RV" review "$rv_dir/lh.json" >"$rv_dir/out.json"
check "a moved fingerprint sends only that finding" "1 #api" "$(rv_sent "str(len(items)) + ' ' + items[0]['id'][-4:]")"
check "the next review within the hour asks a one hour cache" 1h "$(python3 -c "import json,sys; print(json.loads(open(sys.argv[1]).readline())['ttl'])" "$RV_TEST_SENT.calls")"
check "the history holds every review" 3 "$(rv_get "j['history']")"

echo "  -- the instance key and Core's context, issue #33"
rv_fx lh "$(cd "$rv_app" && pwd -P)" --move "#api" --restart "#api" >/dev/null; rv_fresh
"$RV" review "$rv_dir/lh.json" >"$rv_dir/out.json"
check "a new instance is sent again, though its fingerprint holds" "1 #api" "$(rv_sent "str(len(items)) + ' ' + items[0]['id'][-4:]")"
rv_fx lh "$(cd "$rv_app" && pwd -P)" --move "#api" --restart "#api" --head def >/dev/null; rv_fresh
"$RV" review "$rv_dir/lh.json" >"$rv_dir/out.json"
check "a new HEAD sends that workstream's findings again, and no other" "#api #dev" "$(rv_sent "' '.join(sorted(f['id'][-4:] for f in items))")"
check "each verdict keeps the context it was made for" True "$(rv_get "all(v['context'].startswith('gdef|') for k, v in j['verdicts'].items() if k.endswith(('#dev', '#api')))")"
"$RV" review "$rv_dir/lh.json" >"$rv_dir/out.json"
check "with nothing moved, the cache carries all five" 5 "$(rv_get "j['review_decided'].get('cache')")"

echo "  -- rules first: Core's work keeps and the triage count, issue #32"
rv_fx keeps "$rv_app" --keep "#web" >/dev/null; rv_fresh
"$RV" review "$rv_dir/keeps.json" >"$rv_dir/out.json"
check "a finding with a work keep is kept by Core's rule" "core.work-keeps in_use" "$(rv_get "' '.join([v['decided_by'] + ' ' + v['word'] for k, v in j['verdicts'].items() if k.endswith('#web')])")"
grep -q "#web" "$RV_TEST_SENT";                                  check "and never reaches the model" 1 "$?"
check "the review counts what decided each finding" "1 4 4" "$(rv_get "str(j['review_decided'].get('core.work-keeps')) + ' ' + str(j['review_decided'].get('model')) + ' ' + str(j['sent'])")"
"$RV" review "$rv_dir/keeps.json" >"$rv_dir/out.json"
check "a rule decides again on the next review, and is not carried" "1 4" "$(rv_get "str(j['review_decided'].get('core.work-keeps')) + ' ' + str(j['review_decided'].get('cache'))")"

echo "  -- one fact block per workstream, issue #34"
rv_fx blocks "$rv_app" >/dev/null; rv_fresh
"$RV" review "$rv_dir/blocks.json" --shared agent_session,branch >"$rv_dir/out.json"
rv_line() { python3 -c "
import json, sys
j = json.loads(open(sys.argv[1]).readline())
print($1)" "$RV_TEST_SENT"; }
check "a fact both servers of a workstream share is sent once, in ws" "{'branch': 'main'} 0" \
  "$(rv_line "[b.get('ws') for b in j['blocks'] if len(b['f']) == 2 and any('#dev' in f['id'] for f in b['f'])][0], sum('branch' in f for b in j['blocks'] for f in b['f'])")"
check "a shared key with different values stays with each finding" 1 "$(rv_line "sum('agent_session' in f for b in j['blocks'] for f in b['f'])")"
check "a fact every finding shares is sent once, in all" "{'quiet_after_minutes': 30} 0" \
  "$(rv_line "j.get('all'), sum('quiet_after_minutes' in f for b in j['blocks'] for f in b['f'])")"
check "only the block whose findings share a value gets ws" 1 "$(rv_line "sum('ws' in b for b in j['blocks'])")"
check "the model still reads every finding" 5 "$(rv_get "len(j['verdicts'])")"
check "the system prompt says how the blocks read" True "$(python3 -c "import json,sys; print(json.loads(open(sys.argv[1]).readline())['note'])" "$RV_TEST_SENT.calls")"

echo "  -- rules first"
rv_fx rules "$rv_app" >/dev/null; rv_fresh
"$RV" review "$rv_dir/rules.json" --rules >"$rv_dir/out.json"
check "a rule decides the service without the model" "test.service-keeps in_use" "$(rv_get "' '.join([v['decided_by'] + ' ' + v['word'] for k, v in j['verdicts'].items() if k.endswith('postgres')])")"
grep -q "service:postgres" "$RV_TEST_SENT";                      check "and it is not sent" 1 "$?"
check "the broker counts what each rule decides" "1 4" "$(rv_get "str(j['decided'].get('test.service-keeps')) + ' ' + str(j['decided'].get('model'))")"

echo "  -- batches in parallel"
rv_fx batch "$rv_app" >/dev/null; rv_fresh
"$RV" review "$rv_dir/batch.json" --batch 2 --parallel 3 >"$rv_dir/out.json"
check "three batches and one summary call" 4 "$(rv_get "len(j['calls'])")"
check "all three parallel calls and the summary carry a dollar limit" True "$(python3 -I -c '
import json, sys
caps = [json.loads(line)["budget"] for line in open(sys.argv[1])]
print(len(caps) == 4 and all(0 < cap <= .25 for cap in caps))' "$RV_TEST_SENT.calls")"
check "the summary call sees every finding as a line" "Fixture overall summary: 5 lines." "$(rv_get "j['summary'].split('. ', 1)[1]")"
check "every finding is covered" 5 "$(rv_get "len(j['verdicts'])")"
check "every call had its own folder" 4 "$(python3 -c "import json,sys; print(len(set(json.loads(l)['cwd'] for l in open(sys.argv[1]))))" "$RV_TEST_SENT.calls")"
check "a workstream's findings share a batch" True "$(python3 -c "
import json, sys
calls = [json.loads(l) for l in open(sys.argv[1])]
ws = [sorted(set(b.get('w', '') for b in c['blocks'])) for c in calls]
print(all(len(w) == 1 for w in ws))" "$RV_TEST_SENT")"

echo "  -- unpriced calls are refused"
rv_fx luna "$rv_app" >/dev/null; rv_fresh
RV_TEST_CLAUDE_LIMIT=1 OPENAI_API_KEY=sk-test "$RV" review "$rv_dir/luna.json" --model auto >"$rv_dir/out.json"
check "auto stops at the priced CLI's usage limit" 1 "$?"
check "and explains why" True "$(rv_get "'usage limit' in j['error']")"
check "the only attempted call was Haiku" haiku "$(python3 -c 'import json,sys; print(" ".join(json.loads(l)["model"] for l in open(sys.argv[1])))' "$RV_TEST_SENT.calls")"
rv_fresh
for rv_unpriced in luna sol unknown ""; do
  "$RV" review "$rv_dir/luna.json" --model "$rv_unpriced" >"$rv_dir/out.json"
  check "no price for '$rv_unpriced' means no calls" "1 0" "$? $(rv_get "len(j['calls'])")"
done
python3 -I - "$rv_dir/luna.json" "$rv_dir/duplicate.json" <<'PYEOF'
import json, sys
fx = json.load(open(sys.argv[1]))
fx["findings"].append(fx["findings"][0])
json.dump(fx, open(sys.argv[2], "w"))
PYEOF
"$RV" review "$rv_dir/duplicate.json" >"$rv_dir/out.json"
check "duplicate findings are refused before spending" "1 0" "$? $(rv_get "len(j['calls'])")"
check "no unpriced CLI was spawned" no "$([ -e "$RV_TEST_SENT.calls" ] && echo yes || echo no)"

echo "  -- Opus dispatches: Haiku for evidence, Sonnet to conclude, Opus where Sonnet may not be enough"
rv_fx disp "$rv_app" >/dev/null; rv_fresh
RV_TEST_UNSURE="#dev,#api,#docs" RV_TEST_DISPATCH="#dev=haiku,#api=sonnet,#docs=opus" "$RV" review "$rv_dir/disp.json" --model opus >"$rv_dir/out.json"
rv_vd() { rv_get "' '.join(v['$1'] for k, v in sorted(j['verdicts'].items()) if k.endswith('#$2'))"; }
rv_pref() { python3 -c "
import plistlib,sys,os
p = os.path.join(sys.argv[1], 'Preferences', 'no.guerrilla.minmacs.plist')
d = plistlib.load(open(p, 'rb')) if os.path.exists(p) else {}
if sys.argv[3] == '-': d.pop(sys.argv[2], None)
else: d[sys.argv[2]] = int(sys.argv[3])
plistlib.dump(d, open(p, 'wb'))" "$MINMACS_HOME" "$1" "$2"; }
check "the first pass asks Opus with the dispatch field" True "$(python3 -c "import json,sys; c=[json.loads(l) for l in open(sys.argv[1])]; print(c[0]['model'] == 'opus')" "$RV_TEST_SENT.calls")"
check "two looks ran: #docs has no folder to read" 2 "$(grep -c . "$RV_TEST_SENT.looks")"
check "Haiku gathers evidence only, with no verdict in its schema" 1 "$(grep -c '"schema": \["evidence"\]' "$RV_TEST_SENT.looks")"
check "and the review's model decides again with that evidence" "idle haiku" "$(rv_vd word dev) $(rv_vd investigated_by dev)"
check "the second look gets the evidence and the first verdict" True "$(python3 -c "import json,sys; f=[f for b in json.loads(open(sys.argv[1]).readline())['blocks'] for f in b['f']][0]; print('evidence' in f and 'first' in f)" "$RV_TEST_SENT.again")"
check "Sonnet looks and concludes itself" "idle sonnet" "$(rv_vd word api) $(rv_vd investigated_by api)"
check "a finding with no folder to read keeps the first verdict" "unsure " "$(rv_vd word docs) $(rv_vd investigated_by docs)"
check "a look's prompt holds the question and the facts" True "$(python3 -c "import json,sys; p=json.loads(open(sys.argv[1]).readline())['prompt']; print('is the script still there' in p and 'The facts MinMacs has' in p)" "$RV_TEST_SENT.looks")"
grep -q "ENVSECRET999" "$RV_TEST_SENT.looks";                    check "a look's prompt never holds .env contents" 1 "$?"
check "the review counts the looks" 2 "$(rv_get "j['review_decided'].get('investigated')")"
check "a look is saved as an investigation, by its tier" "haiku sonnet" "$(python3 -c "
import json,sqlite3,sys,os
db = [os.path.join(r, 'minmacs.sqlite') for r, d, f in os.walk(sys.argv[1]) if 'minmacs.sqlite' in f][0]
print(' '.join(sorted(set(json.loads(b).get('model','') for (b,) in sqlite3.connect(db).execute(\"select body from rows where tbl='investigate'\")))))" "$MINMACS_HOME" 2>/dev/null)"
rv_fx disp4 "$rv_app" >/dev/null; rv_fresh
RV_TEST_UNSURE="#dev,#api,#docs" RV_TEST_DISPATCH="#api=opus" RV_TEST_LOOK="fixture-app api" "$RV" review "$rv_dir/disp4.json" --model opus >"$rv_dir/out.json"
check "Opus looks where Sonnet may not be enough, and a look may keep" "in_use opus" "$(rv_vd word api) $(rv_vd investigated_by api)"
check "a keep from a look carries its evidence" "fixture: read package.json and the server's folder" "$(rv_vd keep_evidence api)"
rv_fx disp2 "$rv_app" >/dev/null; rv_fresh
rv_pref review.dispatchMax 1
RV_TEST_UNSURE="#dev,#api,#docs" RV_TEST_DISPATCH="#dev=haiku,#api=opus" "$RV" review "$rv_dir/disp2.json" --model opus >"$rv_dir/out.json"
rv_pref review.dispatchMax -
check "review.dispatchMax caps the looks, the hardest first" "1 opus" "$(grep -c . "$RV_TEST_SENT.looks") $(rv_get "' '.join(v['investigated_by'] for v in j['verdicts'].values() if v['investigated_by'])")"
rv_fx disp3 "$rv_app" >/dev/null; rv_fresh
RV_TEST_UNSURE="#dev,#api,#docs" RV_TEST_DISPATCH="#api=opus" "$RV" review "$rv_dir/disp3.json" --model auto >"$rv_dir/out.json"
check "auto cannot dispatch Opus without opt-in" no "$([ -e "$RV_TEST_SENT.looks" ] && echo yes || echo no)"

echo "  -- duplicate verdict rows before and after a look"
rv_row_claude="$rv_dir/row-claude-$$"
export RV_ORIGINAL_CLAUDE="$MINMACS_CLAUDE"
cat >"$rv_row_claude" <<'PY'
#!/usr/bin/env python3
import json, os, runpy, sys

original = os.environ["RV_ORIGINAL_CLAUDE"]
sys.path.insert(0, os.path.dirname(original))
import fakeanswer

answer = fakeanswer.answer

def with_duplicate_rows(data, schema):
    result = answer(data, schema)
    fields = json.loads(schema)["properties"].get("items", {}).get("items", {}).get("properties", {})
    first = "dispatch" in fields
    rows = result.get("items", [])
    if first and os.environ.get("RV_TEST_FACTS"):
        for row in rows:
            row["dispatch"] = {"to": "none", "question": ""}
    phase = os.environ.get("RV_TEST_DUPLICATE_PASS")
    if "verdict" in fields and phase == ("first" if first else "evidence"):
        result["items"] = []
        for row in rows:
            go = dict(row, verdict="idle", confidence=0.95)
            keep = dict(row, verdict="in_use", confidence=0.95, keep_evidence="a client uses it")
            malformed = dict(go)
            del malformed["reason"]
            suffix = row["id"].rsplit("#", 1)[-1]
            duplicates = {"dev": [go, keep], "api": [keep, go], "docs": [go, malformed], "web": [dict(go, verdict=[]), go]}
            result["items"].extend(duplicates.get(suffix, [go, go]))
    return result

fakeanswer.answer = with_duplicate_rows
runpy.run_path(original, run_name="__main__")
PY
chmod +x "$rv_row_claude"
for rv_pass in first evidence; do
  rv_fx "dups-$rv_pass" "$rv_app" >/dev/null; rv_fresh
  rv_looks=""
  if [ "$rv_pass" = evidence ]; then
    # Keep every look inside the fixture folder, including the other workstream and service.
    python3 -I - "$rv_dir/dups-$rv_pass.json" "$rv_app" <<'PY'
import json, sys
path, folder = sys.argv[1:]
with open(path) as f:
    fixture = json.load(f)
for finding in fixture["findings"]:
    owner = finding.get("owner") or {"key": "service", "kind": 0, "name": "fixture service"}
    finding["owner"] = dict(owner, path=folder)
with open(path, "w") as f:
    json.dump(fixture, f)
PY
    rv_looks="#dev=haiku,#api=haiku,#docs=haiku,#web=haiku,:postgres=haiku"
  fi
  MINMACS_CLAUDE="$rv_row_claude" RV_TEST_DUPLICATE_PASS="$rv_pass" RV_TEST_DISPATCH="$rv_looks" \
    RV_TEST_GO="#dev,#api,#docs,#web,:postgres" "$RV" review "$rv_dir/dups-$rv_pass.json" --model haiku --judge >"$rv_dir/out.json"
  check "$rv_pass: conflicting and malformed rows preserve a partial review" 0 "$?"
  for rv_id in dev api; do
    check "$rv_pass: conflicting verdicts keep $rv_id" "keep review-failed" "$(rv_vd kind "$rv_id") $(rv_vd decided_by "$rv_id")"
  done
  for rv_id in docs web; do
    check "$rv_pass: a malformed duplicate keeps $rv_id" "keep review-failed" "$(rv_vd kind "$rv_id") $(rv_vd decided_by "$rv_id")"
  done
  check "$rv_pass: identical valid duplicates preserve the service verdict" "go model" \
    "$(rv_get "' '.join(v['kind'] + ' ' + v['decided_by'] for k, v in j['verdicts'].items() if k.endswith(':postgres'))")"
  check "$rv_pass: rejected rows do not reach the judge" no "$([ -e "$RV_TEST_SENT.judge" ] && echo yes || echo no)"
  if [ "$rv_pass" = evidence ]; then
    check "the duplicate conclusions came after five looks" 5 "$(grep -c . "$RV_TEST_SENT.looks")"
  fi
done

echo "  -- the Eager judge"
rv_fx judge "$rv_app" --keep "#web" >/dev/null; rv_fresh
RV_TEST_GO="#dev" RV_TEST_UNSURE="#api,#docs" RV_TEST_KEEP="#api" "$RV" review "$rv_dir/judge.json" --model haiku --judge >"$rv_dir/out.json"
rv_judged() { python3 -c "
import json, sys
ids = sorted(f['id'].replace(':', '#').split('#')[-1] for l in open(sys.argv[1]) if l.strip() for b in json.loads(l)['blocks'] for f in b['f'])
print(' '.join(ids))" "$RV_TEST_SENT.judge"; }
check "the judge sees what the review keeps, not a sure go or a work keep" "api docs postgres" "$(rv_judged)"
check "the judge gets the first review" True "$(python3 -c "import json,sys; print(all('first' in f for b in json.loads(open(sys.argv[1]).readline())['blocks'] for f in b['f']))" "$RV_TEST_SENT.judge")"
check "the judge keeps a finding with evidence" "in_use True fixture: a test client still uses it" "$(rv_get "' '.join(str(v[k]) for k, v in [x for x in j['verdicts'].items() if x[0].endswith('#api')] for k in ('word', 'judged', 'keep_evidence'))")"
check "without evidence the judge says go" "idle judge" "$(rv_get "' '.join(v['word'] + ' ' + v['decided_by'] for k, v in j['verdicts'].items() if k.endswith('#docs'))")"
check "the broker counts what the judge decided" 3 "$(rv_get "j['decided'].get('judge')")"
RV_TEST_GO="#dev" RV_TEST_UNSURE="#api,#docs" RV_TEST_KEEP="#api" "$RV" review "$rv_dir/judge.json" --model haiku --judge >"$rv_dir/out.json"
check "a judge verdict the cache carries counts as cache, not judge" "None 4" \
  "$(rv_get "str(j['review_decided'].get('judge')) + ' ' + str(j['review_decided'].get('cache'))")"
rv_fx judgepar "$rv_app" --keep "#web" >/dev/null; rv_fresh
RV_TEST_GO="#dev" RV_TEST_UNSURE="#api,#docs" RV_TEST_KEEP="#api" "$RV" review "$rv_dir/judgepar.json" --model haiku --judge --batch 1 --parallel 3 >"$rv_dir/out.json"
check "the judge in parallel batches of one gives the same verdicts" "in_use idle 3" \
  "$(rv_get "' '.join([v['word'] for k, v in j['verdicts'].items() if k.endswith(e)][0] for e in ('#api', '#docs')) + ' ' + str(j['decided'].get('judge'))")"
rv_fx judgerows "$rv_app" >/dev/null; rv_fresh
RV_TEST_JUDGE_ROWS='{
  "#dev":  {"decision":"idle","confidence":0.9,"evidence":""},
  "#api":  {"decision":"idle","confidence":0.9,"evidence":"","reason":42},
  "#docs": {"decision":"idle","confidence":0.9,"reason":"quiet"},
  "#web":  {"decision":"idle","confidence":0.9,"reason":"quiet","evidence":[]}
}' "$RV" review "$rv_dir/judgerows.json" --model haiku --judge >"$rv_dir/out.json"
for rv_id in dev api docs web; do
  check "judge keeps $rv_id with missing or non-string reason or evidence" "in_use judge-failed" "$(rv_vd word "$rv_id") $(rv_vd decided_by "$rv_id")"
done
check "the valid judge row still goes with empty evidence" "idle judge 1" \
  "$(rv_get "' '.join(v['word'] + ' ' + v['decided_by'] for k, v in j['verdicts'].items() if k.endswith(':postgres')) + ' ' + str(j['decided'].get('judge'))")"
rv_fx judgeduplicates "$rv_app" >/dev/null; rv_fresh
RV_TEST_KEEP=":postgres" RV_TEST_JUDGE_ROWS='{
  "#dev": [
    {"decision":"idle","confidence":0.9,"evidence":"","reason":"quiet"},
    {"decision":"in_use","confidence":0.9,"evidence":"an active client","reason":"a client uses it"}
  ],
  "#api": [
    {"decision":"in_use","confidence":0.9,"evidence":"an active client","reason":"a client uses it"},
    {"decision":"idle","confidence":0.9,"evidence":"","reason":"quiet"},
    {"decision":"in_use","confidence":0.9,"evidence":"an active client","reason":"a client uses it"}
  ],
  "#docs": [
    {"decision":"idle","confidence":0.9,"evidence":"","reason":"quiet"},
    {"decision":"idle","confidence":0.9,"evidence":"","reason":"quiet"}
  ]
}' "$RV" review "$rv_dir/judgeduplicates.json" --model haiku --judge >"$rv_dir/out.json"
check "a conflicting judge response still returns a partial review" 0 "$?"
check "judge keeps dev when go comes before keep" "keep judge-failed False" \
  "$(rv_get "' '.join(v['kind'] + ' ' + v['decided_by'] + ' ' + str(v['judged']) for k, v in j['verdicts'].items() if k.endswith('#dev'))")"
check "judge keeps api when keep comes before go, even after a third row" "keep judge-failed False" \
  "$(rv_get "' '.join(v['kind'] + ' ' + v['decided_by'] + ' ' + str(v['judged']) for k, v in j['verdicts'].items() if k.endswith('#api'))")"
check "identical duplicate judge rows count as one decision" "go judge 3 3" \
  "$(rv_vd kind docs) $(rv_vd decided_by docs) $(rv_get "j['decided']['judge']") $(rv_get "j['review_decided']['judge']")"
check "the judge preserves a distinct go and keep" "go judge keep judge fixture: a test client still uses it" \
  "$(rv_vd kind web) $(rv_vd decided_by web) $(rv_get "' '.join(v['kind'] + ' ' + v['decided_by'] + ' ' + v['keep_evidence'] for k, v in j['verdicts'].items() if k.endswith(':postgres'))")"
check "conflicting decisions are reported as a judge error" "the model returned conflicting decisions" "$(rv_get "j['judge_error']")"
rv_fresh
"$RV" review "$rv_dir/judgeduplicates.json" --model haiku >"$rv_dir/out.json"
check "only findings with conflicting judge decisions are sent again" "api dev" \
  "$(rv_sent "' '.join(sorted(f['id'].split('#')[-1] for f in items))")"
rv_fx judgeincomplete "$rv_app" >/dev/null; rv_fresh
RV_TEST_JUDGE_ROWS='{
  "#dev": [
    {"decision":"idle","confidence":0.9,"evidence":"","reason":"quiet"},
    {"decision":"in_use","confidence":0.9,"evidence":"an active client"}
  ],
  "#api": [
    {"decision":"idle","confidence":0.9,"evidence":""},
    {"decision":"idle","confidence":0.9,"evidence":"","reason":"quiet"}
  ],
  "#docs": [
    {"decision":"idle","confidence":0.9,"evidence":"","reason":"quiet"},
    {"confidence":0.9,"evidence":"","reason":"no decision"}
  ],
  "#web": [
    {"decision":[],"confidence":0.9,"evidence":"","reason":"bad decision"},
    {"decision":"idle","confidence":0.9,"evidence":"","reason":"quiet"}
  ]
}' "$RV" review "$rv_dir/judgeincomplete.json" --model haiku --judge >"$rv_dir/out.json"
check "an incomplete row with a conflicting decision still keeps the finding" "keep judge-failed" \
  "$(rv_vd kind dev) $(rv_vd decided_by dev)"
check "an incomplete duplicate with the same decision keeps the finding" "keep judge-failed" \
  "$(rv_vd kind api) $(rv_vd decided_by api)"
for rv_id in docs web; do
  check "a missing or invalid judge decision keeps $rv_id despite a valid go" "keep judge-failed" \
    "$(rv_vd kind "$rv_id") $(rv_vd decided_by "$rv_id")"
done
check "malformed judge rows leave a distinct valid verdict in place" "go judge" \
  "$(rv_get "' '.join(v['kind'] + ' ' + v['decided_by'] for k, v in j['verdicts'].items() if k.endswith(':postgres'))")"
rv_fx judgefail "$rv_app" >/dev/null; rv_fresh
RV_TEST_GO="#dev" RV_TEST_JUDGE_FAIL=1 "$RV" review "$rv_dir/judgefail.json" --model haiku --judge >"$rv_dir/out.json"
check "a failed judge is reported" True "$(rv_get "'the judge fails' in (j['judge_error'] or '')")"
check "and keeps every finding it was asked about" "in_use judge-failed 4" "$(rv_get "' '.join(sorted(set(v['word'] + ' ' + v['decided_by'] for k, v in j['verdicts'].items() if not k.endswith('#dev')))) + ' ' + str(sum(1 for v in j['verdicts'].values() if v['decided_by'] == 'judge-failed'))")"
rv_fresh
RV_TEST_GO="#dev" "$RV" review "$rv_dir/judgefail.json" --model haiku >"$rv_dir/out.json"
check "the next review asks the model again" 4 "$(rv_sent "len(items)")"

echo "  -- the daily budget"
rv_fx budget "$rv_app" >/dev/null; rv_fresh
"$RV" review "$rv_dir/budget.json" --trigger schedule --budget 100 >"$rv_dir/out.json"
check "a scheduled review waits when the day is over budget" 1 "$?"
check "and says so" True "$(rv_get "'budget' in j['error']")"
check "and asks no model" no "$([ -e "$RV_TEST_SENT.calls" ] && echo yes || echo no)"
check "and counts no finding as sent" 0 "$(rv_get "j['sent']")"
"$RV" review "$rv_dir/budget.json" --trigger manual --budget 100 >"$rv_dir/out.json"
check "a manual review also respects the token cap" 1 "$?"
"$RV" review "$rv_dir/budget.json" --dollars 0 >"$rv_dir/out.json"
check "a zero dollar limit denies a manual review" 1 "$?"
"$RV" review "$rv_dir/budget.json" --dollars 0.00001 >"$rv_dir/out.json"
check "an exhausted daily dollar cap stops a manual review" 1 "$?"
check "none reached the fake" no "$([ -e "$RV_TEST_SENT.calls" ] && echo yes || echo no)"
"$RV" review "$rv_dir/budget.json" --trigger manual --mode 0 >"$rv_dir/out.json"
check "manual review works in Idle with available budget" "0 1" "$? $(rv_get "len(j['calls'])")"
rv_fresh
mkdir -p "$rv_dir/idle-$$"
check "default and Idle wakes for LocoHost, WorkForest, Investigate and Noo-Noo make no requests, serialize nothing and spend nothing" \
  "0 0 8 0 0.0000" "$(MINMACS_HOME="$rv_dir/idle-$$" "$RV" idle "$rv_app")"
check "no fake was spawned on schedule, memory pressure or pace" no "$([ -e "$RV_TEST_SENT.calls" ] && echo yes || echo no)"
fixture_run 30 python3 -I - "$RV" "$rv_dir/budget.json" "$rv_dir/holds-$$" <<'PYEOF'
import json, os, pathlib, subprocess, sys
tool, fx, home = sys.argv[1:]
root = pathlib.Path(home)
root.mkdir()
env = dict(os.environ, MINMACS_HOME=home, RV_TEST_SENT=str(root / "sent"), RV_TEST_MISSING_PRICE="1")
def review(k, *flags):
    name = root / ("%s.json" % k)
    if not name.exists():
        data = json.load(open(fx))
        data["expert"] = "worker%s" % k
        name.write_text(json.dumps(data))
    return subprocess.Popen([tool, "review", str(name), *flags], stdout=subprocess.PIPE, env=env)
def failed(workers):
    for p in workers:
        assert json.loads(p.communicate()[0])["error"] and p.returncode == 1
failed([review(0) for _ in range(6)])
log = root / "sent.calls"
assert len(log.read_text().splitlines()) == 1
failed([review(k) for k in range(1, 7)])
calls = [json.loads(line) for line in log.read_text().splitlines()]
assert len(calls) == 3 and round(sum(c["budget"] for c in calls), 4) == .652
assert json.loads(review(9).communicate()[0])["sent"] == 0
env["MINMACS_HOME"] = str(root / "dollars")
log.unlink()
failed([review(k, "--budget", "2000000") for k in range(6)])
calls = [json.loads(line) for line in log.read_text().splitlines()]
assert len(calls) == 4 and sum(c["budget"] for c in calls) == 1
env["MINMACS_HOME"] = str(root / "completed")
del env["RV_TEST_MISSING_PRICE"]
log.unlink()
assert review(0, "--fresh").communicate()[0]
failed([review(0, "--fresh")])
assert len(log.read_text().splitlines()) == 1
fixture = root / "0.json"
data = json.loads(fixture.read_text())
for i, finding in enumerate(data["findings"]):
    facts = finding["facts"]
    facts.update(uptime_minutes=90+i, minutes_since_activity=15, watched_minutes=30, repo_touched_minutes_ago=20,
                 last_commit_days_ago=2, created_days_ago=3, newest_file_days_ago=1, quiet_days=1,
                 agent_session=dict(title="same", started_minutes_ago=10, last_active_minutes_ago=5))
fixture.write_text(json.dumps(data))
p = review(0, "--fresh", "--shared", "agent_session")
assert p.communicate()[0] and p.returncode == 0
for i, finding in enumerate(data["findings"]):
    facts = finding["facts"]
    for key in list(facts):
        if key.endswith(("_ago", "_days")) or key in ("uptime_minutes", "minutes_since_activity", "watched_minutes"):
            facts[key] += i + 1
    facts["agent_session"].update(started_minutes_ago=11+i, last_active_minutes_ago=6+i)
fixture.write_text(json.dumps(data))
failed([review(0, "--fresh", "--shared", "agent_session")])
assert len(log.read_text().splitlines()) == 2
data["findings"][0]["fingerprint"] = "changed"
fixture.write_text(json.dumps(data))
p = review(0, "--fresh", "--shared", "agent_session")
assert p.communicate()[0] and p.returncode == 0
assert len(log.read_text().splitlines()) == 3
PYEOF
check "parallel workers reserve tokens and dollars, deduplicate changing ages and honor changed fingerprints" 0 "$?"
python3 -I - "$rv_dir/unchanged.json" <<'PYEOF'
import json, sys
json.dump(dict(expert="unchanged", findings=[dict(id=str(i), fingerprint="same", facts=dict(kind="service")) for i in range(996)]), open(sys.argv[1], "w"))
PYEOF
for rv_pass in 1 2 3; do "$RV" review "$rv_dir/unchanged.json" --rules >"$rv_dir/out.json"; done
check "three rule passes return 996 verdicts each and record each pass" "3 996 0" \
  "$(rv_get "str(j['history'])+' '+str(len(j['verdicts']))+' '+str(len(j['calls']))")"

python3 -I - "$MINMACS_HOME" "$RV" "$rv_dir/budget.json" <<'PYEOF'
import json, os, pathlib, sqlite3, subprocess, sys
home, tool, fx = sys.argv[1:]
db = pathlib.Path(home) / "minmacs.sqlite"
with sqlite3.connect(db) as con:
    passes = [json.loads(b) for b, in con.execute("select body from rows where tbl='review' and expert='unchanged' order by row")]
    assert len(passes) == 3 and passes[0]["at"] < passes[-1]["at"]
    assert all(p["finding_count"] == 996 and not p["verdicts"] and len(json.dumps(p)) < 1024 for p in passes)
root = pathlib.Path(home) / "bad-usage"
env = dict(os.environ, MINMACS_HOME=str(root), RV_TEST_SENT=str(root / "sent"))
def run(*args):
    return subprocess.run([tool, "review", fx, *args], env=env, capture_output=True)
assert run("--budget", "0").returncode == 1
with sqlite3.connect(next(root.rglob("minmacs.sqlite"))) as con:
    con.execute("insert into rows(tbl,rid,expert,at,body) values('usage','bad','test',strftime('%s','now'),?)",
                (json.dumps(dict(expert="test", usage=dict(input=-1))),))
assert run().returncode == 1 and not (root / "sent.calls").exists()
PYEOF
check "rule summaries are compact and fresh, and malformed accounting denies execution" 0 "$?"

echo "  -- a failed review"
rv_fx fail "$rv_app" >/dev/null; rv_fresh
RV_TEST_CLAUDE_LIMIT=1 MINMACS_CODEX=/usr/bin/false "$RV" review "$rv_dir/fail.json" --model auto >"$rv_dir/out.json" 2>&1
check "the priced model failing exits 1" 1 "$?"
check "and leaves no verdict" 0 "$(rv_get "len(j['verdicts'])")"
MINMACS_CLAUDE=/usr/bin/false "$RV" review "$rv_dir/fail.json" --model sonnet >"$rv_dir/out.json" 2>&1
check "review reports failure with exit 1" 1 "$?"
MINMACS_CLAUDE="$rv_dir/no-such-claude" "$RV" review "$rv_dir/fail.json" --model opus >"$rv_dir/out.json" 2>&1
check "a missing CLI fails, and nothing else is tried" True "$(rv_get "j['error'].startswith('could not start no-such-claude')")"
# A claude that fails with no JSON: its message is the error, cut at 300 UTF-16 units. The emoji takes units 300 and
# 301, so the cut lands inside it and must go before it. Its own home: the missing CLI above left an unreceipted hold
# for this same request, which holds until tomorrow, and a new hold here must not take budget from the reviews below.
printf '#!/bin/sh\nprintf %%0299d 0 >&2\nprintf '"'"'\\360\\237\\230\\200 and the rest\\n'"'"' >&2\nexit 1\n' >"$rv_dir/emoji-claude"
chmod +x "$rv_dir/emoji-claude"
mkdir -p "$rv_dir/emoji-$$"
MINMACS_HOME="$rv_dir/emoji-$$" RV_TEST_SENT="$rv_dir/emoji-$$/sent.json" MINMACS_CLAUDE="$rv_dir/emoji-claude" \
  "$RV" review "$rv_dir/fail.json" --model opus >"$rv_dir/out.json" 2>/dev/null
check "a long claude error is cut before an emoji, never through it" "1 True" "$? $(rv_get "j['error'] == '0' * 299")"
rv_fx fail "$rv_app" --move "#api" >/dev/null
"$RV" review "$rv_dir/fail.json" --model haiku >"$rv_dir/out.json"
check "a failed review is not carried over" 5 "$(rv_get "j['decided'].get('model')")"
rv_fx miss "$rv_app" >/dev/null
"$RV" review "$rv_dir/miss.json" --model haiku >"$rv_dir/out.json"
rv_fx miss "$rv_app" --move "#api" >/dev/null; rv_fresh
RV_TEST_MISS="#api" "$RV" review "$rv_dir/miss.json" --model haiku >"$rv_dir/out.json"
check "a missed single finding reads 0 of 1 finding" "the answer covered 0 of 1 finding" "$(rv_get "j['error']")"

# Investigate has its own section, test/investigate.sh.

echo "  -- the wake queue"
"$RV" wake >"$rv_dir/wake.out" 2>&1
check "rv wake runs" 0 "$?"
while IFS="$rv_tab" read -r rv_n rv_w rv_g; do check "$rv_n" "$rv_w" "$rv_g"; done <"$rv_dir/wake.out"
check "no call folder is left behind" 0 "$(ls "$MINMACS_HOME/review/calls" 2>/dev/null | wc -l | tr -d ' ')"

echo "  -- tokens a day, issue #36"
# One generated day of findings for all five experts, replayed twice with the fake claude counting tokens from the
# bytes of each call: once as LocoHost 0.1 and WorkForest 0.1 asked, once through the broker. Each run has its own
# support folder. The real claude and codex never run: MINMACS_CLAUDE is the fake and codex is /usr/bin/false.
rd="$MINMACS_HOME/rvday"
mkdir -p "$rd"
RVD="$rd/rvday"
rd_src=$(find Sources -name '*.m' ! -path 'Sources/main.m' ! -path 'Sources/Shell/*' | LC_ALL=C sort)
# shellcheck disable=SC2086
if clang -DMM_TESTS -fobjc-arc -O1 -Wall -mmacosx-version-min=14.0 -ISources \
     -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore -lsqlite3 \
     $rd_src test/review/day.m -o "$RVD" >"$rd/clang.log" 2>&1; then
  check "test/review/day.m builds with no warnings" 0 "$(grep -c "warning:" "$rd/clang.log")"
else
  check "test/review/day.m builds" 0 1
  tail -20 "$rd/clang.log"
fi
python3 -I test/review/dayfix.py "$rd/day.json"
check "the day fixture is the recorded one" e2d14c98d2ab33f7fd1736e146b66a5baecc8f6260c32f480039fbba7c5ac92f "$(shasum -a 256 "$rd/day.json" | cut -d' ' -f1)"
rd_run() {
  rd_m=$1; shift
  mkdir -p "$rd/$rd_m/claude" "$rd/$rd_m/codex"
  MINMACS_HOME="$rd/$rd_m" CLAUDE_CONFIG_DIR="$rd/$rd_m/claude" CODEX_HOME="$rd/$rd_m/codex" RV_TEST_SENT="$rd/$rd_m/sent.json" \
    RV_TEST_FACTS=1 RV_TEST_COUNT="$rd/$rd_m/count.json" MINMACS_CLAUDE="$rv_row_claude" MINMACS_CODEX=/usr/bin/false \
    "$RVD" "$@" 2>"$rd/$rd_m.err"
}
rd_run legacy legacy "$rd/day.json" test/review/legacy.json "$rd/legacy.json"; check "the 1.x replay runs" 0 "$?"
rd_run broker broker "$rd/day.json" "$rd/broker.json";                          check "the broker replay runs" 0 "$?"
rd_run fresh broker "$rd/day.json" "$rd/fresh.json" --fresh;                     check "the replay past the cache runs" 0 "$?"
rd_run aged broker "$rd/day.json" "$rd/aged.json" --max-hours 6;                 check "the replay with a 6-hour verdict age runs" 0 "$?"
check "no replay reports an error" 0 "$(cat "$rd"/*.err | wc -l | tr -d ' ')"
python3 -I test/review/daycompare.py "$rd/legacy.json" "$rd/broker.json" >"$rd/compare.json"
python3 -I test/review/daycompare.py "$rd/legacy.json" "$rd/fresh.json" >"$rd/compare-fresh.json"
rd_get() { json "$1" <"$rd/compare.json"; }
rd_run_get() { python3 -c "import json,sys; j=json.load(open(sys.argv[1])); print($2)" "$rd/$1.json"; }
check "every call went to the fake claude, and it counted each one" True "$(python3 -c "
import json, sys
ok = True
for m in ('legacy', 'broker'):
    calls = [json.loads(l) for l in open('$rd/%s/sent.json.calls' % m)]
    run = json.load(open('$rd/%s.json' % m))
    ok = ok and all(c['cli'] == 'claude' for c in calls) and len(calls) == sum(e['calls'] for e in run['experts'].values()) > 0
print(ok)")"
check "the 1.x replay asks at the 0.1 cadence" "24 12 0 0 0" \
  "$(rd_run_get legacy "' '.join(str(j['experts'][e]['reviews']) for e in ('locohost', 'workforest', 'minmacs', 'noonoo', 'insomnia'))")"
check "the broker reviews every expert every hour, and Insomnia asks for none" "24 24 24 24 0" \
  "$(rd_run_get broker "' '.join(str(j['experts'][e]['reviews']) for e in ('locohost', 'workforest', 'minmacs', 'noonoo', 'insomnia'))")"
check "rules decide every MinMacs and Noo-Noo finding" "0 0" \
  "$(rd_run_get broker "' '.join(str(j['experts'][e]['sent']) for e in ('minmacs', 'noonoo'))")"
check "no finding a rule or the cache decided reaches the model" True "$(python3 -c "
import json, sys
v = json.load(open('$rd/broker.json'))['verdicts']
sent = [json.loads(l) for l in open('$rd/broker/sent.json.ids')]
print(all(v['%d|%s' % ((c['clock'] - 60) // 3600, i)]['by'] == 'model' for c in sent for i in c['ids']) and len(sent) > 0)")"
# A carried verdict holds at most MMVerdictMaxAge after the model made it, 24 hours by default. The day is 24 hourly
# ticks, so the default carries a verdict at most 23 hours. With 6 hours set, none is carried past 6 hours, and the
# findings whose keys held are asked again once their verdict is 6 hours old.
check "the cache carries no verdict past a day" True "$(rd_run_get broker "all(e['max_carried_hours'] <= 24 for e in j['experts'].values())")"
check "with a 6-hour age, no verdict is carried past 6 hours" True \
  "$(rd_run_get aged "all(e['max_carried_hours'] <= 6 for e in j['experts'].values()) and j['experts']['workforest']['max_carried_hours'] > 0")"
check "and the model is asked again for verdicts that aged out" True "$(rd_run_get aged "j['experts']['workforest']['sent_by_age'] > 0")"
check "the default age asks nothing again within the day" 0 "$(rd_run_get broker "sum(e['sent_by_age'] for e in j['experts'].values())")"
printf '  info  %s\n' "$(rd_run_get aged "'with a 6-hour age: %d WorkForest and %d LocoHost findings asked again for age, oldest carried %.1f h' % (j['experts']['workforest']['sent_by_age'], j['experts']['locohost']['sent_by_age'], max(e['max_carried_hours'] for e in j['experts'].values()))")"
check "a restarted server is asked again, not carried" model \
  "$(rd_run_get broker "[x['by'] for k, x in j['verdicts'].items() if k.startswith('10|') and k.endswith('#express')][0]")"
check "the day costs a fifth of the 1.x replay or less" True "$(rd_get "j['ratio'] <= 0.2")"
check "and a fifth of the 2.7M baseline or less" True "$(rd_get "j['after_uncached'] <= 540000")"
check "the broker never says go where the 1.x review did not" 0 \
  "$(rd_get "sum(n for k, n in j['differ_as'].items() if k.split(' to ')[1] in ('stale', 'idle'))")"
printf '  info  %s\n' "$(rd_get "'uncached tokens a day: %d in the 1.x replay, %d through the broker, %.1f %%; %d past the cache' % (j['before_uncached'], j['after_uncached'], 100 * j['ratio'], json.load(open('$rd/compare-fresh.json'))['after_uncached'])")"
printf '  info  %s\n' "$(rd_get "'as counted before, cache reads included: %d and %d. list cost: \$%.4f and \$%.4f' % (j['before_as_counted'], j['after_as_counted'], j['before_cost'], j['after_cost'])")"
printf '  info  %s\n' "$(rd_get "'findings reviewed: %d. rules %d, %.1f %%. cache %d, %.1f %%. model %d, %.1f %%' % (j['decided'], j['by_rules'], 100.0 * j['by_rules'] / j['decided'], j['by_cache'], 100.0 * j['by_cache'] / j['decided'], j['by_model'], 100.0 * j['by_model'] / j['decided'])")"
printf '  info  %s\n' "$(rd_get "'verdicts compared: %d, the same: %d, different: %d, %s' % (j['verdicts_compared'], j['verdicts_same'], j['verdicts_differ'], j['differ_as'])")"
printf '  info  %s\n' "$(python3 -I test/review/daybytes.py "$rd/legacy/sent.json" | json "'the 1.x inputs, %d calls: %d bytes pretty, %d compact, %d with empty values dropped, %d with shared values once' % (j['calls'], j['pretty'], j['compact'], j['dropped'], j['blocks'])")"
