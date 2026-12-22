# Issue #126, part 3: `minmacs tidy` from start to end with no app running, and a git later than Apple's beside it.
# Sourced by test/workforest.sh once $MM is built, with G, wf, check and json. Fixtures only, all in $wf/tidycold: one
# repo with three linked worktrees, a year quiet, every commit on a remote, all let go by the review's fake model:
#   gone    not merged, its remote branch deleted, its commit kept on another remote branch
#   merged  merged into main and pushed
#   loose   a detached HEAD, not merged, its commit on a remote branch
# Two homes read that same repo, each under one global git config of the fixture's own:
#   clean   empty
#   junk    core.lockFilePid = maybe, which Apple's git 2.39 ignores and git 2.56 refuses in every command
# The person's shell may run the later git. Where that git cannot answer, no mode may let the unmerged worktree go.
# Both plans are read by the signed app's own CLI, $BIN, in a home where no app runs: `trees plan`, which reads each
# folder now, and `tidy --dry-run`, which does not, so it may only say that the files are not read yet. Neither removes
# anything, and a tidy without --dry-run is refused. The runs that may remove are Eager's and Clean Up's, at the end, and
# each has only fixture worktrees to choose from.
echo "== tidy with no app running, and a later git on this Mac, issue #126 part 3"
tc=$(mkdir -p "$wf/tidycold" && cd "$wf/tidycold" && pwd -P); testpath "$tc"
mkdir -p "$tc/code/shop.wt" "$tc/user" "$tc/claude" "$tc/codex"
tc_repo="$tc/code/shop"
(
  export GIT_AUTHOR_DATE="2025-01-01T12:00:00" GIT_COMMITTER_DATE="2025-01-01T12:00:00"
  G init -q --bare "$tc/origin.git"; G clone -q "$tc/origin.git" "$tc_repo" 2>/dev/null
  cd "$tc_repo" && echo one >a.txt && G add -A && G commit -qm first && G push -q -u origin main && G remote set-head origin main
  for n in gone merged; do
    G worktree add -q -b "$n" "$tc/code/shop.wt/$n" main 2>/dev/null
    ( cd "$tc/code/shop.wt/$n" && echo "$n" >"$n.txt" && G add -A && G commit -qm "$n" && G push -q -u origin "$n" )
  done
  G worktree add -q --detach "$tc/code/shop.wt/loose" main 2>/dev/null
  ( cd "$tc/code/shop.wt/loose" && echo loose >loose.txt && G add -A && G commit -qm loose && G push -q origin HEAD:refs/heads/kept-loose )
  G merge -q --ff-only merged && G push -q origin main
  G -C "$tc/code/shop.wt/gone" push -q origin gone:refs/heads/kept-gone && G push -q origin --delete gone
  G fetch -q --prune
) >"$tc/fixture.log" 2>&1
find "$tc/code/shop.wt" -exec touch -h -t 202501011200 {} +
printf '' >"$tc/clean.config"; printf '[core]\n\tlockFilePid = maybe\n' >"$tc/junk.config"
for tc_h in clean junk; do
  mkdir -p "$tc/home-$tc_h"
  # No mode acts before a day of watching. This fixture Mac has watched for two.
  python3 -I -c "import time; print(int(time.time()) - 2 * 86400)" >"$tc/home-$tc_h/watching-since"
done
# tc_run <clean|junk> <command> [arg ...]: under that home and that config, with no terminal and a limit.
tc_run() {
  tc_as=$1; shift
  env MINMACS_HOME="$tc/home-$tc_as" MINMACS_ROOTS="$tc/code" HOME="$tc/user" CLAUDE_CONFIG_DIR="$tc/claude" CODEX_HOME="$tc/codex" \
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$tc/$tc_as.config" RV_TEST_GO=/gone,/merged,/loose RV_TEST_SENT="$tc/sent-$tc_as" \
    perl -e 'alarm shift; exec @ARGV' "$(test_time 60)" "$@" </dev/null
}
# What a removal would change: each worktree's folder, HEAD, branch and file, the repo's list of them, and its branches.
tc_state() {
  for tc_n in gone merged loose; do
    printf '%s %s %s %s;' "$tc_n" "$(stat -f '%d:%i' "$tc/code/shop.wt/$tc_n" 2>/dev/null)" \
      "$(G -C "$tc/code/shop.wt/$tc_n" rev-parse HEAD 2>/dev/null)" "$(cat "$tc/code/shop.wt/$tc_n/$tc_n.txt" 2>/dev/null)"
  done
  G -C "$tc_repo" worktree list --porcelain | shasum; G -C "$tc_repo" for-each-ref | shasum
}
tc_before=$(tc_state)
check "tidy cold: the fixture has its three worktrees, one whose remote branch is gone" "4 origin/gone|[gone] origin/merged|" \
  "$(G -C "$tc_repo" worktree list | grep -c .) $(G -C "$tc_repo" for-each-ref --format='%(upstream:short)|%(upstream:track)' refs/heads/gone refs/heads/merged | paste -sd' ' -)"

