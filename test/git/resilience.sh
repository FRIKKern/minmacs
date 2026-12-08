echo "-- Git cache and checkout edge cases"
gr_root="$G/resilience/roots"; gr_repo="$gr_root/repo"; gr_wt="$gr_root/detached"
mkdir -p "$gr_root"
gq init -q "$gr_repo"
gc "$gr_repo" base.txt one base
gq -C "$gr_repo" config remote.origin.url "$G/resilience/unused.git"
gq -C "$gr_repo" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
gq -C "$gr_repo" config branch.main.remote origin
gq -C "$gr_repo" config branch.main.merge refs/heads/main
gr_head=$(git -C "$gr_repo" rev-parse HEAD)
gq -C "$gr_repo" update-ref refs/remotes/origin/main "$gr_head"
gq -C "$gr_repo" worktree add -q --detach "$gr_wt" main
printf 'unsaved work\n' >>"$gr_wt/base.txt"
gq -C "$gr_wt" stash push -q -m detached
GO=$(GIT_CONFIG_NOSYSTEM=0x1 "$GT" facts "$gr_root")
check "git: detached worktree includes its stash" "None|1|0" "$(gf "$gr_wt" branch)|$(gf "$gr_wt" stashes)|$(gf "$gr_wt" dirty)"
check "git: hexadecimal true for GIT_CONFIG_NOSYSTEM preserves upstream" "origin/main|False" \
  "$(gf "$gr_repo" upstream)|$(gf "$gr_repo" upstreamUnknown)"
python3 - "$MINMACS_HOME/git.json" <<'PYEOF'
import json, sys
from pathlib import Path

p = Path(sys.argv[1])
cache = json.loads(p.read_bytes())
for path, entry in cache.items():
    if path.endswith('/resilience/roots/detached'):
        entry['value']['sfp'] = {'corrupt': True}
        entry['value']['status'] = ['bad status']
        del entry['value']['history']['notInDefault']
p.write_text(json.dumps(cache))
PYEOF
GO=$("$GT" facts "$gr_root")
check "git: a malformed status layer is recomputed" "0|1" "$(gf "$gr_wt" dirty)|$(gs statusRuns)"
check "git: a truncated history layer is recomputed" "0|1" "$(gf "$gr_wt" notInDefault)|$(gs historyRuns)"
GO=$(GIT_CONFIG_NOSYSTEM=08 "$GT" fresh "$gr_repo")
check "git: an invalid GIT_CONFIG_NOSYSTEM makes upstream unknown" True "$(printf '%s' "$GO" | json "j['fresh']['upstreamUnknown']")"

check "git: a failed patch producer propagates its exit status" 128 "$("$GT" patch-failure "$gr_repo" | json "j['status']")"
GO=$(perl -e 'alarm shift; exec @ARGV' 15 "$GT" lost-gitfile "$gr_root" "$gr_wt")
check "git: a FIFO lock keeps the worktree locked and returns promptly" "True|None" "$(printf '%s' "$GO" | json "str(j['locked'])+'|'+str(j['reason'])")"
check "git: fresh facts drop a checkout whose gitfile disappeared after the walk" "True|False" \
  "$(printf '%s' "$GO" | json "str(j['before'])+'|'+str(j['after'])")"
check "git: a non-forced update leaves the lost checkout evicted while its former Git directory survives" "True|False|False" \
  "$(printf '%s' "$GO" | json "'|'.join(str(j[k]) for k in ('formerHeadPresent', 'indexed', 'updated'))")"
mv "$gr_wt/.git.saved" "$gr_wt/.git"

# All three checkouts have detached HEAD and no lock, so changing the repository and checkout type is enough.
gr_other="$G/resilience/other"; gr_other_wt="$G/resilience/other-wt"; gr_main="$G/resilience/main"
gq init -q "$gr_other"
gc "$gr_other" base.txt two replacement
gq -C "$gr_other" worktree add -q --detach "$gr_other_wt" main
gq init -q "$gr_main"
gc "$gr_main" base.txt three standalone
gq -C "$gr_main" checkout -q --detach
gr_linked_head=$(git -C "$gr_other_wt" rev-parse HEAD)
gr_main_head=$(git -C "$gr_main" rev-parse HEAD)

