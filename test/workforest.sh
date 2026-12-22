# WorkForest on the shared core, issue #24. Sourced by test.sh after core.
# Ports the checks of WorkForest 0.1's test.sh, then adds the 2.0 ones: the verbs and the shim, the undo log,
# WorkForest 0.1's restore records, decision 7, the render and the invariants.
# Fixtures only: a repo with a bare origin and twelve worktrees inside $MINMACS_HOME, MINMACS_ROOTS pointing there
# and nowhere else, and test/review's fake claude and codex in place of the real CLIs. Every removal names a fixture
# path. The one process this section starts is a sleep inside one fixture worktree, and only that pid is stopped.
# Git facts come from Core's repo index, which reads the fixture repos through the cold CLI's fact source.

wf=$(cd "$MINMACS_HOME" && mkdir -p wf && cd wf && pwd -P); testpath "$wf"
mkdir -p "$wf/bin" "$wf/home" "$wf/legacy" "$wf/claude" "$wf/codex"
# A support folder of its own, so this section's reviews and undo rows never reach another section's counts.
wf_top="$MINMACS_HOME"
export MINMACS_HOME="$wf"
wf_saved_claude="$CLAUDE_CONFIG_DIR"; wf_saved_codex="$CODEX_HOME"
export CLAUDE_CONFIG_DIR="$wf/claude" CODEX_HOME="$wf/codex" GIT_CONFIG_NOSYSTEM=1
export MINMACS_ROOTS="$wf/code" WORKFOREST_HOME="$wf/legacy"
export MINMACS_CLAUDE="$ROOT/test/review/fakeclaude.py" MINMACS_CODEX="$ROOT/test/review/fakecodex.py" RV_TEST_SENT="$wf/sent.json"
unset RV_TEST_GO RV_TEST_UNSURE RV_TEST_KEEP RV_TEST_CLAUDE_LIMIT RV_TEST_CODEX_UNSUPPORTED ANTHROPIC_API_KEY OPENAI_API_KEY
unset WORKFOREST_PROACTIVE_HOURS WORKFOREST_RECENT_HOURS WORKFOREST_BATCH

# The CLI: every .m under Sources but main.m, with test/workforest/wfcli.m, which runs verbs as the app does.
# MM_TESTS, as every test build: WorkForest reads WORKFOREST_*_HOURS only in a test build, issue #132.
wf_src=$(find Sources -name '*.m' ! -path 'Sources/main.m' | LC_ALL=C sort)
# shellcheck disable=SC2086
clang -fobjc-arc -O1 -Wall -mmacosx-version-min=14.0 -ISources -DMM_VERSION='"2.0.0"' -DMM_TESTS \
  -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore -lsqlite3 \
  $wf_src test/workforest/wfcli.m test/workforest/freshkeep.m -o "$wf/bin/MinMacs" >"$wf/clang.log" 2>&1
check "test/workforest/wfcli.m builds" 0 "$?"
check "the WorkForest sources have no warnings" 0 "$(grep -c 'warning:' "$wf/clang.log")"
ln -sf "$wf/bin/MinMacs" "$wf/bin/workforest"
WF="$wf/bin/workforest"     # WorkForest 0.1's syntax, through the workforest name
MM="$wf/bin/MinMacs"        # the 2.0 verbs

G() { git -c user.name=Fixture -c user.email=fixture@example.com -c commit.gpgsign=false -c init.defaultBranch=main -c advice.detachedHead=false "$@"; }
wf_has() { [ -d "$1" ] && echo yes || echo no; }

echo "== fixtures in $wf"
export GIT_AUTHOR_DATE="2025-01-01T12:00:00" GIT_COMMITTER_DATE="2025-01-01T12:00:00"   # old commits
A="$wf/code/app"; W="$wf/code/app.worktrees"
mkdir -p "$wf/code" "$W"
G init -q --bare "$wf/origin.git"
G clone -q "$wf/origin.git" "$A" 2>/dev/null
( cd "$A" && printf 'node_modules/\n.env\n' > .gitignore && echo one > a.txt && G add -A && G commit -qm first && G push -q origin main 2>/dev/null )
wt() { G -C "$A" worktree add -q -b "$1" "$W/$1" main 2>/dev/null; }
commit() { ( cd "$W/$1" && echo "$2" > "$1-$2.txt" && G add -A && G commit -qm "$3" ); }
# merged: one commit, fast-forwarded into main and pushed. squash: two commits squash-merged, remote branch deleted.
wt merged; commit merged 1 "merged work"; G -C "$W/merged" push -q -u origin merged 2>/dev/null
G -C "$A" merge -q --ff-only merged; G -C "$A" push -q origin main 2>/dev/null
wt squash; commit squash 1 "squash part one"; commit squash 2 "squash part two"; G -C "$W/squash" push -q -u origin squash 2>/dev/null
mkdir -p "$W/squash/docs"   # an empty folder git ignores, where a late change happens below
( cd "$A" && G merge -q --squash squash >/dev/null && G commit -qm "squashed" && echo later > later.txt && G add -A && G commit -qm "later work on main" \
  && G push -q origin main 2>/dev/null && G push -q origin --delete squash 2>/dev/null && G fetch -q --prune )