# Each git later than Apple's, at the paths MinMacs knows; no package manager is run to find one. lockFilePid came with
# git 2.56, so an older one skips the junk row.
tc_later=""
for tc_git in /opt/homebrew/bin/git /usr/local/bin/git /opt/local/bin/git; do
  [ -x "$tc_git" ] || continue
  tc_v=$(cd / && tc_run clean "$tc_git" --version | sed -n 's/^git version \([0-9][0-9]*\)\.\([0-9][0-9]*\).*/\1 \2/p')
  [ -n "$tc_v" ] && [ "$((${tc_v% *} * 1000 + ${tc_v#* }))" -ge 2056 ] || { echo "  skip  $tc_git is older than 2.56"; continue; }
  tc_later="$tc_later $tc_git"
  tc_ask() { tc_run "$1" "$tc_git" -C "$tc/code/shop.wt/gone" for-each-ref --format='%(upstream:track)' refs/heads/gone 2>/dev/null || echo fatal; }
  check "tidy cold: $tc_git answers under the clean config, and stops under the junk one" "[gone] fatal" "$(tc_ask clean) $(tc_ask junk)"
done
[ -n "$tc_later" ] || echo "  skip  no git from 2.56 on at /opt/homebrew/bin/git, /usr/local/bin/git or /opt/local/bin/git"

# tc_says <worktree>: "go" or "stays" and why, from trees plan, then the same from tidy, one line each.
tc_says() {
  python3 -I -c "
import json, sys
end = '/shop.wt/' + sys.argv[3]
plan = [(p['remove'], p['why']) for p in json.load(open(sys.argv[1]))['plan'] if p['path'].endswith(end)]
tidy = [(e['act'], e['why']) for x in json.load(open(sys.argv[2]))['experts'] for e in x['entries'] if e['finding'].endswith(end)]
for rows in (plan, tidy): print('; '.join(('go' if act else 'stays') + ': ' + why for act, why in rows) or 'not listed')" "$tc/plan.json" "$tc/tidy.json" "$1" 2>&1 | tail -2
}
# tc_kept <words>: "kept" when they hold one of the two reasons a worktree stays for a line only a later git refuses:
# MinMacs's own git status passes, as 2.39's does, or fails, as a later Apple git's would. Else the words themselves.
tc_kept() {
  case "$1" in
    *"not merged and its remote branch could not be read"*|*"git status failed, so its changes are unknown"*) echo kept ;;
    *) printf '%s\n' "${1:-no answer}" ;;
  esac
}
for tc_c in clean junk; do for tc_m in proactive eager; do
  tc_run "$tc_c" "$MM" trees review --model haiku --mode "$tc_m" --fresh >"$tc/review.log" 2>&1
  check "tidy cold: $tc_c, $tc_m: the review runs" 0 "$?"
  tc_run "$tc_c" "$BIN" trees plan --mode "$tc_m" --json >"$tc/plan.json" 2>"$tc/plan.err"; tc_status=$?
  tc_run "$tc_c" "$BIN" tidy workforest --dry-run --mode "$tc_m" --json >"$tc/tidy.json" 2>"$tc/tidy.err"
  check "tidy cold: $tc_c, $tc_m: both plans exit 0 and change nothing" "0 0 True True" \
    "$tc_status $? $(json "j['dryRun']" <"$tc/plan.json") $(json "j['dryRun']" <"$tc/tidy.json")"
  tc_gone=$(tc_says gone | head -1); tc_merged=$(tc_says merged | head -1); tc_tidy=$(tc_says gone | tail -1)
  tc_loose=$(tc_says loose | head -1)
  printf '  row   %-5s %-9s plan: gone %s | merged %s | loose %s | tidy: gone %s\n' "$tc_c" "$tc_m" "$tc_gone" "$tc_merged" "$tc_loose" "$tc_tidy"
  if [ "$tc_c" = clean ]; then
    check "tidy cold: clean, $tc_m: both may go" "go go" "${tc_gone%%:*} ${tc_merged%%:*}"
    [ "$tc_m" = proactive ] || check "tidy cold: clean, $tc_m: so may the detached one" go "${tc_loose%%:*}"
  else
    check "tidy cold: junk, $tc_m: the unmerged worktree stays, since its remote branch is not known" kept "$(tc_kept "$tc_gone")"
    check "tidy cold: junk, $tc_m: so does the detached one, which tracks no branch" kept "$(tc_kept "$tc_loose")"
    check "tidy cold: junk, $tc_m: and tidy lets it stay too" stays "${tc_tidy%%:*}"
  fi
