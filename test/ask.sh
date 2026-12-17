# ===== Ask MinMacs, tier 0: slice 4 of the window's center =====
# Sourced by test.sh after core. A question typed into the window's middle, or given to `minmacs ask`, is answered
# from what MinMacs knows: the log's rows, the window's rows and Fix Everything's plan. No model is asked and nothing
# goes on the network. Every ask is a row of the log's ask table. An answer never acts: a keep or an undo comes back as
# the existing button and verb, and only a press on it does anything.
# It builds test/window/window.m, which includes test/window/ask.m, as test/log.sh does, and runs its ask modes, each
# in a home of its own inside the test home. The CLI checks run the built binary in another such home, on log rows the
# tool wrote there. The one press it makes is Keep in the controller check, which keeps a fixture worktree in that
# home's own files. No process is signaled.

ak_dir="$MINMACS_HOME_P/ask.$$"
mkdir -p "$ak_dir"
# Tier 1 asks Claude through the reviews' path. The real claude never runs here: MINMACS_CLAUDE names the fake.
export MINMACS_CLAUDE="$ROOT/test/ask/fakeclaude.py" MINMACS_CODEX="$ak_dir/no-codex" ASK_FAKE_SENT="$ak_dir/sent.txt"
ak_shell="Sources/Shell/MMWindowFeed.m Sources/Shell/MMWindowRestFeed.m Sources/Shell/MMWindowInsides.m Sources/Shell/MMWindowControllerInsides.m Sources/Shell/MMWindowRows.m Sources/Shell/MMWindowAgent.m Sources/Shell/MMWindowRules.m Sources/Shell/MMWindowJSON.m Sources/Shell/MMFixRunner.m Sources/Shell/MMWindowLog.m Sources/Shell/MMWindowLogVerb.m Sources/Shell/MMWindowLogRun.m Sources/Shell/MMWindowLogFold.m Sources/Shell/MMAsk.m Sources/Shell/MMAskGains.m Sources/Shell/MMAskCLI.m Sources/Shell/MMAskClaude.m Sources/Shell/MMKeepCLI.m Sources/Shell/MMWindowMenu.m Sources/Shell/MMWindowActs.m Sources/Shell/MMWindowController.m Sources/Shell/MMWindowControllerPresses.m"
ak_ui="Sources/UI/Window/MMWindowModel.m Sources/UI/Window/MMWindowServing.m Sources/UI/Window/MMWindowAnswer.m Sources/UI/Window/MMWindowFixtureAsk.m Sources/UI/Window/MMWindowCounts.m Sources/UI/Window/MMWindowCollapse.m Sources/UI/Window/MMWindowRest.m Sources/UI/Window/MMWindowFixtureRest.m Sources/UI/Window/MMWindowSelf.m Sources/UI/Window/MMWindowFixture.m Sources/UI/Window/MMWindowFixtureRows.m Sources/UI/Window/MMWindowFixtureMore.m Sources/UI/Window/MMWindowFixtureLog.m Sources/UI/Window/MMWindowFixtureWeek.m Sources/UI/Window/MMPermsModel.m Sources/UI/MMFormat.m"
ak_cc="clang -fobjc-arc -O1 -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wno-unused-parameter -Wstrict-prototypes -Werror -DMM_TESTS"
# shellcheck disable=SC2086
$ak_cc $(find Sources/Core -name '*.m' | LC_ALL=C sort) $ak_shell $ak_ui test/window/window.m \
  -framework Cocoa -framework IOKit -framework UserNotifications -lsqlite3 -o "$ak_dir/asktest-$$" >"$ak_dir/build.log" 2>&1
ak_r=$?
check "ask: the test binary builds with no warnings" 0 "$ak_r"
[ "$ak_r" = 0 ] || tail -20 "$ak_dir/build.log"

