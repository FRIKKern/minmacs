#!/bin/bash
# Holds a pull request's CI run until fewer than PR_RUN_CAP older pull request runs of the same workflow are running,
# so pull request runs take turns instead of crowding out main, the merge trains (train/*) and the account's shared
# hosted job slots. The queue job in .github/workflows/ci.yml runs it before any macOS shard, on the one self-hosted
# runner labelled mm-admit: the runs waiting behind it wait in GitHub's own queue for that runner, which costs no slot.
#
# Runs on macOS's bash 3.2 and on Linux: only POSIX date, grep and sleep, and gh, whose --jq is built in (no jq needed).
#
#   tools/ci-admit.sh           waits for a slot, then exits 0
#   tools/ci-admit.sh --once    prints who is ahead and exits: 0 when this run may go, 3 when it would wait
#
# The environment the workflow gives it: GH_TOKEN (actions: read), GITHUB_REPOSITORY, GITHUB_RUN_ID. Settings, from
# repository variables:
#   PR_RUN_CAP        how many pull request runs may be active at once (default 1: one run's two gui shards already
#                     fill both of the Air's runners). 0 or "off" lets every run go.
#   PR_RUN_WAIT_MAX   minutes after the run's attempt started (time in GitHub's queue for the runner included) after
#                     which it goes anyway (default 180).
#   PR_RUN_POLL       seconds between looks (default 60: one API call each; with one runner, one run looks at a time).
#   PR_RUN_STALE      hours after which an active run no longer counts (default 6): a run stuck that long is not
#                     really holding a slot, and must not hold the line forever.
#
# Who counts: pull request runs of this workflow that are not completed, started before this one (the attempt's start,
# so a re-run joins the back), are not this repository's train/* branches, and have a macOS shard job ("test <n>")
# that has not ended: queued for a runner or running. That is a run that holds a slot or is about to.
# - Not the run's status: GitHub reports a run as queued whenever any of its jobs waits for a runner, even while others
#   run, so an admitted run whose shards wait for the account's hosted macOS slots reads "queued". Counting only
#   in_progress runs let the next run in behind it, and two PR runs, up to 4 shards, ran at once under PR_RUN_CAP=1
#   (Dec 12-13: runs 49093485421 and 49093515697, 49056640283 and 49056657709, 49097165174 and 49098687611).
# - An older run still queued for the mm-admit runner has no shard job yet (its shards wait for its queue job), so it
#   does not count: counting it would let this run hold the one runner while that run waits for it.
# - A run with no shard left to run (all ended, or none picked) holds no slot and does not count.
# One more API call per such run each look; with one mm-admit runner, one run looks at a time.
# A newer push to the same pull request cancels its waiting run, as before.
#
# It never fails a run: when the API errors it looks again later, and after PR_RUN_WAIT_MAX it lets the run go with a
# warning. A run is held, never dropped, so every required check still reports.
set -u

once=0
[ "${1:-}" = --once ] && once=1

cap=${PR_RUN_CAP:-}; [ -n "$cap" ] || cap=1
wait_max=${PR_RUN_WAIT_MAX:-}; [ -n "$wait_max" ] || wait_max=180
poll=${PR_RUN_POLL:-}; [ -n "$poll" ] || poll=60
stale=${PR_RUN_STALE:-}; [ -n "$stale" ] || stale=6
repo=${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is not set}
me=${GITHUB_RUN_ID:?GITHUB_RUN_ID is not set}

# A setting with a leading zero is still decimal: $(( )) reads 08 as a bad octal number and leaves the deadline unset,
# and the cap 00 is 0.
case "$cap" in *[!0-9]*) ;; *) cap=$((10#$cap)) ;; esac
case "$cap" in
  off|0) echo "ci-admit: PR_RUN_CAP is $cap, no cap"; exit 0 ;;
  *[!0-9]*) echo "::warning::ci-admit: PR_RUN_CAP '$cap' is not a number; using 1"; cap=1 ;;
esac
case "$wait_max$poll$stale" in *[!0-9]*) echo "::warning::ci-admit: a setting is not a whole number; using defaults"
  wait_max=180 poll=60 stale=6 ;; esac
wait_max=$((10#$wait_max)) poll=$((10#$poll)) stale=$((10#$stale))

# This run's workflow and its attempt's start, also in epoch seconds (jq parses it, not date: date -d is GNU only and
# date -j BSD only). Without them there is nothing to compare, so the run goes.
if ! mine=$(gh api "repos/$repo/actions/runs/$me" \
    --jq '"\(.workflow_id) \(.run_started_at) \(.run_started_at | fromdateiso8601)"' 2>&1); then
  echo "::warning::ci-admit: could not read this run ($mine); not waiting"
  exit 0
fi
workflow=${mine%% *} rest=${mine#* }
started=${rest%% *} since=${rest#* }
case "$workflow$since" in ''|*[!0-9]*)
  echo "::warning::ci-admit: could not read this run ($mine); not waiting"; exit 0 ;;
esac
deadline=$((since + wait_max * 60))

# ahead: one line per active pull request run that started before this one, is not a train and has a shard job not
# yet ended. The newest 100 pull request runs are enough: an active run older than those is stale by any measure.
# Fails when any API call fails.
ahead() {
  candidates=$(gh api "repos/$repo/actions/workflows/$workflow/runs?event=pull_request&per_page=100" --jq "
    (now - $stale * 3600 | todate) as \$cutoff
    | .workflow_runs[]
    | select(.id != $me)
    | select(.status != \"completed\")
    | select((.head_repository.full_name == \"$repo\" and (.head_branch | startswith(\"train/\"))) | not)
    | select(.run_started_at > \$cutoff)
    | select(.run_started_at < \"$started\" or (.run_started_at == \"$started\" and .id < $me))
    | \"\(.id) \(.run_started_at) \(.status) \(.head_branch)\"") || return 1
  printf '%s\n' "$candidates" | while read -r id info; do
    case "$id" in ''|*[!0-9]*) continue ;; esac
    shards=$(gh api "repos/$repo/actions/runs/$id/jobs?filter=latest&per_page=100" --jq '
      [.jobs[] | select((.name | startswith("test ")) and .status != "completed")] | length') || exit 1
    case "$shards" in ''|*[!0-9]*) exit 1 ;; esac
    if [ "$shards" -gt 0 ]; then echo "$id $info, $shards shard job(s) queued or running"; fi   # guard:shards
  done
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
    echo "::warning::ci-admit: $wait_max minutes since this run started and no pull request CI slot; it goes anyway"
    exit 0
  fi
  sleep "$poll"
done