# The keep rules: each worktree has one reason to stay.
wt dirty; echo changed >> "$W/dirty/a.txt"
wt untracked; echo new > "$W/untracked/new.txt"
wt unpushed; commit unpushed 1 "only here"
wt locked; G -C "$A" worktree lock --reason "fixture lock" "$W/locked"
wt busy
# loose: detached, with a commit that no branch holds.
G -C "$A" worktree add -q --detach "$W/loose" main 2>/dev/null; ( cd "$W/loose" && echo l > l.txt && G add -A && G commit -qm "loose commit" )
wt recent
wt agent
# judged: pushed, not merged, quiet.
wt judged; commit judged 1 "try a thing"; G -C "$W/judged" push -q -u origin judged 2>/dev/null
# envy: merged, with an ignored .env that is saved before removal and an ignored node_modules that is not.
wt envy; printf 'DB_PASSWORD=hunter2\n' > "$W/envy/.env"; mkdir -p "$W/envy/node_modules/pkg"; echo x > "$W/envy/node_modules/pkg/index.js"
for d in "$W"/*; do [ "$d" = "$W/recent" ] || find "$d" -exec touch -h -t 202501011200 {} +; done
# agent: a Claude Code session that ran in it a minute ago. A secret in its title must not reach the model.
S="$CLAUDE_CONFIG_DIR/projects/$(printf %s "$W/agent" | tr '/.' '--')"; mkdir -p "$S"
NOW=$(date -u +%Y-%m-%dT%H:%M:%S.000Z)
python3 - "$S/wf-$$.jsonl" "$W/agent" "$NOW" <<'PY'
import json, sys
with open(sys.argv[1], "w") as f:
    f.write(json.dumps({"type": "user", "timestamp": sys.argv[3], "cwd": sys.argv[2], "sessionId": "wf-fixture",
                        "message": {"role": "user", "content": "Finish the agent fixture, password=hunter2"}}) + "\n")
    f.write(json.dumps({"type": "ai-title", "aiTitle": "try a thing token=SUPERSECRETVALUE123", "sessionId": "wf-fixture"}) + "\n")
PY
# Detached, so the shell reports nothing when it is stopped. Only this pid is ever signaled.
( ( cd "$W/busy" && exec sleep 600 ) >/dev/null 2>&1 & echo $! > "$wf/busy.pid" ); wf_busy=$(cat "$wf/busy.pid"); procs="$procs $wf_busy"
unset GIT_AUTHOR_DATE GIT_COMMITTER_DATE
sleep 1

echo "== discovery and git facts"
"$WF" auto --mode idle --dry-run >/dev/null
check "a dry run does not start watching" no "$([ -f "$MINMACS_HOME/watching-since" ] && echo yes || echo no)"
"$WF" mode idle >/dev/null; "$WF" auto --mode idle >/dev/null
check "a real auto run does not start watching either: the app's launch does" no "$([ -f "$MINMACS_HOME/watching-since" ] && echo yes || echo no)"
# MinMacs acts on its own only after a day of watching. The fixture Mac has watched for two.
python3 -c "import time; print(int(time.time()) - 2 * 86400)" > "$MINMACS_HOME/watching-since"
L=$("$WF" list --json)
r=$(echo "$L" | json "len(j['trees'])");                                  check "list finds the twelve linked worktrees" 12 "$r"
r=$("$WF" list --all --json | json "len(j['trees'])");                    check "--all adds the main checkout" 13 "$r"
get() { echo "$L" | json "[t$2 for t in j['trees'] if t['path'].endswith('/$1')][0]"; }
check "a fast-forward merge is merged by ancestry" ancestor "$(get merged "['merged']")"
check "a squash merge is found by patch-id" squash "$(get squash "['merged']")"
check "a deleted remote branch is upstream gone" gone "$(get squash "['upstream']")"
check "an unmerged branch is not merged" None "$(get judged "['merged']")"
check "unpushed commits are counted" 1 "$(get unpushed "['unpushed']")"
check "the ignored cache counts as cache" True "$(get envy "['cacheBytes'] > 0")"
check "a process inside is found" True "$(get busy "['processes'] != []")"
check "the agent session is found" "Claude Code" "$(get agent "['session']['agent']")"
r=$("$MM" trees list --json | json "len(j['trees'])");                    check "minmacs trees list reads the same worktrees" 12 "$r"
check "trees list with one project stays a flat list, with no project header" 0 "$("$MM" trees list 2>&1 | grep -c '^app · ')"
r=$("$MM" trees list 2>&1 | grep ' app/loose ')
r2=$("$WF" remove "$W/loose" --dry-run --json | json "j['would']")
check "trees remove --dry-run --json says dryRun true" True "$("$WF" remove "$W/loose" --dry-run --json | json "j['dryRun']")"
check "a detached worktree says detached without parentheses" "yes no yes" \
  "$(case "$r" in (*detached*) echo yes;; (*) echo no;; esac) $(case "$r" in (*"("*) echo yes;; (*) echo no;; esac) $(case "$r2" in (*"keep HEAD detached"*) echo yes;; (*) echo no;; esac)"
check "trees prune --dry-run --json names the repo" "True True" \
  "$("$MM" trees prune "$A" --dry-run --json | json "'%s %s' % (bool(j['repo']), j['dryRun'])")"
r=$(env -u MINMACS_ROOTS "$MM" trees list 2>&1)
check "trees list with no roots says no folder is watched" yes "$(case "$r" in (*"No folder is watched for worktrees"*core/rules.json*) echo yes;; (*) echo no;; esac)"
check "trees list with no roots never prints under ." no "$(case "$r" in (*"under ."*) echo yes;; (*) echo no;; esac)"
r=$(env -u MINMACS_ROOTS "$MM" trees rules 2>&1)
check "trees rules with no roots says no folder is watched" yes "$(case "$r" in (*"No folder is watched for worktrees"*core/rules.json*) echo yes;; (*) echo no;; esac)"
wf_long_root="$wf/$(python3 -c 'print("x" * 256)')"
r=$(MINMACS_ROOTS="$wf_long_root" "$WF" rules 2>&1)
check "workforest rules skips an uninspectable root without asking for Full Disk Access" yes \
  "$(case "$r" in (*"Full Disk Access"*) echo no;; (*"leaves alone $(tilde "$wf_long_root"), "*) echo yes;; (*) echo no;; esac)"

echo "== a worktree's story: its last commit, where it stands against main, and its pull request"
check "the last commit's subject is read in the same git run as its time" "squash part two|try a thing" "$(get squash "['subject']")|$(get judged "['subject']")"
check "the commits main has that a branch does not are counted" "2 0" "$(get squash "['behindDefault']") $(get judged "['behindDefault']")"
# What the window last heard from gh, as MMPulls keeps it. The CLI reads it and never runs gh.
wf_repo=$(get judged "['repo']"); wf_head=$(get judged "['head']"); mkdir -p "$MINMACS_HOME/workforest"
python3 - "$MINMACS_HOME/workforest/pulls.json" "$wf_repo" "$wf_head" "$(get squash "['head']")" <<'PY'
import json, sys, time
pull = {"number": 7, "title": "Try a thing", "url": "https://github.com/acme/app/pull/7", "state": "open", "draft": False,
        "review": "changes requested", "checks": {"passing": 2, "failing": 2, "pending": 0}, "milestone": "Phase 6: Bench and polish"}
json.dump({sys.argv[2] + "\njudged": {"at": time.time(), "head": sys.argv[3], "pull": pull},
           sys.argv[2] + "\nsquash": {"at": time.time(), "head": sys.argv[4], "pull": None},
           sys.argv[2] + "\nunpushed": {"at": time.time(), "head": "an older head", "pull": None}}, open(sys.argv[1], "w"))
PY
check "explain --json shows the pull request the window last heard of, with its milestone" "found 7 open 2 Phase 6: Bench and polish" \
  "$("$MM" trees explain "$W/judged" --json | json "' '.join(str(x) for x in [j['pullRequest']['known'], j['pullRequest']['pull']['number'], j['pullRequest']['pull']['state'], j['pullRequest']['pull']['checks']['passing'], j['pullRequest']['pull']['milestone']])")"
check "a worktree gh was not asked about, or was asked at another head, has no pullRequest" "False False" \
  "$("$MM" trees explain "$W/merged" --json | json "'pullRequest' in j") $("$MM" trees explain "$W/unpushed" --json | json "'pullRequest' in j")"
# The words name it too, from the same kept answer. A fake gh on the PATH, logged in, logs any run: the CLI never runs it.
wf_gh="$MINMACS_HOME/ghfake"; mkdir -p "$wf_gh"; : >"$wf_gh/calls"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s/calls"\necho "[]"\n' "$wf_gh" >"$wf_gh/gh"; chmod +x "$wf_gh/gh"
wf_ex() { PATH="$wf_gh:$PATH" GH_TOKEN=fixture "$MM" trees explain "$W/$1" 2>&1; }
check "workforest: explain prints the known pull request" "1 1 0" \
  "$(wf_ex judged | grep -c '^  Pull request #7, open, 2 checks failing, changes requested$') $(wf_ex squash | grep -c '^  No pull request$') $(wf_ex merged | grep -c '^  \(No pull request\|Pull request #\)')"
check "workforest: explain never runs gh" 0 "$(wc -l <"$wf_gh/calls" | tr -d ' ')"

echo "== clean-up with no review, issue #88"
wf_cu=$("$WF" clean-up --dry-run 2>&1)
check "clean-up with no review says so, and names the merged worktrees that pass every keep" "1 1" \
  "$(printf '%s\n' "$wf_cu" | grep -c '^No review yet') $(printf '%s\n' "$wf_cu" | grep -c '^3 worktrees merged and pass every keep. clean-up --merged removes them with no review.$')"
check "and still proposes nothing itself" 1 "$(printf '%s\n' "$wf_cu" | grep -c '^Nothing to clean up.$')"
wf_cm=$("$WF" clean-up --merged --dry-run 2>&1)
check "clean-up --merged lists the merged worktrees with nothing to lose" "envy merged squash" \
  "$(printf '%s\n' "$wf_cm" | awk '/^  /{sub("^app/", "", $1); print $1}' | sort | tr '\n' ' ' | sed 's/ $//')"
check "and none that a work keep holds, merged by ancestry as they are" 0 "$(printf '%s\n' "$wf_cm" | grep -cE '^  app/(dirty|untracked|locked|busy|recent|agent|unpushed|loose|judged) ')"
check "a dry run of clean-up says nothing was changed" 1 "$(printf '%s\n' "$wf_cm" | grep -c '^Dry run. Nothing was changed.$')"
check "clean-up --merged --dry-run --json lists the candidates with path, title and why" "envy merged squash True True" \
  "$("$WF" clean-up --merged --dry-run --json | json "' '.join(sorted(c['title'].split('/')[-1] for c in j['candidates'])) + ' %s %s' % (j['merged'], j['dryRun'] and all(c['path'] and c['why'] for c in j['candidates']))")"
# D3: with no TTY the answer would be yes, so MINMACS_UNATTENDED=0 says a person is here, and then it refuses.
MINMACS_UNATTENDED=0 "$WF" clean-up --merged </dev/null >/dev/null 2>&1;    check "clean-up --merged without --yes asks for it, exit 2" 2 "$?"
check "a dry run and a refusal remove nothing" "yes yes yes" "$(wf_has "$W/merged") $(wf_has "$W/squash") $(wf_has "$W/envy")"

echo "== a dry run with --review sends nothing"
# No review has run in this home yet, so a model call would send every worktree no rule keeps.
RV_TEST_SENT="$wf/dry-sent.json" "$MM" trees auto --mode eager --model haiku --dry-run --review >/dev/null 2>&1
                                                                          check "trees auto --dry-run --review exits 0" 0 "$?"
check "trees auto --dry-run --review sends nothing to a model" 0 "$(find "$wf" -maxdepth 1 -name 'dry-sent.json*' | wc -l | tr -d ' ')"

echo "== every mode keeps work, even when the review calls it all stale"
ALL="/merged,/squash,/dirty,/untracked,/unpushed,/locked,/busy,/loose,/recent,/agent,/judged,/envy"
RV_TEST_GO=$ALL "$WF" review --model haiku --mode eager --fresh >/dev/null 2>&1; check "the review succeeds" 0 "$?"
P=$("$WF" auto --mode eager --dry-run --json)
why() { echo "$P" | json "[p['why'] for p in j['plan'] if p['path'].endswith('/$1')][0]"; }
rm_() { echo "$P" | json "[p['remove'] for p in j['plan'] if p['path'].endswith('/$1')][0]"; }
for k in "dirty:not committed" "untracked:untracked file" "unpushed:on no remote" "locked:locked" "busy:running inside" "loose:no branch holds" "recent:files changed" "agent:session active"; do
  n=${k%%:*}; w=${k#*:}
  case "$(why "$n")" in *"$w"*) r=kept;; *) r="$(why "$n")";; esac
  check "$n stays: $w" kept "$r"
done
check "a merged, quiet worktree may go" True "$(rm_ merged)"
r=$("$WF" auto --mode idle --dry-run --json | json "sum(p['remove'] for p in j['plan'])"); check "idle mode removes nothing" 0 "$r"
r=$("$MM" review workforest --json | json "j['reviews'][0]['summary'].split(':')[0]")
                                                                          check "the summary starts with Core's own count" "12 findings" "$r"
grep -q '/dirty"' "$RV_TEST_SENT";                                        check "a rule keeps uncommitted work without the model" 1 "$?"
r=$(WORKFOREST_BATCH=2 "$WF" review --model haiku --mode idle --fresh --json | json "j['summary'].split('. ', 1)[1] + ' ' + str(sum(1 for t in j['trees'] if 'review' in t))")
                                                                          check "three batches and one summary cover every worktree" "Fixture overall summary: 12 lines. 12" "$r"

echo "== what the model gets"
# The agent worktree has a work keep, so Core's rule decides it and the model never gets it. The dry run shows the
# facts a review builds for every worktree, so the redaction is checked there too.
"$WF" review --dry-run --json --fresh >"$wf/would.json"
grep -q "SUPERSECRETVALUE123" "$RV_TEST_SENT" "$wf/would.json";           check "a secret in a session title is redacted" 1 "$?"
grep -q "hunter2" "$RV_TEST_SENT" "$wf/would.json";                       check "no .env content or session prompt is sent" 1 "$?"
grep -q "try a thing" "$wf/would.json";                                   check "the rest of the title is in the facts a review builds" 0 "$?"
ANTHROPIC_API_KEY=sk-ant-test "$WF" review --model haiku --mode idle --fresh >/dev/null 2>&1; check "an API key never reaches claude" 0 "$?"
r=$(RV_TEST_CLAUDE_LIMIT=1 OPENAI_API_KEY=sk-test "$WF" review --model auto --mode idle --fresh --json | json "'usage limit' in j['error']")
                                                                          check "out of usage, auto refuses an unpriced fallback" True "$r"
MINMACS_CLAUDE=/usr/bin/false MINMACS_CODEX=/usr/bin/false "$WF" review --model sonnet --fresh >/dev/null 2>&1; check "a failed model exits 1" 1 "$?"
r=$("$WF" auto --mode eager --dry-run --json | json "sum(p['remove'] for p in j['plan'])"); check "and after a failed review nothing goes" 0 "$r"

echo "== proactive: merged and a week quiet"
RV_TEST_GO=$ALL "$WF" review --model haiku --mode proactive --fresh >/dev/null 2>&1
P=$("$WF" auto --mode proactive --dry-run --json)
check "proactive removes a merged worktree" True "$(rm_ merged)"
check "decision 7: a squash merge on no remote stays in Proactive" False "$(rm_ squash)"
case "$(why squash)" in *"git bundle"*) r=yes;; *) r="$(why squash)";; esac;  check "and says Eager may act after a git bundle" yes "$r"
check "but not unmerged work" False "$(rm_ judged)"
r=$(WORKFOREST_PROACTIVE_HOURS=100000 "$WF" auto --mode proactive --dry-run --json | json "[p['remove'] for p in j['plan'] if p['path'].endswith('/merged')][0]")
                                                                          check "proactive waits for the quiet time" False "$r"
"$WF" mode proactive >/dev/null
wf_merged_head=$(G -C "$W/merged" rev-parse HEAD)
wf_merged_inode=$(stat -f %i "$W/merged/merged-1.txt")
"$WF" auto --mode proactive --path "$W/merged" >/dev/null
check "auto removes the folder" no "$(wf_has "$W/merged")"
check "and keeps the merged branch at its commit" "$wf_merged_head" "$(G -C "$A" rev-parse refs/heads/merged)"
check "the removal records the mode" proactive "$("$WF" removed --json | json "j[0]['by']")"
"$WF" restore "$W/merged" >/dev/null;                                     check "restore recreates it" 0 "$?"
check "at the same commit" "merged work" "$(G -C "$W/merged" log -1 --format=%s 2>/dev/null)"
check "Undo restores the original tracked inode at the recorded commit, detached" "$wf_merged_inode $wf_merged_head 1" \
  "$(stat -f %i "$W/merged/merged-1.txt") $(G -C "$W/merged" rev-parse HEAD) $(G -C "$W/merged" symbolic-ref --quiet HEAD >/dev/null; echo $?)"
find "$W/merged" -exec touch -h -t 202501011200 {} +
WF_RULES=$("$WF" rules | head -1)
python3 - "$WF_RULES" "$W/merged" <<'PY'
import json,sys; p,w=sys.argv[1],sys.argv[2]; j=json.load(open(p)); j.setdefault('protect',[]).append(w); json.dump(j,open(p,'w'))
PY
RV_TEST_GO=/merged "$WF" review --model haiku --mode proactive --fresh >/dev/null 2>&1
P=$("$WF" auto --mode proactive --dry-run --json)
check "a protected path stays" protected "$(why merged)"
"$WF" keep "$W/envy" --days x --dry-run >/dev/null 2>&1;                   check "keep --days x is a usage error, exit 2" 2 "$?"
"$WF" keep "$W/envy" --days -3 --dry-run >/dev/null 2>&1;                  check "keep --days -3 is a usage error, exit 2" 2 "$?"
"$WF" keep "$W/nosuch" --dry-run >/dev/null 2>&1;                          check "keep on a path with no worktree is refused, exit 1" 1 "$?"
"$WF" keep "$W/nosuch" --off --dry-run >/dev/null 2>&1;                    check "but --off clears a keep on any path" 0 "$?"
"$MM" trees plan --path --json >/dev/null 2>&1;                             check "plan --path with no value is a usage error, exit 2" 2 "$?"
"$WF" auto --mode proactive --dry-run --path >/dev/null 2>&1;               check "auto --path with no value is a usage error, exit 2" 2 "$?"
"$MM" trees plan --path "$W/nosuch" >"$wf/nosuch.out" 2>&1;                   check "plan --path with no worktree there exits 1" 1 "$?"
check "and names the path" 1 "$(grep -c "no linked worktree at $W/nosuch" "$wf/nosuch.out")"
"$WF" keep "$W/envy" >/dev/null
P=$("$WF" auto --mode proactive --dry-run --json)
case "$(why envy)" in "kept by you"*) r=kept;; *) r="$(why envy)";; esac;  check "a worktree you keep stays" kept "$r"
"$WF" keep "$W/envy" --off >/dev/null
RV_TEST_GO=$ALL "$WF" review --model haiku --mode proactive --fresh >/dev/null 2>&1
P=$("$WF" auto --mode proactive --dry-run --json)
check "and the mode decides again when the keep ends" True "$(rm_ envy)"
# minmacs keep with no word lists every keep with its time left. It only reads, so it runs cold, with no app.
"$WF" keep "$W/envy" --days 2 >/dev/null
check "keep with no word lists the kept worktree by name, until about two days ahead, given by the command line" \
  "workforest $W/envy envy cli yes" \
  "$(MINMACS_COLD=1 "$BIN" keep --json | json "' | '.join(' '.join([k['expert'], k['key'], k['name'], k['by'], 'yes' if abs(k['until'] - __import__('time').time() - 2 * 86400) < 600 else str(k['until'])]) for k in j if k['name'] == 'envy')")"
check "and its text says the part and the time left" 1 "$(MINMACS_COLD=1 "$BIN" keep | grep -cE '^envy +Worktrees +(1 d 23 h|2 d) left +cli$')"
"$WF" keep "$W/envy" --off >/dev/null
check "a home with nothing kept says so" "Nothing is kept. []" \
  "$(MINMACS_HOME="$wf/keepless" MINMACS_COLD=1 "$BIN" keep) $(MINMACS_HOME="$wf/keepless" MINMACS_COLD=1 "$BIN" keep --json | tr -d ' \n')"

echo "== eager: the worktree must show evidence"
RV_TEST_UNSURE=/judged RV_TEST_KEEP=/judged "$WF" review --model haiku --mode eager --fresh >/dev/null 2>&1
r=$(python3 -c "
import json
hit=False
for line in open('$RV_TEST_SENT.judge'):
    if line.strip(): hit = hit or any(f['id'].endswith('/judged') or (f['id'].startswith('mm-review-item-') and f.get('folder') == 'judged') for b in json.loads(line).get('blocks',[]) for f in b.get('f',[]))
print(hit)");                                                              check "an unsure worktree goes to the judge" True "$r"
P=$("$WF" auto --mode eager --dry-run --json)
check "the judge keeps it with evidence" False "$(rm_ judged)"
case "$(why judged)" in evidence:*) r=yes;; *) r="$(why judged)";; esac;  check "and says what the evidence is" yes "$r"
RV_TEST_UNSURE=/judged "$WF" review --model haiku --mode eager --fresh >/dev/null 2>&1
P=$("$WF" auto --mode eager --dry-run --json)
check "without evidence eager removes it" True "$(rm_ judged)"
wf_since=$(cat "$MINMACS_HOME/watching-since"); date +%s > "$MINMACS_HOME/watching-since"
r=$("$WF" auto --mode eager --dry-run --json | json "[p['remove'] for p in j['plan'] if p['path'].endswith('/judged')][0]")
                                                                          check "but not before MinMacs has watched a day" False "$r"
echo "$wf_since" > "$MINMACS_HOME/watching-since"
"$WF" mode eager >/dev/null
"$WF" auto --mode eager --path "$W/judged" >/dev/null
check "auto removes it" no "$(wf_has "$W/judged")"
G -C "$A" rev-parse --verify -q judged >/dev/null;                         check "and keeps the unmerged branch" 0 "$?"

echo "== ignored files are saved, caches are not"
RV_TEST_GO=/envy "$WF" review --model haiku --mode eager --fresh >/dev/null 2>&1
"$WF" auto --mode eager --path "$W/envy" >/dev/null
check "envy is removed" no "$(wf_has "$W/envy")"
# Eager removed this on its own, and it keeps a way back, as everything MinMacs removes does.
check "a mode's removal keeps a way back" "False trash" \
  "$("$MM" restore --list --json --limit 6 | json "(lambda r: '%s %s' % (r['removal']['wants'], r['removal']['choice']))([r for r in j['records'] if r['kind'] == 'remove'][0])")"
REC=$("$WF" removed --json)
check ".env is saved" True "$(echo "$REC" | json "'.env' in j[0]['saved']")"
check "node_modules is not" False "$(echo "$REC" | json "any('node_modules' in s for s in j[0]['saved'])")"
"$WF" restore "$(echo "$REC" | json "j[0]['id']")" >/dev/null;           check "restore by id works" 0 "$?"
check "and puts .env back" "DB_PASSWORD=hunter2" "$(cat "$W/envy/.env" 2>/dev/null)"
check "without the cache" no "$(wf_has "$W/envy/node_modules")"

echo "== remove checks again"
"$WF" remove "$W/dirty" --yes >/dev/null 2>&1;                            check "remove refuses uncommitted changes, exit 1" 1 "$?"
check "and the worktree is still there" yes "$(wf_has "$W/dirty")"
"$WF" remove "$W/busy" --yes >/dev/null 2>&1;                             check "remove refuses with a process inside" 1 "$?"
RV_TEST_GO=/squash "$WF" review --model haiku --mode eager --fresh >/dev/null 2>&1
"$WF" list --json >/dev/null   # the walk before the change, as the app's last walk
# A file comes and goes in a subfolder. The worktree's own folder keeps its time, so only a new walk sees the change.
echo late > "$W/squash/docs/late.txt"; rm "$W/squash/docs/late.txt"
r=$("$WF" auto --mode eager --path "$W/squash" --json | json "'removed' if j['actions'] and j['actions'][0]['removed'] else 'kept'")
                                                                          check "a change just before removal keeps it" kept "$r"
check "and the worktree is still there" yes "$(wf_has "$W/squash")"

echo "== 2.0: decision 7, the undo log, the shim and WorkForest 0.1's records"
find "$W/squash" -exec touch -h -t 202501011201 {} +
RV_TEST_GO=/squash "$WF" review --model haiku --mode eager --fresh >/dev/null 2>&1
r=$("$WF" auto --mode eager --path "$W/squash" --json | json "'removed' if j['actions'] and j['actions'][0]['removed'] else j")
                                                                          check "eager removes a squash merge on no remote" removed "$r"
check "after a git bundle" True "$("$WF" removed --json | json "j[0]['bundle']")"
G -C "$A" rev-parse --verify -q squash >/dev/null;                         check "git branch -d keeps a squash-merged branch" 0 "$?"
"$WF" restore "$W/squash" >/dev/null;                                     check "restore recreates it from the record" 0 "$?"
check "at its commit" "squash part two" "$(G -C "$W/squash" log -1 --format=%s 2>/dev/null)"
r=$(python3 -c "import sqlite3; c=sqlite3.connect('$MINMACS_HOME/minmacs.sqlite'); print(c.execute(\"select count(distinct rid) from rows where tbl='undo' and expert='workforest'\").fetchone()[0])" 2>&1)
check "the four removals are undo records in Core's log" 4 "$r"
"$WF" restore "$(echo "$REC" | json "j[0]['id']")" >/dev/null 2>&1;      check "a second restore of the same record is refused" 1 "$?"
"$WF" restore "$(echo "$REC" | json "j[0]['id']")" --dry-run >/dev/null 2>&1; check "a dry run of a restored record says it would not, exit 1" 1 "$?"
r=$("$WF" restore nope 2>&1);                                             check "restore of an unknown id exits 1" 1 "$?"
check "and names trees removed" yes "$(echo "$r" | grep -q 'minmacs trees removed' && echo yes || echo no)"
MINMACS_UNATTENDED=0 "$WF" remove "$W/recent" </dev/null >/dev/null 2>&1;  check "remove without --yes asks for it, exit 2" 2 "$?"
"$WF" remove "$W/merged" --dry-run >/dev/null 2>&1;                       check "remove --dry-run of a protected worktree says kept, exit 1" 1 "$?"
check "and changes nothing" yes "$(wf_has "$W/merged")"
"$MM" _verbs >"$wf/verbs.txt" 2>/dev/null
check "MMExpert registers the trees verb" yes "$(cut -f1 "$wf/verbs.txt" | grep -qx trees && echo yes || echo no)"
check "and worktrees as its other name" yes "$(cut -f1 "$wf/verbs.txt" | grep -qx worktrees && echo yes || echo no)"
check "the legacy name is workforest" workforest "$(awk -F'\t' '$1=="legacyName" {print $2}' "$wf/verbs.txt")"
check "WorkForest registers itself with Core" yes "$(awk -F'\t' '$1=="registered" {print $2}' "$wf/verbs.txt")"
check "the shim turns workforest remove into trees remove" "trees remove /x --yes" "$(awk -F'\t' '$1=="shim" {print $2}' "$wf/verbs.txt")"
check "workforest mode reads Core's mode" eager "$("$WF" mode)"
check "the app binary lists the trees verb" yes "$("$BIN" help 2>/dev/null | grep -q '^  trees ' && echo yes || echo no)"
# WorkForest 0.1 removed a worktree and saved its .env. Its record must still restore, and its files stay as they were.
wt legacy; printf 'LEGACY_TOKEN=keepme\n' > "$W/legacy/.env"
LH=$(G -C "$W/legacy" rev-parse HEAD)
mkdir -p "$WORKFOREST_HOME/removed/0a1b2c3d/files"; cp "$W/legacy/.env" "$WORKFOREST_HOME/removed/0a1b2c3d/files/.env"
G -C "$A" worktree remove "$W/legacy" 2>/dev/null
python3 - "$WORKFOREST_HOME/removed.json" "$A" "$W/legacy" "$LH" <<'PY'
import json, sys, time
valid = {"id": "0a1b2c3d", "at": time.time() - 3600, "repo": sys.argv[2], "path": sys.argv[3], "branch": "legacy", "head": sys.argv[4],
         "branchDeleted": False, "merged": "ancestor", "subject": "first", "diskBytes": 4096, "cacheBytes": 0, "saved": [".env"],
         "skipped": [], "by": "Proactive", "why": "merged, quiet 9d"}
bad_ids = ["../outside", "nested/id", ".", "..", "nul\0id", "", 42]
json.dump([valid, None, 42, [], *[dict(valid, id=bad_id) for bad_id in bad_ids]], open(sys.argv[1], "w"), indent=2)
PY
wf_legacy_sum=$(shasum "$WORKFOREST_HOME/removed.json" | cut -d' ' -f1)
check "WorkForest 0.1 imports only the record with a safe id" 0a1b2c3d \
  "$("$WF" removed --json | json "' '.join(r['legacyID'] for r in j if 'legacyID' in r)")"
"$WF" restore 0a1b2c3d >/dev/null;                                        check "and restores by its 0.1 id" 0 "$?"
check "the worktree is back" yes "$(wf_has "$W/legacy")"
check "with its saved .env" "LEGACY_TOKEN=keepme" "$(cat "$W/legacy/.env" 2>/dev/null)"
check "WorkForest 0.1's removed.json is left as it was" "$wf_legacy_sum" "$(shasum "$WORKFOREST_HOME/removed.json" | cut -d' ' -f1)"
check "and so is its saved file" yes "$([ -f "$WORKFOREST_HOME/removed/0a1b2c3d/files/.env" ] && echo yes || echo no)"
check "a second import adds nothing" 1 "$("$WF" removed --json | json "sum(1 for r in j if r.get('legacyID'))")"
check "the expert never runs git, a process or the model" 0 "$(grep -nE 'NSTask|/usr/bin/git|MMRun\(|MMRunTask|MMGit\(|MMModel|claudePath|codexPath|popen|system\(' Sources/Experts/WorkForest/*.m | grep -c .)"
check "the expert lists no processes itself" 0 "$(grep -nE 'proc_listpids|PROC_PIDVNODEPATHINFO|KERN_PROC_ALL|proc_pidinfo|lsof|nettop|pmset' Sources/Experts/WorkForest/*.m | grep -c .)"
check "the expert walks no folder itself" 0 "$(grep -nE 'fts_open|enumeratorAtPath|contentsOfDirectoryAtPath|getattrlistbulk' Sources/Experts/WorkForest/*.m | grep -c .)"
check "the expert never deletes a file itself" 0 "$(grep -nE 'removeItemAtPath|removeItemAtURL|unlink\(|rmdir\(|trashItemAtURL' Sources/Experts/WorkForest/*.m | grep -c .)"
# clean-up --merged removes, on a worktree of its own, issue #88. cm2 is merged too, and --path leaves it.
wt cm1; wt cm2
find "$W/cm1" "$W/cm2" -exec touch -h -t 202501011200 {} +
"$WF" clean-up --merged --path "$W/cm1" --yes >"$wf/cm.out" 2>&1;         check "clean-up --merged --yes removes a merged worktree with no review of it" 0 "$?"
check "the worktree is gone, and the one outside --path stays" "no yes" "$(wf_has "$W/cm1") $(wf_has "$W/cm2")"
check "it says what it removed" 1 "$(grep -c '^removed app/cm1' "$wf/cm.out")"
check "and names the command that brings it back" 1 "$(grep -c '^removed app/cm1, restore with: minmacs trees restore ' "$wf/cm.out")"
check "the record says who removed it and why" "cli merged, removed by clean-up --merged" "$("$WF" removed --json | json "'%s %s' % (j[0]['by'], j[0]['why'])")"
"$WF" restore "$W/cm1" >/dev/null 2>&1;                                    check "and restore brings it back" "0 yes" "$? $(wf_has "$W/cm1")"
find "$W/cm1" -exec touch -h -t 202501011200 {} +
check "clean-up --merged --yes --json answers in JSON, with the worktree removed and why" "cm1 True merged, removed by clean-up --merged" \
  "$("$WF" clean-up --merged --path "$W/cm1" --yes --json 2>/dev/null | json "' '.join('%s %s %s' % (x['title'].split('/')[-1], x['removed'], x['why']) for x in j['results'])")"
"$WF" restore "$W/cm1" >/dev/null 2>&1;                                    check "and restore brings it back again" "0 yes" "$? $(wf_has "$W/cm1")"
# D3: nobody at the terminal. A removal keeps a way back, so it goes ahead as --yes would, and nothing waits.
# script gives a command a TTY of its own, so a check can tell a person at a terminal from none. Its input stays
# open a few seconds with nothing in it, since script ends its command when its own input ends.
wt cm3; wt cm4; wt cm5
find "$W/cm3" "$W/cm4" "$W/cm5" -exec touch -h -t 202501011200 {} +
wf_t() { perl -e 'alarm shift; exec @ARGV' 60 "$@"; }
wf_t "$WF" clean-up --merged --path "$W/cm3" </dev/null >"$wf/cm3.out" 2>&1
check "D3: clean-up --merged with no TTY and no --yes removes as --yes does, within a minute" "0 no" "$? $(wf_has "$W/cm3")"
check "D3: and its record says the command line removed it" cli "$("$WF" removed --json | json "j[0]['by']")"
sleep 5 | wf_t env MINMACS_UNATTENDED=1 script -q /dev/null "$WF" remove "$W/cm4" >"$wf/cm4.out" 2>&1
check "D3: remove with a TTY and MINMACS_UNATTENDED=1 removes as --yes does" "0 no" "$? $(wf_has "$W/cm4")"
check "remove names the restore command" "1 0 0" \
  "$(grep -c 'minmacs trees restore' "$wf/cm4.out") $(grep -c 'You chose' "$wf/cm4.out") $(grep -c 'cannot be brought back' "$wf/cm4.out")"
sleep 5 | wf_t script -q /dev/null "$WF" remove "$W/cm5" >"$wf/cm5.out" 2>&1
check "D3: with a person at the TTY, remove still wants --yes, exit 2, and removes nothing" "2 yes" "$? $(wf_has "$W/cm5")"
check "D3: and says to add --yes" 1 "$(grep -c 'Add --yes to remove' "$wf/cm5.out")"
"$WF" restore "$W/cm3" >/dev/null 2>&1; "$WF" restore "$W/cm4" >/dev/null 2>&1
G -C "$A" worktree remove --force "$W/cm1" 2>/dev/null; G -C "$A" worktree remove --force "$W/cm2" 2>/dev/null
for c in cm3 cm4 cm5; do G -C "$A" worktree remove --force "$W/$c" 2>/dev/null; done
G -C "$A" branch -q -D cm1 cm2 cm3 cm4 cm5 2>/dev/null
kill "$wf_busy" 2>/dev/null

# Where a removed worktree goes, issue #62 and D2, on worktrees of its own. It runs after the counts above.
. ./test/workforest/removal.sh
# The keep check's fresh read under a root that is a link, issue #125, on repos of its own.
. ./test/workforest/fresh.sh
# trees list by project, DESIGN.md rule 15, on repos of its own.
. ./test/workforest/projects.sh
# tidy with no app running, and a git later than Apple's beside it, issue #126 part 3, on a repo of its own.
. ./test/workforest/tidycold.sh

echo "== recoverable removal checks Git's ident attribute"
# Git's stat check can report a length change before the clean conversion runs. Stage one expansion, then
# replace it with another of the same length so status must compare the normalized blob.
wt ident
printf 'id.txt ident\n' >"$W/ident/.gitattributes"
printf '$Id: %040d $\n' 41 >"$W/ident/id.txt"
G -C "$W/ident" add .gitattributes id.txt
GIT_AUTHOR_DATE=2025-01-01T12:00:00 GIT_COMMITTER_DATE=2025-01-01T12:00:00 G -C "$W/ident" commit -qm ident
G -C "$W/ident" push -q -u origin ident 2>/dev/null
printf '$Id: %040d $\n' 42 >"$W/ident/id.txt"
find "$W/ident" -exec touch -h -t 202501011200 {} +
check "ident: Git reports no change after the same-length rewrite" "" \
  "$(G -C "$W/ident" -c core.fsmonitor=false -c core.untrackedCache=false -c core.checkStat=default -c core.trustctime=true status --porcelain)"
r=$("$WF" remove "$W/ident" --yes 2>&1); wf_ident_exit=$?
check "ident: Remove refuses because of ident and keeps the expanded bytes" '1 yes $Id: 0000000000000000000000000000000000000042 $' \
  "$wf_ident_exit $(case "$r" in (*"uses ident"*) echo yes;; (*) printf '%s' "$r";; esac) $(cat "$W/ident/id.txt")"

echo "== a build without MM_TESTS keeps and stops on its own times whatever the environment says, issue #132"
# The probe prints MMWFRecent, MMWFProactiveQuiet, MMLHIdleSeconds, MMLHMinUptime and MMLHProactiveQuiet in seconds.
# Both runs are in a test home, since that was the gate before: with it, 0 hours dropped three keeps.
# shellcheck disable=SC2086
clang -fobjc-arc -O1 -Wall -mmacosx-version-min=14.0 -ISources -DMM_VERSION='"2.0.0"' \
  -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore -lsqlite3 \
  $wf_src test/workforest/envprobe.m -o "$wf/bin/envprobe" >"$wf/envprobe-clang.log" 2>&1
check "test/workforest/envprobe.m builds without MM_TESTS and with no warnings" 0 \
  "$(grep -c 'warning:' "$wf/envprobe-clang.log"; [ -x "$wf/bin/envprobe" ] || echo 1)"
mkdir -p "$wf/envhome"
ep_plain=$(env -u WORKFOREST_RECENT_HOURS -u WORKFOREST_PROACTIVE_HOURS -u LOCOHOST_IDLE_MINUTES -u LOCOHOST_MIN_UPTIME_MINUTES \
  -u LOCOHOST_PROACTIVE_MINUTES MINMACS_HOME="$wf/envhome" "$wf/bin/envprobe" 2>>"$wf/envprobe.err")
check "envprobe: without switches a day, a week, 30 minutes, 30 minutes and six hours" \
  "recent 86400 proactive 604800 idle 1800 uptime 1800 lh-proactive 21600" "$ep_plain"
for ep_sw in WORKFOREST_RECENT_HOURS WORKFOREST_PROACTIVE_HOURS LOCOHOST_IDLE_MINUTES LOCOHOST_MIN_UPTIME_MINUTES LOCOHOST_PROACTIVE_MINUTES; do
  check "envprobe: with no MM_TESTS, $ep_sw=0 changes nothing" "$ep_plain" \
    "$(env MINMACS_HOME="$wf/envhome" "$ep_sw=0" "$wf/bin/envprobe" 2>>"$wf/envprobe.err")"
done
check "envprobe: with no MM_TESTS, all five at 100000 change nothing" "$ep_plain" \
  "$(env MINMACS_HOME="$wf/envhome" WORKFOREST_RECENT_HOURS=100000 WORKFOREST_PROACTIVE_HOURS=100000 LOCOHOST_IDLE_MINUTES=100000 \
    LOCOHOST_MIN_UPTIME_MINUTES=100000 LOCOHOST_PROACTIVE_MINUTES=100000 "$wf/bin/envprobe" 2>>"$wf/envprobe.err")"
# Without a test home a build with MM_TESTS ignores them too, so this run asks the gate the shipped app has alone.
# "nopref" leaves out idle, which there is the person's locohost.idleMinutes pref; LOCOHOST_IDLE_MINUTES goes through
# the one gate the other two LOCOHOST switches do, and a test home asks it above. The answer is spelled, with the exit.
mkdir -p "$wf/envnohome"
ep_nohome() { env -u MINMACS_HOME -u WORKFOREST_RECENT_HOURS -u WORKFOREST_PROACTIVE_HOURS -u LOCOHOST_IDLE_MINUTES \
  -u LOCOHOST_MIN_UPTIME_MINUTES -u LOCOHOST_PROACTIVE_MINUTES HOME="$wf/envnohome" "$@" "$wf/bin/envprobe" nopref 2>>"$wf/envprobe.err"
  echo "exit $?"; }
check "envprobe: with no MINMACS_HOME and no switch, a day, a week, 30 minutes and six hours, exit 0" \
  "recent 86400 proactive 604800 idle - uptime 1800 lh-proactive 21600|exit 0" "$(ep_nohome | paste -sd'|' -)"
check "envprobe: with no MM_TESTS and no MINMACS_HOME, all five at 0 change nothing" \
  "recent 86400 proactive 604800 idle - uptime 1800 lh-proactive 21600|exit 0" \
  "$(ep_nohome WORKFOREST_RECENT_HOURS=0 WORKFOREST_PROACTIVE_HOURS=0 LOCOHOST_IDLE_MINUTES=0 LOCOHOST_MIN_UPTIME_MINUTES=0 \
    LOCOHOST_PROACTIVE_MINUTES=0 | paste -sd'|' -)"

echo "== the disk walk keeps a new walk once the old one is stale"
# shellcheck disable=SC2086
clang -fobjc-arc -DMM_TESTS -O1 -Wall -mmacosx-version-min=14.0 -ISources -DMM_VERSION='"2.0.0"' \
  -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore -lsqlite3 \
  $wf_src test/workforest/treedisk.m -o "$wf/bin/treedisk" >"$wf/treedisk-clang.log" 2>&1
check "test/workforest/treedisk.m builds with no warnings" 0 "$(grep -c 'warning:' "$wf/treedisk-clang.log"; [ -x "$wf/bin/treedisk" ] || echo 1)"
mkdir -p "$wf/diskhome" "$wf/disk-fixture"; echo x > "$wf/disk-fixture/a.txt"
python3 - "$wf/diskhome/treedisk.json" "$wf/disk-fixture" <<'PY2'
import json, os, sys, time
st = os.lstat(sys.argv[2]); old = time.time() - 3600
fp = "%d:%d:%d.%d" % (st.st_dev, st.st_ino, st.st_mtime_ns // 10**9, st.st_mtime_ns % 10**9)
json.dump({sys.argv[2]: {"fp": fp, "at": old, "value": {"allocated": 4096, "freed": 4096, "cache": 0, "files": 1, "touched": old, "created": 0, "at": old}}},
          open(sys.argv[1], "w"))
PY2
r=$(MINMACS_HOME="$wf/diskhome" "$wf/bin/treedisk" "$wf/disk-fixture")
check "a fresh read past 15 minutes walks again" yes "$([ "${r#* }" -lt 60 ] 2>/dev/null && echo yes || echo "$r")"
check "and keeps that walk for the next cached read" yes "$([ "${r%% *}" -lt 60 ] 2>/dev/null && echo yes || echo "$r")"

echo "== the disk walk skips a checkout the folder watch saw no change in, issue #352"
# test/workforest/treediskbench.m with -DMM_TESTS, which lets 15 minutes pass through MMTreeDiskTestSkew. The watch is
# one FSEvents stream over the fixture trees alone, and its event id lives in its own MINMACS_HOME.
# shellcheck disable=SC2086
clang -fobjc-arc -O1 -Wall -mmacosx-version-min=14.0 -ISources -DMM_VERSION='"2.0.0"' -DMM_TESTS \
  -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore -lsqlite3 \
  $wf_src test/workforest/treediskbench.m -o "$wf/bin/treediskbench" >"$wf/treediskbench-clang.log" 2>&1
check "test/workforest/treediskbench.m builds with no warnings" 0 "$(grep -c 'warning:' "$wf/treediskbench-clang.log"; [ -x "$wf/bin/treediskbench" ] || echo 1)"
mkdir -p "$wf/disktrees" "$wf/diskwatch-home" "$wf/diskbench-home"
python3 test/workforest/treediskfix.py "$wf/disktrees" 4 60 120 >/dev/null
r=$(MINMACS_HOME="$wf/diskwatch-home" BENCH_WAIT="$(test_time 10)" perl -e 'alarm shift; exec @ARGV' "$(test_time 300)" "$wf/bin/treediskbench" --checks "$wf/disktrees/wt000" 2>&1)
rk() { printf '%s\n' "$r" | sed -n "s/^$1=//p"; }
check "a walk from before the watch covered the checkout is not vouched for" "0 walked" "$(rk uncovered)"
check "a walk the watch covered is kept past 15 minutes" "1 kept" "$(rk covered)"
check "a walk that finds what the last one found moves no generation" still "$(rk same_walk_generation)"
check "a change deep among the sources walks again" "0 walked" "$(rk deep_change)"
check "  and that walk moves the generation" moved "$(rk changed_walk_generation)"
check "  and once quiet, the next walk is kept again" "1 kept" "$(rk quiet_again)"
check "a change inside node_modules walks again" "0 walked" "$(rk cache_change)"
check "a change inside .git walks again" "0 walked" "$(rk git_change)"
check "a file dated an hour ahead keeps the walk while the clock is short of it" kept "$(rk ahead_short)"
check "  and walks once the clock reaches it" walked "$(rk ahead_reached)"
check "other cache names end the vouching" "1|0 walked" "$(rk before_names)|$(rk names_changed)"
check "a clone inside the checkout is never vouched for" "0 walked rc=0" "$(rk clone_inside)"
check "stopping the watch ends the vouching" "1|0 walked" "$(rk before_stop)|$(rk stopped)"
check "the kept walk matches a walk now" 1 "$(rk kept_matches_now)"
r=$(MINMACS_HOME="$wf/diskbench-home" BENCH_ROUNDS=2 BENCH_WAIT="$(test_time 10)" perl -e 'alarm shift; exec @ARGV' "$(test_time 300)" "$wf/bin/treediskbench" "$wf/disktrees"/wt* 2>&1)
# The first look walks before the watch covers the trees, so the first round walks each once more, and no round after.
check "the first quiet 15-minute round walks each checkout the watch did not cover yet once more" "walks 4" \
  "$(printf '%s\n' "$r" | sed -n 's/^round 1: \(walks [0-9]*\).*/\1/p')"
