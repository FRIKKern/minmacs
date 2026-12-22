# Issue #126, part 3: `minmacs tidy` from start to end with no app running, and a git later than Apple's beside it.
# Sourced by test/workforest.sh once $MM is built, with G, wf, check and json. Fixtures only, all in $wf/tidycold: one
# repo with two linked worktrees, a year quiet, every commit on a remote, both let go by the review's fake model:
#   gone    not merged, its remote branch deleted, its commit kept on another remote branch
#   merged  merged into main and pushed
# Two homes read that same repo, each under one global git config of the fixture's own:
#   clean   empty
#   junk    core.lockFilePid = maybe, which Apple's git 2.39 ignores and git 2.56 refuses in every command
# The person's shell may run the later git. Where that git cannot answer, no mode may let the unmerged worktree go.
# Both plans are read by the signed app's own CLI, $BIN, in a home where no app runs: `trees plan`, which reads each
# folder now, and `tidy --dry-run`, which does not, so it may only say that the files are not read yet. Neither removes
# anything, and a tidy without --dry-run is refused. The one run that may remove is Eager's own, by path, on a fixture.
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
  tc_c=$1; shift
  env MINMACS_HOME="$tc/home-$tc_c" MINMACS_ROOTS="$tc/code" HOME="$tc/user" CLAUDE_CONFIG_DIR="$tc/claude" CODEX_HOME="$tc/codex" \
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$tc/$tc_c.config" RV_TEST_GO=/gone,/merged RV_TEST_SENT="$tc/sent-$tc_c" \
    perl -e 'alarm shift; exec @ARGV' "$(test_time 60)" "$@" </dev/null
}
# What a removal would change: each worktree's folder, HEAD, branch and file, the repo's list of them, and its branches.
tc_state() {
  for tc_n in gone merged; do
    printf '%s %s %s %s;' "$tc_n" "$(stat -f '%d:%i' "$tc/code/shop.wt/$tc_n" 2>/dev/null)" \
      "$(G -C "$tc/code/shop.wt/$tc_n" rev-parse HEAD 2>/dev/null)" "$(cat "$tc/code/shop.wt/$tc_n/$tc_n.txt" 2>/dev/null)"
  done
  G -C "$tc_repo" worktree list --porcelain | shasum; G -C "$tc_repo" for-each-ref | shasum
}
tc_before=$(tc_state)
check "tidy cold: the fixture has its two worktrees, one whose remote branch is gone" "3 origin/gone|[gone] origin/merged|" \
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
for tc_c in clean junk; do for tc_m in proactive eager; do
  tc_run "$tc_c" "$MM" trees review --model haiku --mode "$tc_m" --fresh >"$tc/review.log" 2>&1
  check "tidy cold: $tc_c, $tc_m: the review runs" 0 "$?"
  tc_run "$tc_c" "$BIN" trees plan --mode "$tc_m" --json >"$tc/plan.json" 2>"$tc/plan.err"; tc_status=$?
  tc_run "$tc_c" "$BIN" tidy workforest --dry-run --mode "$tc_m" --json >"$tc/tidy.json" 2>"$tc/tidy.err"
  check "tidy cold: $tc_c, $tc_m: both plans exit 0 and change nothing" "0 0 True True" \
    "$tc_status $? $(json "j['dryRun']" <"$tc/plan.json") $(json "j['dryRun']" <"$tc/tidy.json")"
  tc_gone=$(tc_says gone | head -1); tc_merged=$(tc_says merged | head -1); tc_tidy=$(tc_says gone | tail -1)
  printf '  row   %-5s %-9s plan: gone %s | merged %s | tidy: gone %s\n' "$tc_c" "$tc_m" "$tc_gone" "$tc_merged" "$tc_tidy"
  if [ "$tc_c" = clean ]; then
    check "tidy cold: clean, $tc_m: both may go" "go go" "${tc_gone%%:*} ${tc_merged%%:*}"
  else
    # MinMacs's own git status passes, as 2.39's does, or fails, as a later Apple git's would. Either way it stays.
    case "$tc_gone" in
      "stays: not merged and its remote branch could not be read"|"stays: git status failed, so its changes are unknown") tc_r=kept ;;
      *) tc_r=$tc_gone ;;
    esac
    check "tidy cold: junk, $tc_m: the unmerged worktree stays, since its remote branch is not known" kept "$tc_r"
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