ak_tab=$(printf '\t')
ak_checks() {
  while IFS="$ak_tab" read -r ak_tag ak_name ak_want ak_got; do
    case "$ak_tag" in
      CHECK) check "$ak_name" "$ak_want" "$ak_got" ;;
      info) echo "  info  $ak_name" ;;
    esac
  done <"$1"
}
ak_run() { # mode [home]
  ak_h="${2:-$ak_dir/home-$1}"
  mkdir -p "$ak_h"
  MINMACS_HOME="$ak_h" "$ak_dir/asktest-$$" "$ak_h/fixtures" "$1" >"$ak_dir/$1.out" 2>"$ak_dir/$1.err"
  ak_x=$?
  check "ask: $1 ran to the end" "0 END" "$ak_x $(tail -1 "$ak_dir/$1.out")"
  [ "$ak_x" = 0 ] || tail -10 "$ak_dir/$1.err"
  ak_checks "$ak_dir/$1.out"
}

ak_home="$ak_dir/cli"
if [ "$ak_r" = 0 ]; then
  echo "-- each kind of question, the fallback, the ask row and nothing acting, on the window's own model"
  ak_run ask-engine
  ak_run ask-rows "$ak_home"
  echo "-- tier 1: what the rules cannot answer goes to Claude, through a fake claude"
  ak_run ask-claude
  if [ "${MINMACS_TEST_HEADLESS:-0}" != 1 ]; then
    echo "-- the window's controller: answers in a later model, Keep only on a press, nothing on main"
    ak_run ask-controller
    ak_run ask-claude-controller
  fi
fi

echo "-- CLI and shell regressions"
ak_ver=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)
# shellcheck disable=SC2046
clang -fobjc-arc -O1 -Wall -Werror -mmacosx-version-min=14.0 -ISources -DMM_TESTS -DMM_VERSION="\"$ak_ver\"" \
  $(find Sources -name '*.m' ! -path 'Sources/main.m' | LC_ALL=C sort) test/ask/edges.m \
  -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore \
  -lsqlite3 -o "$ak_dir/edges-$$" >"$ak_dir/edges-build.log" 2>&1
ak_r=$?
check "ask: the CLI and shell fixture builds" 0 "$ak_r"
if [ "$ak_r" = 0 ]; then
  mkdir -p "$ak_dir/edges-home"
  MINMACS_HOME="$ak_dir/edges-home" perl -e 'alarm shift; exec @ARGV' 10 "$ak_dir/edges-$$" >"$ak_dir/edges.out" 2>"$ak_dir/edges.err"
  ak_r=$?
  check "ask: the CLI and shell fixture ran to the end" "0 END" "$ak_r $(tail -1 "$ak_dir/edges.out")"
  [ "$ak_r" = 0 ] || tail -15 "$ak_dir/edges.err"
  ak_checks "$ak_dir/edges.out"
else
  tail -20 "$ak_dir/edges-build.log"
fi

echo "-- minmacs ask, for BarkBot and the command line"
. "$ROOT/test/lib/legacy-cli.sh"
ak_bin() { MINMACS_HOME="$ak_home" perl -e 'alarm shift; exec @ARGV' 120 "$fixture_cli" "$@"; }
ak_rows() { /usr/bin/sqlite3 "$ak_home/minmacs.sqlite" "$1" 2>/dev/null; }
ak_before="$(ak_rows "SELECT count(*) FROM rows WHERE tbl = 'undo' AND state = 'restored'") $(ak_rows "SELECT count(*) FROM rows WHERE tbl = 'keep'")"
ak_bin ask "why did you quit chat" --json >"$ak_dir/why.json" 2>"$ak_dir/why.err"
check "ask: minmacs ask --json exits 0" 0 "$?"
check "ask: --json has the question, the kind, the answer, who answered, the tokens, the entries, the suggestion, the examples and the row" \
  "answer answeredBy entries examples kind question row suggest tokens" "$(json "' '.join(sorted(j.keys()))" <"$ak_dir/why.json")"
check "ask: why did you quit chat gives the quit from the log with its own reason, answered by the rules" \
  "why|rules|1|Quit Chat. Undo opens it again.|Its reason: Memory pressure.|None" \
  "$(json "'|'.join(str(x) for x in [j['kind'], j['answeredBy'], len(j['entries']), j['entries'][0]['sentence'], j['entries'][0]['why'], j['suggest']])" <"$ak_dir/why.json")"