gr_alias="$G/resilience/root-link"; ln -s "$gr_root" "$gr_alias"
gr_new_alias="$G/resilience/second-root-link"; ln -s "$gr_root" "$gr_new_alias"
gr_walk() { printf '%s' "$GO" | json "$1"; }
gr_run_retarget() {
  MM_GIT_TEST_RETARGET_ENTRY="$gr_retarget_entry" MM_GIT_TEST_RETARGET_ROOT="$gr_new_alias" \
    MM_GIT_TEST_RETARGET_TO="$gr_retarget_to" "$@"
}
for gr_loss in gitfile folder retarget; do
  gr_lost="walk-lost-$gr_loss"; gr_replaced="walk-replaced-$gr_loss"
  gq -C "$gr_repo" worktree add -q --detach "$gr_root/$gr_lost" main
  gq -C "$gr_repo" worktree add -q --detach "$gr_root/$gr_replaced" main
  gr_extra_root=""; gr_retarget_entry=""; gr_retarget_to=""
  if [ "$gr_loss" != gitfile ]; then gr_extra_root="$gr_new_alias"; fi
  if [ "$gr_loss" = retarget ]; then
    gr_retarget_entry="$gr_new_alias/$gr_lost"; gr_retarget_to="$G/resilience/new-target"
    mkdir -p "$gr_retarget_to/$gr_lost"
    gr_worker_gitdir=$("$GT" dirs "$gr_root/$gr_lost" | json "j['dirs']['gitDir']")
    gr_worker_reply=$(printf '{"id":1,"method":"findWorktrees","args":{"roots":["%s"]}}\n' "$gr_new_alias" |
      gr_run_retarget perl -e 'alarm shift; exec @ARGV' 15 "$GT" _walk)
    check "git: the worker reads the resolved checkout after the new alias is retargeted" True \
      "$(printf '%s' "$gr_worker_reply" | python3 -c '
import json, os, sys
alias, checkout, gitdir, target = sys.argv[1:]
suffix = "/" + os.path.basename(os.path.dirname(alias)) + "/" + os.path.basename(alias)
rows = json.load(sys.stdin)["result"]
print(os.readlink(os.path.dirname(alias)) == target and
      any(row["path"].endswith(suffix) and row["realPath"] == os.path.realpath(checkout)
          and os.path.realpath(row["gitDir"]) == os.path.realpath(gitdir) for row in rows))
' "$gr_retarget_entry" "$gr_root/$gr_lost" "$gr_worker_gitdir" "$gr_retarget_to")"
    rm "$gr_new_alias"
    ln -s "$gr_root" "$gr_new_alias"
  fi
  GO=$(gr_run_retarget perl -e 'alarm shift; exec @ARGV' 15 "$GT" delayed-walk "$gr_alias" "$gr_alias/$gr_lost" "$gr_alias/$gr_replaced" "$gr_main/.git" "$gr_extra_root")
  check "git: lost $gr_loss: fresh reads reconcile both names before the delayed walk publishes" "True|$gr_main_head|True" \
    "$(gr_walk "'|'.join(map(str, [j['freshIndexed'] == [True] * 4, j['freshHead'], j['formerHeadsPresent']]))")"
  check "git: lost $gr_loss: the delayed walk preserves eviction and replacement type under both names" "True|True" \
    "$(gr_walk "'|'.join(map(str, [j['lostIndexed'] == [False, False], j['mainIndexed'] == [True, True]]))")"
  check "git: lost $gr_loss: the non-forced update only keeps the replacement HEAD under both names" \
    "['$gr_main_head', '$gr_main_head']|[None, None]|['$gr_main_head', '$gr_main_head']" \
    "$(gr_walk "'|'.join(str(j[k]) for k in ('updatedHeads', 'lostSavedHeads', 'mainSavedHeads'))")"
  if [ "$gr_loss" = folder ]; then
    check "git: lost folder: the delayed reply and update leave the new alias evicted" "True|False|None" \
      "$(gr_walk "'|'.join(str(j[k]) for k in ('newRootScanned', 'newIndexed', 'newSavedHead'))")"
  elif [ "$gr_loss" = retarget ]; then
    check "git: the delayed reply and update do not index or cache the retargeted alias" "False|None" \
      "$(gr_walk "'|'.join(str(j[k]) for k in ('newIndexed', 'newSavedHead'))")"
  fi
done
check "git: losing a symlink root keeps the live checkout at its resolved name" True "$(gr_walk "j['keptResolved']")"
check "git: the worker retargeted the new alias before publishing the delayed reply" True "$(gr_walk "j['retargeted']")"

GO=$(perl -e 'alarm shift; exec @ARGV' 15 "$GT" replace-gitfile "$gr_root" "$gr_wt" "$gr_other_wt/.git" "$gr_main/.git")
check "git: a fresh read indexes the linked checkout under the replacement repo" "$gr_other" \
  "$(printf '%s' "$GO" | json "__import__('os').path.realpath(j['linkedRepo'])")"
