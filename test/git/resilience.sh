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
