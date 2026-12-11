#!/bin/bash
# Holds a pull request's CI run until fewer than PR_RUN_CAP older pull request runs of the same workflow are still
# running or queued, so pull request runs take turns instead of crowding out main, the merge trains (train/*) and the
# account's five hosted macOS slots. The queue job in .github/workflows/ci.yml runs it before any macOS shard.
#
#   tools/ci-admit.sh           waits for a slot, then exits 0
#   tools/ci-admit.sh --once    prints who is ahead and exits: 0 when this run may go, 3 when it would wait
#
# The environment the workflow gives it: GH_TOKEN (actions: read), GITHUB_REPOSITORY, GITHUB_RUN_ID. Settings, from
# repository variables:
#   PR_RUN_CAP        how many pull request runs may be active at once (default 1: one run's two gui shards already
#                     fill both of the Air's runners). 0 or "off" lets every run go.
#   PR_RUN_WAIT_MAX   minutes to wait before going anyway (default 180).
#   PR_RUN_POLL       seconds between looks (default 120: one API call each, so 20 waiting runs use 600 of the
#                     token's 1,000 requests an hour).
#   PR_RUN_STALE      hours after which an active run no longer counts (default 6): a run stuck that long is not
#                     really holding a slot, and must not hold the line forever.
#
# Who counts: pull request runs of this workflow that are queued, pending or in progress, started before this one
# (the attempt's start, so a re-run joins the back), except this repository's train/* branches. The oldest PR_RUN_CAP
# active runs go; everyone else waits. A newer push to the same pull request cancels its waiting run, as before.
#
# It never fails a run: when the API errors it looks again later, and after PR_RUN_WAIT_MAX it lets the run go with a
# warning. A run is held, never dropped, so every required check still reports.
set -u

once=0
[ "${1:-}" = --once ] && once=1

cap=${PR_RUN_CAP:-}; [ -n "$cap" ] || cap=1
wait_max=${PR_RUN_WAIT_MAX:-}; [ -n "$wait_max" ] || wait_max=180
poll=${PR_RUN_POLL:-}; [ -n "$poll" ] || poll=120
stale=${PR_RUN_STALE:-}; [ -n "$stale" ] || stale=6
repo=${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is not set}
me=${GITHUB_RUN_ID:?GITHUB_RUN_ID is not set}

case "$cap" in
  off|0) echo "ci-admit: PR_RUN_CAP is $cap, no cap"; exit 0 ;;
  *[!0-9]*) echo "::warning::ci-admit: PR_RUN_CAP '$cap' is not a number; using 1"; cap=1 ;;
esac
case "$wait_max$poll$stale" in *[!0-9]*) echo "::warning::ci-admit: a setting is not a whole number; using defaults"
  wait_max=180 poll=120 stale=6 ;; esac

deadline=$(( $(date +%s) + wait_max * 60 ))

# This run's workflow and its attempt's start. Without them there is nothing to compare, so the run goes.
if ! mine=$(gh api "repos/$repo/actions/runs/$me" --jq '"\(.workflow_id) \(.run_started_at)"' 2>&1); then
  echo "::warning::ci-admit: could not read this run ($mine); not waiting"
  exit 0
fi
workflow=${mine%% *} started=${mine#* }

# ahead: one line per active pull request run that started before this one and is not a train. The newest 100 pull
# request runs are enough: an active run older than those is stale by any measure.
ahead() {
  gh api "repos/$repo/actions/workflows/$workflow/runs?event=pull_request&per_page=100" --jq "
    (now - $stale * 3600 | todate) as \$cutoff
    | .workflow_runs[]
    | select(.id != $me)
    | select(.status == \"queued\" or .status == \"in_progress\" or .status == \"pending\" or .status == \"requested\")
    | select((.head_repository.full_name == \"$repo\" and (.head_branch | startswith(\"train/\"))) | not)
    | select(.run_started_at > \$cutoff)
    | select(.run_started_at < \"$started\" or (.run_started_at == \"$started\" and .id < $me))
    | \"\(.id) \(.run_started_at) \(.status) \(.head_branch)\""
}

while :; do
  if list=$(ahead 2>&1); then
    n=$(printf '%s' "$list" | grep -c . || true)
    if [ "$n" -lt "$cap" ]; then
      echo "ci-admit: $n older pull request run(s) active, cap $cap: this run goes"
      [ -n "$list" ] && printf '%s\n' "$list"
      exit 0
    fi
    echo "ci-admit: $n older pull request run(s) active, cap $cap: waiting. Ahead (id, started, status, branch):"
    printf '%s\n' "$list"
    [ "$once" = 1 ] && exit 3
  else
    echo "ci-admit: could not list runs: $list"
    [ "$once" = 1 ] && exit 0
  fi
  if [ "$(date +%s)" -ge "$deadline" ]; then
    echo "::warning::ci-admit: waited $wait_max minutes for a pull request CI slot; this run goes anyway"
    exit 0
  fi
  sleep "$poll"
done
