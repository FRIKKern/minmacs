# ===== Performance: the tab's model, Core/MMPerformance.h, design 132-a =====
# Sourced by test.sh after core. It builds test/performance/performance.m with all of Sources/Core and runs it on fixture
# facts: a fake sample, worktrees, git facts, sessions, agents and five fake experts, inside $MINMACS_HOME. No action
# runs and no process starts. Then it reads the model through the built binary's `minmacs performance`.

pf_dir="$MINMACS_HOME/performance.$$"
mkdir -p "$pf_dir/fixtures" "$pf_dir/home"
# A home of its own, so the gains rows of other sections never reach the look-back checks.
pf_home=$(cd "$pf_dir/home" && pwd -P); testpath "$pf_home"
# -O2 as build.sh builds the app, so the bench line reads what the app pays.
pf_cc="clang -fobjc-arc -O2 -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wno-unused-parameter -Wstrict-prototypes -Werror -DMM_TESTS"
$pf_cc $(find Sources/Core -name '*.m' | LC_ALL=C sort) test/performance/performance.m \
  -framework Cocoa -framework IOKit -framework UserNotifications -lsqlite3 -o "$pf_dir/perftest-$$" >"$pf_dir/build.log" 2>&1
pf_r=$?
check "performance: the test binary builds with no warnings" 0 "$pf_r"
[ "$pf_r" = 0 ] || tail -20 "$pf_dir/build.log"

pf_tab=$(printf '\t')
pf_run() { # mode
  MINMACS_HOME="$pf_home" "$pf_dir/perftest-$$" "$pf_dir/fixtures" "$1" >"$pf_dir/$1.out" 2>"$pf_dir/$1.err"
  pf_r=$?
  check "performance: $1 ran to the end" "0 END" "$pf_r $(tail -1 "$pf_dir/$1.out")"
  [ "$pf_r" = 0 ] || tail -10 "$pf_dir/$1.err"
  while IFS="$pf_tab" read -r pf_tag pf_name pf_want pf_got; do
    case "$pf_tag" in
      CHECK) check "$pf_name" "$pf_want" "$pf_got" ;;
      info) echo "  info  $pf_name" ;;
    esac
  done <"$pf_dir/$1.out"
}

if [ "$pf_r" = 0 ]; then
  echo "-- the ring, the sides and the fixes"
  pf_run model
  echo "-- the look-back, from the gains log"
  pf_run lookback
  echo "-- the calm state, with the look-back's rows in the table"
  pf_run calm
  echo "-- a worktree whose size is not measured yet"
  pf_run unmeasured
  echo "-- the busy world under a root that is a link, issue #101"
  pf_run linked
  echo "-- a server under an app, both in fixes: the total counts it once"
  pf_run overlap
  echo "-- invalid samples, reused pids and oversized totals"
  pf_run edges
  echo "-- background processes from fixture samples"
  pf_run rest
  echo "-- what one build costs"
  pf_run bench
  # docs/2.0/BENCH.md, section The Performance model, has the number. The ceiling is ten times it, for a loaded Mac.
  pf_ms=$(awk -F'\t' '$1 == "BENCH" {print $2}' "$pf_dir/bench.out")
  check "performance: one build at fixture scale stays under 6 ms CPU" yes \
    "$(awk -v x="${pf_ms:-99}" 'BEGIN {print (x < 6) ? "yes" : "no"}')"
fi

echo "-- the sources"
check "performance: the model imports no AppKit" 0 "$(cat Sources/Core/MMPerformance.h Sources/Core/MMPerformance.m | grep -cE '#import <(Cocoa|AppKit)')"
check "performance: MMCore.h imports it" 1 "$(grep -c '^#import "Core/MMPerformance.h"' Sources/Core/MMCore.h)"
check "performance: nothing in the model or the verb names the lid" 0 \
  "$(grep -ciwE 'lid|lidOverride|lidClosed' Sources/Core/MMPerformance.h Sources/Core/MMPerformance.m Sources/CLI/MMPerformanceCLI.m | awk -F: '{s+=$2} END {print s+0}')"
# The model reads finding kinds and proposal verbs as strings, so a rename in an expert would drop a row or a fix
# with no error. Each string it reads must still be in the expert that gives it. One word per string: 1 found, 0 not.
pf_has() { # file string...
  pf_f=$1; shift
  for pf_s in "$@"; do grep -qF -- "$pf_s" "Sources/Experts/$pf_f" && printf '1 ' || printf '0 '; done
}
pf_strings="$(pf_has LocoHost/MMLocoHost.m 'kExpert = @"locohost"' 'kind:@"server"' 'verb:@"stop"'
  pf_has MinMacs/MMMinMacsExpert.m 'kExpert = @"minmacs"' 'kind:@"agent"' 'kind:@"app"' 'verb:@"quit"'
  pf_has MinMacs/MMMinMacsWrapUp.m 'kind:@"helper"' 'kind:@"tabs"' '@"urls": urls'
  pf_has WorkForest/MMWorkForest.m 'kExpert = @"workforest"' 'kind:@"worktree"' 'verb:@"remove"'
  pf_has WorkForest/MMWFTree.m '@"sized": @(self.sized)' '@"missing": @(self.missing)'
  pf_has NooNoo/MMNooNooExpert.m 'kExpert = @"noonoo"' 'kKind = @"clutter"' 'verb:@"clean"' 'verb:@"remove"')"