check "ask: an entry has its sentence, why, quiet line, row and log entry" "detail logKey row sentence why" \
  "$(json "' '.join(sorted(j['entries'][0].keys()))" <"$ak_dir/why.json")"
ak_bin ask --json undo the last one >"$ak_dir/undo.json" 2>&1
check "ask: undo the last one suggests the existing verb with its record, and acts on nothing" "undo|r-a1|minmacs restore r-a1|action command target title" \
  "$(json "'|'.join([j['kind'], j['suggest']['target'], j['suggest']['command'], ' '.join(sorted(j['suggest'].keys()))])" <"$ak_dir/undo.json")"
ak_calls() { if [ -f "$ASK_FAKE_SENT.calls" ]; then wc -l <"$ASK_FAKE_SENT.calls" | tr -d ' '; else echo 0; fi; }
ak_c0=$(ak_calls)
ak_bin ask --json --no-model "is it going to rain tomorrow" >"$ak_dir/unknown.json" 2>&1
check "ask: with --no-model a question no rule knows gets the honest fallback and three examples, and Claude is not asked" \
  "unknown|rules|I can't answer that without the model yet.|3|0|None|$ak_c0" \
  "$(json "'|'.join(str(x) for x in [j['kind'], j['answeredBy'], j['answer'], len(j['examples']), len(j['entries']), j['suggest']])" <"$ak_dir/unknown.json")|$(ak_calls)"
ak_bin ask --json "Hey!" >"$ak_dir/hey.json" 2>&1
check "ask: minmacs ask Hey! is answered by Claude through the fake, with its tokens, in one call" \
  "claude|claude|300|$((ak_c0 + 1))" "$(json "'|'.join(str(x) for x in [j['kind'], j['answeredBy'], j['tokens']])" <"$ak_dir/hey.json")|$(ak_calls)"
ak_text=$(ASK_FAKE_MODE=undo ak_bin ask "can that stop come back" 2>&1)
check "ask: an ACTION line from Claude comes back as the rules' verb to run, which runs not" "yes yes no" \
  "$(printf '%s\n' "$ak_text" | grep -q '^To do it: minmacs restore r-a1$' && echo yes || echo no) $(printf '%s\n' "$ak_text" | grep -q '^  Answered by Claude · 300 tokens$' && echo yes || echo no) $(printf '%s\n' "$ak_text" | grep -q 'ACTION' && echo yes || echo no)"
ak_c1=$(ak_calls)
ak_bin ask --json "what would you clean now" >/dev/null 2>&1
check "ask: a question the rules answer from the command line never asks Claude" "$ak_c1" "$(ak_calls)"
ASK_FAKE_MODE=fail ak_bin ask --json "Hello again!" >"$ak_dir/fail.json" 2>&1
check "ask: a signed-out claude is said honestly, with the rules' examples" "rules|3|yes" \
  "$(json "'|'.join(str(x) for x in [j['answeredBy'], len(j['examples']), 'yes' if j['answer'].startswith('Claude isn' + chr(39) + 't reachable: Not logged in') else j['answer']])" <"$ak_dir/fail.json")"
ak_bin ask --json "what would you clean now" >"$ak_dir/plan.json" 2>&1
check "ask: what would you clean now is the plan of Fix Everything, which runs nothing until pressed" "plan yes" \
  "$(json "j['kind'] + ' ' + ('yes' if j['answer'].startswith('Fix Everything') else j['answer'])" <"$ak_dir/plan.json")"
ak_text=$(ak_bin ask undo the last one 2>&1)
check "ask: the text says the answer, the entry and the verb to run, and runs it not" "yes yes" \
  "$(printf '%s\n' "$ak_text" | grep -q '^The newest thing can still be taken back. Nothing changes until you press Undo.$' && echo yes || echo no) $(printf '%s\n' "$ak_text" | grep -q '^To do it: minmacs restore r-a1$' && echo yes || echo no)"
