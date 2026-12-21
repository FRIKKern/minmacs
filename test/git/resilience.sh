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
gq -C "$gr_repo" update-ref -d refs/remotes/origin/main
printf '%s refs/remotes/origin/main' "$gr_head" >"$gr_repo/.git/packed-refs"
GO=$("$GT" fresh "$gr_repo")
check "git: a truncated packed-refs entry leaves the upstream unknown" "True|False" \
  "$(printf '%s' "$GO" | json "str(j['fresh']['upstreamUnknown'])+'|'+str(j['fresh']['upstreamGone'])")"

echo "-- a failed patch comparison stays retryable"
gr_retry="$G/resilience/retry"; gr_base="$gr_retry/repo"; gr_work="$gr_retry/work"; gr_git="$gr_retry/git"
mkdir -p "$gr_retry"
gq init -q "$gr_base"
gc "$gr_base" base.txt one base
gq -C "$gr_base" worktree add -q -b feature "$gr_work" main
gc "$gr_work" first.txt one first
gc "$gr_work" second.txt two second
gq -C "$gr_base" merge -q --squash feature
gq -C "$gr_base" commit -q -m squash
gc "$gr_base" later.txt later later   # keep the tip trees different, so a squash needs the patch pipeline
GO=$("$GT" fresh "$gr_work")
check "git: the retry fixture is squash merged" squash "$(printf '%s' "$GO" | json "j['fresh']['merged']")"

# Simulate the history and empty patch IDs an old pipeline could leave on disk.
python3 - "$MINMACS_HOME/git.json" "$MINMACS_HOME/git.patchids.json" <<'PYEOF'
import json, sys
from pathlib import Path

history_path, patches_path = map(Path, sys.argv[1:])
histories = json.loads(history_path.read_bytes())
history = next(e['value'] for path, e in histories.items() if path.endswith('/resilience/retry/work'))
history['hfp'] = 'h2|' + history['hfp'].split('|', 1)[1]
history['history']['merged'] = 'none'
history_path.write_text(json.dumps(histories))
patches = json.loads(patches_path.read_bytes())
for patch in patches.values():
    patch.update(fp='', value='')
patches_path.write_text(json.dumps(patches))
PYEOF
cat >"$gr_git" <<'SHEOF'
#!/bin/sh
read -r failed <"$0.fail"
# The subcommand follows --no-pager, after MMGitScanOptions and -C, whatever their number.
case "$failed: $* " in
  "batch:"*" --no-pager diff-tree "*|"whole:"*" --no-pager diff --no-color "*) exit 128 ;;
esac
exec /usr/bin/git "$@"
SHEOF
chmod +x "$gr_git"
for gr_failure in batch whole; do
  printf '%s\n' "$gr_failure" >"$gr_git.fail"
  GO=$(MINMACS_GIT="$gr_git" "$GT" fresh "$gr_work")
  check "git: retry checks history after $gr_failure patch failure" "2|1" \
    "$(printf '%s' "$GO" | json "str(j['fresh']['notInDefault'])+'|'+str(j['stats'].get('historyRuns', 0))")"
  check "git: $gr_failure patch failure leaves the merge result uncached" "None|None" \
    "$(json "next(str(v['value'].get('hfp'))+'|'+str(v['value']['history'].get('merged')) for k,v in j.items() if k.endswith('/resilience/retry/work'))" <"$MINMACS_HOME/git.json")"
done
GO=$("$GT" fresh "$gr_work")
check "git: a successful patch comparison retries with the same history" squash "$(printf '%s' "$GO" | json "j['fresh']['merged']")"