done; done

# Without --dry-run nothing runs: a change needs the app. The shipped build refuses by its M0 guard, and a build with
# that guard off because no app runs.
. "$ROOT/test/lib/legacy-cli.sh"
for tc_c in clean junk; do
  tc_run "$tc_c" "$BIN" tidy workforest --mode eager >"$tc/out" 2>"$tc/err"
  check "tidy cold: $tc_c: the shipped CLI refuses to act" "3 1" "$? $(grep -c 'read-only during M0' "$tc/err")"
  tc_run "$tc_c" "$fixture_cli" tidy workforest --mode eager >"$tc/out" 2>"$tc/err"
  check "tidy cold: $tc_c: with no app, tidy says it cannot change anything" "3 1" \
    "$? $(grep -c 'MinMacs is not running, so tidy cannot change anything' "$tc/err")"
done
check "tidy cold: every worktree, HEAD, branch and file is as it was" "$tc_before" "$(tc_state)"

# Eager's own run, as the app runs it, checks again right before it acts. The unmerged worktree is still there after it.
tc_run junk "$MM" mode workforest eager >/dev/null 2>&1
tc_run junk "$MM" trees auto --mode eager --path "$tc/code/shop.wt/gone" --json >"$tc/auto.json" 2>"$tc/auto.err"; tc_status=$?
printf '  row   junk  Eager runs: %s\n' "$(json "[(x['removed'], x['error']) for x in j['actions']]" <"$tc/auto.json")"
check "tidy cold: junk: Eager's own run takes no action on the unmerged worktree" "0 0" "$tc_status $(json "len(j['actions'])" <"$tc/auto.json")"
check "tidy cold: junk: and every worktree, HEAD, branch and file is as it was" "$tc_before" "$(tc_state)"