ak_bin ask >/dev/null 2>&1
check "ask: no question is a usage error" 2 "$?"
check "ask: no answer acted: nothing was taken back and nothing kept" "$ak_before" \
  "$(ak_rows "SELECT count(*) FROM rows WHERE tbl = 'undo' AND state = 'restored'") $(ak_rows "SELECT count(*) FROM rows WHERE tbl = 'keep'")"
check "ask: every ask wrote one ask row, by the command line, two answered by Claude with their tokens" "9 cli 2 600" \
  "$(ak_rows "SELECT count(*) FROM rows WHERE tbl = 'ask'") $(ak_rows "SELECT DISTINCT json_extract(body, '\$.by') FROM rows WHERE tbl = 'ask'") $(ak_rows "SELECT count(*) FROM rows WHERE tbl = 'ask' AND json_extract(body, '\$.answeredBy') = 'claude'") $(ak_rows "SELECT sum(json_extract(body, '\$.tokens')) FROM rows WHERE tbl = 'ask' AND json_extract(body, '\$.answeredBy') = 'claude'")"
check "ask: the row holds the question as asked" "why did you quit chat" "$(ak_rows "SELECT json_extract(body, '\$.question') FROM rows WHERE tbl = 'ask' ORDER BY row LIMIT 1")"
check "ask: minmacs log tells the asks, newest first" "ask yes" \
  "$(ak_bin log --json --limit 1 | json "j['entries'][0]['kind'] + ' ' + ('yes' if j['entries'][0]['sentence'] == 'Asked \u201Cundo the last one\u201D. Answered from what MinMacs knows, with no model.' else j['entries'][0]['sentence'])")"
check "ask: help lists ask, as a verb that changes nothing" "1 False" \
  "$(ak_bin help --json | json "str(sum(1 for v in j['verbs'] if v['verb'] == 'ask')) + ' ' + str([v['mutates'] for v in j['verbs'] if v['verb'] == 'ask'][0])")"

# Two gains rows of today, written where the CLI's gains table reads them: a stop that gave back memory and a removal
# that freed disk. What came back is answered from them, with no model.
ak_now=$(date +%s)
ak_rows "INSERT INTO gains (rid, kind, who, by, expert, subject, at, memory, disk, disk_state, items) VALUES ('g-ask-mem-$$', 'server', 'you', 'cli', 'locohost', ':3999 fixture', $ak_now - 2, 1073741824, 0, 'none', 1), ('g-ask-disk-$$', 'worktree', 'you', 'cli', 'workforest', 'fixture-tree', $ak_now - 1, 0, 2000000000, 'freed', 1)"
ak_c2=$(ak_calls)
ak_bin ask 'what came back today' --no-model --json >"$ak_dir/gains.json" 2>&1
check "ask: what came back today is answered from the gains table by the rules, with both numbers and an entry for each action, and Claude is not asked" \
  "gains|rules|2|True|True|$ak_c2" \
  "$(json "'|'.join(str(x) for x in [j['kind'], j['answeredBy'], len(j['entries']), '1.0 GB memory' in j['answer'], '2.0 GB disk' in j['answer']])" <"$ak_dir/gains.json")|$(ak_calls)"
ak_bin ask 'what would you free now' --no-model --json >"$ak_dir/gains-plan.json" 2>&1
check "ask: what would come back is still the plan" plan "$(json "j['kind']" <"$ak_dir/gains-plan.json")"