check "performance: the experts still give the kinds and verbs the model reads" "1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1" "${pf_strings% }"
check "performance: the model claims no result in words" 0 \
  "$(grep -ciE 'is clean|everything is fine|nothing needs you|all good' Sources/Core/MMPerformance.m Sources/CLI/MMPerformanceCLI.m | awk -F: '{s+=$2} END {print s+0}')"

echo "-- minmacs performance"
# The verb runs cold here: it reads the fixture gains rows the look-back check wrote, and the Mac's own processes,
# read only, as status does. With MINMACS_HOME set and no MINMACS_ROOTS it walks no worktree.
pf_json=$(MINMACS_HOME="$pf_home" "$BIN" performance --json 2>/dev/null)
check "performance: performance --json runs" 0 "$?"
check "performance: --json has the ring, both sides, the fixes and the look-back" "app disk fixes generation lookBack memory memoryBackOnce needsYou ring" \
  "$(printf '%s' "$pf_json" | json "' '.join(sorted(j))")"
check "performance: --json keeps the ring's memory and disk apart" "disk memory" "$(printf '%s' "$pf_json" | json "' '.join(sorted(j['ring']))")"
check "performance: --json memory parts and other add up to memory used" yes \
  "$(printf '%s' "$pf_json" | json "'yes' if sum(p['bytes'] for p in j['ring']['memory']['parts']) == j['ring']['memory']['used'] else 'no'")"
check "performance: --json disk parts and other add up to disk used" yes \
  "$(printf '%s' "$pf_json" | json "'yes' if sum(p['bytes'] for p in j['ring']['disk']['parts']) == j['ring']['disk']['used'] else 'no'")"
check "performance: --json look-back matches the gains log" "157286400 7340032 104857600 7340032" \
  "$(printf '%s' "$pf_json" | json "'%d %d %d %d' % (j['lookBack']['week']['memoryBack'], j['lookBack']['week']['diskBack'], j['lookBack']['today']['memoryBack'], j['lookBack']['today']['diskBack'])")"
check "performance: --json groups in 132-a's order with its folds" "servers:6 agents:1 apps:2 tabs:0 helpers:0 worktrees:12 clutter:10" \
  "$(printf '%s' "$pf_json" | json "' '.join('%s:%d' % (g['group'], g['fold']) for g in j['memory'] + j['disk'])")"
check "performance: --json fixes are ranked by share" yes \
  "$(printf '%s' "$pf_json" | json "'yes' if all(a['share'] >= b['share'] for a, b in zip(j['fixes'], j['fixes'][1:])) else 'no'")"
check "performance: --json names no lid" 0 "$(printf '%s' "$pf_json" | grep -ciw lid)"
pf_text=$(MINMACS_HOME="$pf_home" "$BIN" performance 2>/dev/null)
check "performance: the text prints memory and disk on their own lines" "1 1" \
  "$(printf '%s\n' "$pf_text" | grep -c '^Memory ') $(printf '%s\n' "$pf_text" | grep -c '^Disk ')"
check "performance: the text has the look-back's numbers" 1 "$(printf '%s\n' "$pf_text" | grep -c '^Back .*this week memory .*today memory')"
check "performance: the text claims no result and names no lid" "0 0" \
  "$(printf '%s\n' "$pf_text" | grep -ciE 'is clean|fine|nothing needs') $(printf '%s\n' "$pf_text" | grep -ciw lid)"
# A worktree whose size is not measured yet, issue #76. One fixture repo with one worktree, read cold in a home of its
# own: no walk of them has ended, so neither has a size. The verb printed their 0 as a reading nobody took.
pf_code="$pf_dir/code"; pf_cold="$pf_dir/cold"
mkdir -p "$pf_code" "$pf_cold"
pf_git() { git -c user.name=Fixture -c user.email=fixture@example.com -c commit.gpgsign=false -c init.defaultBranch=main "$@"; }
pf_git init -q "$pf_code/shop"
( cd "$pf_code/shop" && echo one >a.txt && pf_git add -A && pf_git commit -qm first )
pf_git -C "$pf_code/shop" worktree add -q -b wip "$pf_code/shop.worktrees/wip" main 2>/dev/null
pf_un() { MINMACS_HOME="$pf_cold" MINMACS_ROOTS="$pf_code" MINMACS_COLD=1 GIT_CONFIG_NOSYSTEM=1 "$BIN" performance "$@" 2>/dev/null; }
pf_unjson=$(pf_un --json)
check "performance: --json holds null and measured false for a worktree not measured, never 0" "shop/wip:None:False shop:None:False" \
  "$(printf '%s' "$pf_unjson" | json "' '.join(sorted('%s:%s:%s' % (r['name'], r['number'], r['measured']) for g in j['disk'] if g['group'] == 'worktrees' for r in g['rows']))")"