# The same line written after the plan and before the action: the plan is clean and says go, and WFCLI_BEFORE_FRESH in
# wfcli.m changes the config right before the fresh read that MMRunAction makes. Every way that takes a worktree nobody
# named has to read it again: Eager's own run, trees clean-up, the menu's Clean Up, workforest://clean-up, and
# clean-up --merged, where the default branch moves back too, so the worktree is no longer merged. Each reason is
# compared, so a run that stopped before that read, or for something else, fails. The home is $tc here, so the repo lies
# inside it, as in the rest of the section. The review runs in Proactive, which asks no judge: Eager's fake judge lets
# every worktree go, and the menu's Clean Up then takes the merged one too, as it may. Only gone goes, so Clean Up has
# one candidate, and that is checked.
echo "-- a line written after the plan, right before the action"
printf '%s\n' "$(cat "$tc/home-clean/watching-since")" >"$tc/watching-since"
tc_main=$(G -C "$tc_repo" rev-parse refs/remotes/origin/main); tc_first=$(G -C "$tc_repo" rev-list --max-parents=0 refs/remotes/origin/main)
tc_junk="cp '$tc/junk.config' '$tc/late.config'"
# tc_late <change, or ""> <wfcli's words ...>
tc_late() {
  if [ -n "$1" ]; then WFCLI_BEFORE_FRESH=$1; export WFCLI_BEFORE_FRESH; else unset WFCLI_BEFORE_FRESH; fi
  shift
  env MINMACS_HOME="$tc" MINMACS_ROOTS="$tc/code" HOME="$tc/user" CLAUDE_CONFIG_DIR="$tc/claude" CODEX_HOME="$tc/codex" \
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$tc/late.config" RV_TEST_GO=/gone RV_TEST_SENT="$tc/sent-late" MINMACS_UNATTENDED=1 \
    perl -e 'alarm shift; exec @ARGV' "$(test_time 60)" "$MM" "$@" </dev/null 2>"$tc/late.err"
  tc_status=$?
  unset WFCLI_BEFORE_FRESH
  return "$tc_status"
}
# tc_fresh <words>: "kept: kept" when MMRunAction kept it on its fresh facts for one of tc_kept's two reasons. A function,
# since macOS's bash 3.2 does not read a case with an open pattern inside $( ).
tc_fresh() {
  case "$1" in
    *"kept: "*) printf 'kept: %s\n' "$(tc_kept "$1")" ;;
    *) printf 'not kept on fresh facts: %s\n' "${1:-no answer}" ;;
  esac
}
cp "$tc/clean.config" "$tc/late.config"
tc_late "" mode workforest eager >/dev/null
for tc_way in eager clean-up menu link merged; do
  cp "$tc/clean.config" "$tc/late.config"
  tc_late "" trees review --model haiku --mode proactive --fresh >"$tc/review.log"
  check "tidy cold: late, $tc_way: the review runs" 0 "$?"
  case $tc_way in
    eager) tc_late "$tc_junk" trees auto --mode eager --path "$tc/code/shop.wt/gone" --json >"$tc/late.json"
      tc_why=$(json "' '.join(str(x['error']) for x in j['actions'])" <"$tc/late.json" 2>&1 | tail -1) ;;
    clean-up) tc_late "$tc_junk" trees clean-up --yes --path "$tc/code/shop.wt/gone" --json >"$tc/late.json"
      tc_why=$(json "' '.join(x['why'] for x in j['results'])" <"$tc/late.json" 2>&1 | tail -1) ;;
    merged) tc_late "git -C '$tc_repo' update-ref refs/remotes/origin/main $tc_first && $tc_junk" \
        trees clean-up --merged --yes --path "$tc/code/shop.wt/merged" --json >"$tc/late.json"
      tc_why=$(json "' '.join(x['why'] for x in j['results'])" <"$tc/late.json" 2>&1 | tail -1)
      G -C "$tc_repo" update-ref refs/remotes/origin/main "$tc_main" ;;
    *) tc_late "$tc_junk" _cleanup "$tc_way" >"$tc/late.json"
      tc_why=$(json "' '.join(j['why'].split())" <"$tc/late.json" 2>&1 | tail -1)
      check "tidy cold: late, $tc_way: Clean Up has the one candidate" 1 "$(json "j['candidates']" <"$tc/late.json" 2>&1 | tail -1)" ;;
  esac
  printf '  row   late  %-9s %s %s\n' "$tc_way" "$tc_why" "$(tail -1 "$tc/late.err")"
  check "tidy cold: late, $tc_way: the config was changed after the plan" yes "$(cmp -s "$tc/late.config" "$tc/junk.config" && echo yes || echo no)"
  check "tidy cold: late, $tc_way: the worktree is kept on the fresh read" "kept: kept" "$(tc_fresh "$tc_why")"
  check "tidy cold: late, $tc_way: and every worktree, HEAD, branch and file is as it was" "$tc_before" "$(tc_state)"
done

# Idle's words on that worktree say what Clean Up does with it.
tc_late "" mode workforest idle >/dev/null
for tc_c in clean junk; do
  cp "$tc/$tc_c.config" "$tc/late.config"
  tc_late "" trees explain "$tc/code/shop.wt/gone" >"$tc/explain-$tc_c.txt"
done
check "tidy cold: Idle says Clean Up is up to the person where it may take the worktree" "1 0" \
  "$(grep -c 'Clean Up and Remove are up to you' "$tc/explain-clean.txt") $(grep -c 'Clean Up leaves it out' "$tc/explain-clean.txt")"
check "tidy cold: and that Clean Up leaves it out where its remote branch is not known" "0 1" \
  "$(grep -c 'Clean Up and Remove are up to you' "$tc/explain-junk.txt") $(grep -c 'Clean Up leaves it out' "$tc/explain-junk.txt")"