ak_bin keep 99999 --dry-run >/dev/null 2>&1
check "ask: minmacs keep names nothing for a port nothing serves" 1 "$?"
ak_bin keep --dry-run >/dev/null 2>&1; ak_k1=$?
ak_bin keep 3000 --days -1 --dry-run >/dev/null 2>&1; ak_k2=$?
ak_bin keep 3000 --days x --dry-run >/dev/null 2>&1; ak_k3=$?
check "ask: minmacs keep with nothing to keep, days below 0 or days not a number, is a usage error" "2 2 2" "$ak_k1 $ak_k2 $ak_k3"
ak_bin keep 3000 --days x >/dev/null 2>&1; ak_k1=$?
ak_bin keep 3000 --days 2 >/dev/null 2>&1; ak_k2=$?
check "ask: with no app, keep names a bad --days with 2 before saying the app is needed with 3" "2 3" "$ak_k1 $ak_k2"
ak_bin keep 3000 --days 1e20 --dry-run --json >/dev/null 2>&1
check "ask: keep refuses a duration that overflows its timestamps" 2 "$?"
# The words of a dry run, on a repo of this home's own that the cold CLI finds through MINMACS_ROOTS and nothing else:
# one day reads 'for 1 day', not '1 days', and --days 0 says it would end the keep, not that the thing is no longer kept.
ak_repo="$ak_dir/code/keepme"
git -c init.defaultBranch=main init -q "$ak_repo"
printf 'x\n' >"$ak_repo/a.txt"
git -C "$ak_repo" add a.txt && git -c user.name=Fixture -c user.email=fixture@example.com -c commit.gpgsign=false -C "$ak_repo" commit -qm first
ak_keep() { MINMACS_COLD=1 MINMACS_ROOTS="$ak_dir/code" ak_bin keep "$ak_repo" "$@" --dry-run 2>&1; }
ak_text=$(ak_keep --days 1)
check "ask: keep --days 1 --dry-run says it would keep it for 1 day" "yes no" \
  "$(printf '%s\n' "$ak_text" | grep -q '^would keep: no rule acts on .* for 1 day$' && echo yes || echo "$ak_text") $(printf '%s\n' "$ak_text" | grep -q 'days' && echo yes || echo no)"
ak_text=$(ak_keep --days 0)
check "ask: keep --days 0 --dry-run says it would end the keep" "yes no" \
  "$(printf '%s\n' "$ak_text" | grep -q '^would end the keep of ' && echo yes || echo "$ak_text") $(printf '%s\n' "$ak_text" | grep -q 'no longer kept' && echo yes || echo no)"
ak_text=$(cd "$ak_dir/code" && MINMACS_COLD=1 MINMACS_ROOTS="$ak_dir/code" ak_bin keep ./keepme --dry-run --json)
check "ask: keep resolves a relative path against the caller's directory" keepme "$(printf '%s\n' "$ak_text" | json "j['name']")"
ak_bin work wrap-up "$ak_repo" extra --dry-run >/dev/null 2>&1; ak_k1=$?
ak_bin tidy locohost extra --dry-run >/dev/null 2>&1; ak_k2=$?
ak_bin where 1 --port 443 --dry-run >/dev/null 2>&1; ak_k3=$?
ak_bin mode locohost idle extra --dry-run >/dev/null 2>&1; ak_k4=$?
check "CLI: ambiguous targets and extra words are usage errors" "2 2 2 2" "$ak_k1 $ak_k2 $ak_k3 $ak_k4"
check "ask: help lists keep, as a verb that changes things" "1 True" \
  "$(ak_bin help --json | json "str(sum(1 for v in j['verbs'] if v['verb'] == 'keep')) + ' ' + str([v['mutates'] for v in j['verbs'] if v['verb'] == 'keep'][0])")"

echo "-- the sources"
check "ask: the rules ask no model, open no connection and run no process" 0 \
  "$(grep -cE '\bMMModel\b|MMInvestigate|NSURLSession|NSURLConnection|CFSocket|nw_|https?://|NSTask|posix_spawn|popen\(|system\(|claude -p|codex' Sources/Shell/MMAsk.m Sources/Shell/MMAskGains.m Sources/Shell/MMAskCLI.m | awk -F: '{s+=$2} END {print s+0}')"
check "ask: tier 1 reaches Claude only through the reviews' MMModel askClaude, once, and opens no connection or process of its own" "1 0" \
  "$(grep -c '\[MMModel askClaude:' Sources/Shell/MMAskClaude.m) $(grep -cE 'MMInvestigate|NSURLSession|NSURLConnection|https?://|NSTask|posix_spawn|popen\(|system\(|codex' Sources/Shell/MMAskClaude.m)"
check "ask: tier 1 runs off main, on the ask queue, and only where the rules said unknown" "1 1" \
  "$(grep -c 'MMQueue(@"core", @"ask", QOS_CLASS_USER_INITIATED)' Sources/Shell/MMWindowController.m) $(grep -c 'if (\[answer.kind isEqualToString:@"unknown"\] && !\[a has:@"--no-model"\] && MMAskUsesClaude())' Sources/Shell/MMAskCLI.m)"