check "performance: --json marks the ring's worktrees part as no total, and only it" "worktrees" \
  "$(printf '%s' "$pf_unjson" | json "' '.join(p['group'] for p in j['ring']['memory']['parts'] + j['ring']['disk']['parts'] if p['partial'])")"
check "performance: --json disk parts and other still add up to disk used" yes \
  "$(printf '%s' "$pf_unjson" | json "'yes' if sum(p['bytes'] for p in j['ring']['disk']['parts']) == j['ring']['disk']['used'] else 'no'")"
pf_untext=$(pf_un)
check "performance: the text says measuring for worktrees not measured, and prints no number for them" "1 0" \
  "$(printf '%s\n' "$pf_untext" | grep -c '^Disk .*: worktrees measuring, clutter ') $(printf '%s\n' "$pf_untext" | grep -cE 'worktrees (Zero|[0-9])')"
check "performance: the words for a size not measured are the menu window's own" "3 0" \
  "$(grep -cE 'MMWindowSumText\(|MMWindowBackText\(|#import "UI/Window/MMWindowModel.h"' Sources/CLI/MMPerformanceCLI.m) $(grep -cE '@"[^"]*(measuring|so far|or more|not measured)' Sources/CLI/MMPerformanceCLI.m Sources/Core/MMPerformance.m | awk -F: '{s+=$2} END {print s+0}')"
MINMACS_HOME="$pf_home" "$BIN" performance extra >/dev/null 2>&1
check "performance: a word after the verb is a usage error" 2 "$?"
check "performance: help --json lists it as a verb that reads only" "False" \
  "$("$BIN" help --json | json '[v["mutates"] for v in j["verbs"] if v["verb"] == "performance"][0]')"

# Issue #121: realpath calls per scan, Core/Know/MMRealPath.h. test/performance/realpath.m runs on folders it makes
# inside $MINMACS_HOME: no git, no process and no action. A repeated scan of 60 checkouts under a root that is a link
# reads no realpath; a renamed checkout, a renamed and relinked root, a relinked folder and a folder in a renamed one's
# place each resolve fresh.
echo "-- realpath per scan, issue #121"
rp_dir="$MINMACS_HOME_P/realpath.$$"
mkdir -p "$rp_dir/cache" "$rp_dir/scan" "$rp_dir/lean"
rp_cc="clang -fobjc-arc -O2 -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wno-unused-parameter -Wstrict-prototypes -Werror -DMM_TESTS"
# shellcheck disable=SC2046
$rp_cc $(find Sources/Core -name '*.m' | LC_ALL=C sort) test/performance/realpath.m \
  -framework Cocoa -framework IOKit -framework UserNotifications -lsqlite3 -o "$rp_dir/realpath-$$" >"$rp_dir/build.log" 2>&1
rp_r=$?
check "realpath: the test binary builds with no warnings" 0 "$rp_r"
[ "$rp_r" = 0 ] || tail -20 "$rp_dir/build.log"

rp_tab=$(printf '\t')
rp_run() { # mode [n]
  perl -e 'alarm shift; exec @ARGV' 120 "$rp_dir/realpath-$$" "$rp_dir/$1" "$@" >"$rp_dir/$1.out" 2>"$rp_dir/$1.err"
  rp_r=$?
  check "realpath: $1 ran to the end" "0 END" "$rp_r $(tail -1 "$rp_dir/$1.out")"
  [ "$rp_r" = 0 ] || tail -10 "$rp_dir/$1.err"
  while IFS="$rp_tab" read -r rp_tag rp_name rp_want rp_got; do
    case "$rp_tag" in
      CHECK) check "$rp_name" "$rp_want" "$rp_got" ;;
      info) echo "  info  $rp_name" ;;
    esac
  done <"$rp_dir/$1.out"
}

if [ "$rp_r" = 0 ]; then
  echo "-- the kept answers: a repeat reads nothing, a change reads fresh"
  rp_run cache
  echo "-- scans of 60 checkouts, a rename and a relink between them"
  rp_run scan 60
  echo "-- scans of 300 checkouts, a session in every 50th, as in the bench"
  rp_run lean 300
fi

check "realpath: Wrap Up and the walk call realpath only through MMRealPath" "0 0" \
  "$(grep -c 'realpath(' Sources/Core/Act/MMWrapUp.m) $(sed -n '/^+ (instancetype)path:(NSString \*)path repo:/,/^}/p' Sources/Core/Know/MMRepoIndex.m | grep -c 'realpath(')"

# ===== end of performance =====