check "git: the next update reads the replacement Git directory" "$gr_linked_head|$gr_linked_head" \
  "$(printf '%s' "$GO" | json "j['linkedFresh']['head']+'|'+j['linkedUpdated']['head']")"
check "git: replacing the gitfile with a main Git directory changes the indexed checkout type" True \
  "$(printf '%s' "$GO" | json "j['mainIndexed']")"
check "git: fresh and updated history use the main checkout type" "$gr_main_head|none|$gr_main_head|none" \
  "$(printf '%s' "$GO" | json "'|'.join(j[k][f] for k in ('mainFresh', 'mainUpdated') for f in ('head', 'merged'))")"

gr_fresh_root="$G/resilience/fresh-roots"
gr_fresh_a="$gr_fresh_root/checkout-a"; gr_fresh_b="$gr_fresh_root/checkout-b"
mkdir -p "$gr_fresh_root"
gq -C "$gr_repo" worktree add -q --detach "$gr_fresh_a" main
gq -C "$gr_other" worktree add -q --detach "$gr_fresh_b" main
for gr_step in freshDirs write; do
  gr_fresh_alias="$G/resilience/fresh-link-$gr_step"
  ln -s "$gr_fresh_a" "$gr_fresh_alias"
  GO=$(perl -e 'alarm shift; exec @ARGV' 15 "$GT" retarget-fresh "$gr_fresh_root" "$gr_fresh_alias" "$gr_fresh_b" "$gr_step")
  check "git: retarget at $gr_step: a fresh read refuses facts for the changed alias" "True|None" \
    "$(gr_walk "'|'.join(str(j[k]) for k in ('retargeted', 'freshHead'))")"
  check "git: retarget at $gr_step: the other checkout keeps its repo and detached HEAD in memory and on disk" \
    "True|$gr_linked_head|$gr_linked_head" "$(gr_walk "'|'.join(str(j[k]) for k in ('sameRepo', 'targetHead', 'savedHead'))")"
  check "git: retarget at $gr_step: memory, disk and the delayed reply discard the old alias" \
    "False|False|False" "$(gr_walk "'|'.join(str(j[k]) for k in ('cachedOldHead', 'savedOldHead', 'oldAliasIndexed'))")"
  check "git: retarget at $gr_step: lookup, a non-forced alias read and its saved HEAD all use the new checkout" \
    "$gr_linked_head|$gr_linked_head|$gr_linked_head" "$(gr_walk "'|'.join(str(j[k]) for k in ('lookedUp', 'aliasUpdated', 'savedAlias'))")"
  gr_only_alias="$G/resilience/only-link-$gr_step"
  ln -s "$gr_fresh_a" "$gr_only_alias"
  GO=$(perl -e 'alarm shift; exec @ARGV' 15 "$GT" retarget-only-alias "$gr_only_alias" "$gr_fresh_b" "$gr_step")
  check "git: retarget at $gr_step: an ordinary lookup recovers and saves HEAD through the only alias" \
    "True|None|False|$gr_linked_head|$gr_linked_head" \
    "$(gr_walk "'|'.join(str(j[k]) for k in ('retargeted', 'freshHead', 'independentIndexed', 'head', 'savedHead'))")"
done

gr_invalid="$G/resilience/common-file"; touch "$gr_invalid"
for gr_common in missing file; do
  gr_invalid_wt="$gr_root/common-$gr_common"
  gq -C "$gr_repo" worktree add -q --detach "$gr_invalid_wt" main
  GO=$(perl -e 'alarm shift; exec @ARGV' 15 "$GT" lost-common-dir "$gr_root" "$gr_invalid_wt" "$G/resilience/common-$gr_common")
  check "git: a fresh read evicts a worktree with a $gr_common common directory target despite its gitfile and HEAD" "True|True|True" \
    "$(gr_walk "'|'.join(str(j[k]) for k in ('evicted', 'gitfilePresent', 'adminHeadPresent'))")"
  check "git: a subsequent walk cannot restore the $gr_common common directory worktree or its cached HEAD" "False|None" \
    "$(gr_walk "'|'.join(str(j[k]) for k in ('indexed', 'savedHead'))")"
done

gq -C "$gr_repo" update-ref -d refs/remotes/origin/main
printf '%s refs/remotes/origin/main' "$gr_head" >"$gr_repo/.git/packed-refs"
GO=$("$GT" fresh "$gr_repo")
check "git: a truncated packed-refs entry leaves the upstream unknown" "True|False" \
  "$(printf '%s' "$GO" | json "str(j['fresh']['upstreamUnknown'])+'|'+str(j['fresh']['upstreamGone'])")"