check "the second walks no checkout again" "walks 0" "$(printf '%s\n' "$r" | sed -n 's/^round 2: \(walks [0-9]*\).*/\1/p')"
check "and neither moves the generation" "idle 0" "$(printf '%s\n' "$r" | sed -n 's/^generation: \(idle [0-9]*\).*/\1/p')"
check "a change in one checkout's sources and one in another's node_modules walk those two" "walks 2" \
  "$(printf '%s\n' "$r" | sed -n 's/^change: \(walks [0-9]*\).*/\1/p')"
check "every checkout's kept walk matches a walk now" "mismatches 0" "$(printf '%s\n' "$r" | grep '^mismatches')"

if [ "${MINMACS_TEST_HEADLESS:-0}" != 1 ]; then
  echo "== the menu and cards, rendered"
  wf_r="$wf/render"
  if BUILD_DIR="$wf/render-build" tools/render.sh "$wf_r" >"$wf/render.log" 2>&1; then wf_ok=0; else wf_ok=1; tail -20 "$wf/render.log"; fi
  check "tools/render.sh passes every DESIGN.md check" 0 "$wf_ok"
  check "the WorkForest menu follows DESIGN.md rules 3 and 4" 1 "$(grep -c '^ok    workforest: the menu follows' "$wf_r/checks.txt" 2>/dev/null)"
  check "the WorkForest cards follow the card rules" 0 "$(grep -E '^FAIL  workforest' "$wf_r/checks.txt" 2>/dev/null | grep -c .)"
  check "the render draws WorkForest's own specs" yes "$(grep -q '^ok    workforest: the menu is MMWFMenu' "$wf_r/checks.txt" 2>/dev/null && echo yes || echo no)"
  wf_png=0
  for m in light dark contrast-light contrast-dark; do [ -s "$wf_r/workforest-menu-$m.png" ] && wf_png=$((wf_png+1)); done
  check "the WorkForest menu renders in light, dark and Increase Contrast" 4 "$wf_png"
  check "every WorkForest card renders in four appearances" 0 "$(for c in $(ls "$wf_r" | grep -v contrast | sed -n 's/^workforest-card-\(.*\)-light\.png$/\1/p'); do for m in dark contrast-light contrast-dark; do [ -s "$wf_r/workforest-card-$c-$m.png" ] || echo "$c-$m"; done; done | grep -c .)"
  check "WorkForest renders at least four cards" yes "$([ "$(ls "$wf_r" | grep -c '^workforest-card-.*-light\.png$')" -ge 4 ] && echo yes || echo no)"
fi

unset MINMACS_CLAUDE MINMACS_CODEX RV_TEST_SENT MINMACS_ROOTS WORKFOREST_HOME GIT_CONFIG_NOSYSTEM
export CLAUDE_CONFIG_DIR="$wf_saved_claude" CODEX_HOME="$wf_saved_codex"
export MINMACS_HOME="$wf_top"