check "ask: the engine acts on nothing: no keep, no restore, no action" 0 \
  "$(grep -cE 'MMKeep keep:|restore:|MMRunAction|MMRunWrapUp|MMRemoval' Sources/Shell/MMAsk.m Sources/Shell/MMAskGains.m Sources/Shell/MMAskCLI.m Sources/Shell/MMAskClaude.m | awk -F: '{s+=$2} END {print s+0}')"
check "ask: the engine and the answer's model import no AppKit" 0 \
  "$(grep -cE '#import <(Cocoa|AppKit)' Sources/Shell/MMAsk.h Sources/Shell/MMAsk.m Sources/Shell/MMAskCLI.m Sources/Shell/MMAskClaude.m Sources/UI/Window/MMWindowAnswer.m | awk -F: '{s+=$2} END {print s+0}')"
check "ask: only a press keeps: the controller's Keep is the one MMKeep of the window, and Undo is the log's own restore" "1 1" \
  "$(cat Sources/Shell/MMWindowController.m Sources/Shell/MMWindowControllerPresses.m | grep -c 'MMKeep keep:') $(grep -c 'MMUndo.shared restore:' Sources/Shell/MMWindowController.m)"
check "ask: the views name no Core type and read no disk" 0 \
  "$(grep -cE '#import "Core/|MMLog |sqlite|NSFileManager|contentsOfFile|MMKeep|MMUndo' Sources/UI/Window/MMWindowAsk.m Sources/UI/Window/MMWindowViewAsk.m | awk -F: '{s+=$2} END {print s+0}')"
check "ask: no timer in the engine or the views, and each file under 500 lines" "0 0" \
  "$(grep -cE 'NSTimer|dispatch_source|MMTimer\(|afterDelay' Sources/Shell/MMAsk.m Sources/Shell/MMAskCLI.m Sources/Shell/MMAskClaude.m Sources/UI/Window/MMWindowAsk.m Sources/UI/Window/MMWindowViewAsk.m | awk -F: '{s+=$2} END {print s+0}') $(wc -l Sources/Shell/MMAsk.m Sources/Shell/MMAskCLI.m Sources/UI/Window/MMWindowAsk.m Sources/UI/Window/MMWindowViewAsk.m Sources/UI/Window/MMWindowMiddle.m Sources/UI/Window/MMWindowView.m | awk '$2 != "total" && $1 >= 500' | grep -c .)"
check "ask: PRIVACY.md says what an ask sends to Claude, and when" "1 1" "$(grep -c '^## Ask MinMacs$' docs/PRIVACY.md) $(grep -ci 'only when a person or a verb asks a question the rules cannot answer' docs/PRIVACY.md)"

[ "${MINMACS_TEST_HEADLESS:-0}" != 1 ] || return 0
echo "-- the window's pictures"
ak_out="$ak_dir/render"
BUILD_DIR="$ak_dir/render-build" tools/render.sh "$ak_out" >"$ak_dir/render.log" 2>&1
check "ask: the render tool draws the window" 0 "$?"
check "ask: the field empty and typing, eight answers and the three of tier 1, in dark and Increase Contrast" 22 "$(ls "$ak_out"/window/ask-*.png 2>/dev/null | wc -l | tr -d ' ')"
# 33: 31 before the focused-link replacement and user-edit protection checks.
check "ask: the window's ask checks pass" "33 0" "$(grep -c 'window ask' "$ak_out/checks.txt" 2>/dev/null) $(grep '^FAIL' "$ak_out/checks.txt" 2>/dev/null | grep -c 'window ask')"
grep '^FAIL' "$ak_out/checks.txt" 2>/dev/null | sed 's/^/        /'
check "ask: no window check fails, the log's and the words' among them" 0 "$([ -f "$ak_out/checks.txt" ] && { grep -c '^FAIL' "$ak_out/checks.txt"; true; } || echo missing)"
