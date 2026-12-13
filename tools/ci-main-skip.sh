#!/bin/bash
# Decides whether a push to main may skip CI's macOS shards: only when main's tree is, hash for hash, the tree of the
# merge train head whose CI run passed the full suite. The plan job in .github/workflows/ci.yml runs it on a push, after
# tools/ci-plan.py, and the test job skips the shards when it writes main_skip=true. The gate job then passes on that
# skip, on a push only.
#
# A train (train/* in this repository, built by mm-train.sh) reaches main only through merge-gate, which is green only
# when the full suite, shards 1 to 5, passed on a merge commit whose tree is the train head's own. When the push's
# commit is that pull request's merge and has that same tree, a second full suite tests the same files again.
#
# It writes main_skip=true only when every one of these holds; anything else, and any error, writes main_skip=false
# and the shards run:
#   - the event is a push to refs/heads/main, and the checkout is the pushed commit;
#   - GitHub names exactly one pull request that this commit merged: merged, into main, from this repository's
#     train/* branch, with this commit as its merge commit;
#   - the train head's tree, read from GitHub, is main's tree;
#   - the newest run of this same workflow file on the train head (a pull_request run of that branch) completed
#     with success, and its merge-gate job succeeded. A run still going is looked at again a few times, then it
#     counts as not green.
# It always exits 0: a failure here must never fail the plan. The workflow step also has continue-on-error, and an
# unset output counts as false.
#
# Environment: GITHUB_EVENT_NAME, GITHUB_REF, GITHUB_SHA, GITHUB_REPOSITORY, GITHUB_WORKFLOW_REF, GITHUB_OUTPUT (when
# unset, it only prints), GH_TOKEN (actions: read, pull-requests: read, contents: read). Needs gh, jq and git; runs on
# ubuntu-latest and on macOS's bash 3.2.
# For tests: CI_MAIN_SKIP_GH (the gh to call, default gh), CI_MAIN_SKIP_TRIES (looks at a run still going, default
# 4) and CI_MAIN_SKIP_PAUSE (seconds between them, default 20). test/lib/ci-plan-cases.py runs it with a fake gh.
#
# Each check that can let the shards run ends in a "# guard:" comment, so a test can remove it and see a case fail.
set -u

gh_bin=${CI_MAIN_SKIP_GH:-gh}
tries=${CI_MAIN_SKIP_TRIES:-4}
pause=${CI_MAIN_SKIP_PAUSE:-20}
case "$tries$pause" in ''|*[!0-9]*) tries=4 pause=20 ;; esac

decide() {
  echo "ci-main-skip: $1"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    echo "main_skip=$2" >>"$GITHUB_OUTPUT" || echo "::warning::ci-main-skip: cannot write GITHUB_OUTPUT"
  fi
  exit 0
}
# run_all <why>: the shards run.
run_all() { decide "the shards run: $1" false; }
api() { "$gh_bin" api "$1" 2>/dev/null; }
# is_sha <text>: 40 lowercase hex digits, as git and GitHub write a commit or tree id.
is_sha() {
  case "$1" in ????????????????????????????????????????) ;; *) return 1 ;; esac
  case "$1" in *[!0-9a-f]*) return 1 ;; esac
}

command -v jq >/dev/null 2>&1 || run_all "no jq"
[ "${GITHUB_EVENT_NAME:-}" = push ] || run_all "not a push (${GITHUB_EVENT_NAME:-no event})"            # guard:event
[ "${GITHUB_REF:-}" = refs/heads/main ] || run_all "not a push to main (${GITHUB_REF:-no ref})"         # guard:ref
repo=${GITHUB_REPOSITORY:-}
[ -n "$repo" ] || run_all "GITHUB_REPOSITORY is not set"
sha=${GITHUB_SHA:-}
is_sha "$sha" || run_all "GITHUB_SHA is not a commit id"
workflow=${GITHUB_WORKFLOW_REF:-}
workflow=${workflow#*/.github/workflows/} workflow=${workflow%%@*}
case "$workflow" in ''|*/*) run_all "cannot tell this workflow's file from GITHUB_WORKFLOW_REF" ;; esac

# main's tree, from the checkout, which must be the pushed commit.
head_now=$(git rev-parse --verify --quiet HEAD 2>/dev/null)
[ "$head_now" = "$sha" ] || run_all "the checkout is not $sha"                                         # guard:checkout
main_tree=$(git rev-parse --verify --quiet "$sha^{tree}" 2>/dev/null)
is_sha "$main_tree" || run_all "cannot read the tree of $sha"

# The train pull request this commit merged.
prs=$(api "repos/$repo/commits/$sha/pulls") || run_all "cannot list the pull requests of $sha"
train=$(printf '%s' "$prs" | jq -r --arg sha "$sha" --arg repo "$repo" '
  [.[] | select(.merged_at != null and .merge_commit_sha == $sha and .base.ref == "main")
       | select(.head.repo.full_name == $repo)                                                          # guard:own-repo
       | select(.head.ref | startswith("train/"))                                                       # guard:train
  ] | if length == 1 then "\(.[0].number) \(.[0].head.sha) \(.[0].head.ref)" else empty end' 2>/dev/null)
[ -n "$train" ] || run_all "$sha is not the merge of exactly one train/* pull request of $repo into main"
number=${train%% *} rest=${train#* }
head=${rest%% *} ref=${rest#* }
is_sha "$head" || run_all "the train's head is not a commit id"

# The train head's tree, from GitHub: the tree its run tested, when merge-gate passed.
head_tree=$(api "repos/$repo/git/commits/$head" | jq -r '.tree.sha' 2>/dev/null)
is_sha "$head_tree" || run_all "cannot read the tree of the train head $head"
[ "$head_tree" = "$main_tree" ] || run_all "main's tree $main_tree is not the train head's $head_tree"   # guard:tree

# The newest run of this workflow on the train head.
n=0
while :; do
  n=$((n + 1))
  runs=$(api "repos/$repo/actions/workflows/$workflow/runs?head_sha=$head&event=pull_request&per_page=100") ||
    run_all "cannot list the runs of $workflow on $head"
  newest=$(printf '%s' "$runs" | jq -r --arg head "$head" --arg ref "$ref" --arg repo "$repo" '
    [.workflow_runs[] | select(.head_sha == $head)
       | select(.head_branch == $ref)                                                                 # guard:run-branch
       | select(.head_repository.full_name == $repo)                                                    # guard:run-repo
    ] | max_by(.id) // empty | "\(.id) \(.status) \(.conclusion)"' 2>/dev/null)
  [ -n "$newest" ] || run_all "no $workflow run of $ref at $head"
  run_id=${newest%% *} rest=${newest#* }
  status=${rest%% *} conclusion=${rest#* }
  [ "$status" = completed ] && break
  [ "$n" -lt "$tries" ] || run_all "the train's run $run_id is still $status"
  sleep "$pause"
done
case "$run_id" in ''|*[!0-9]*) run_all "the train's run id is not a number" ;; esac
[ "$conclusion" = success ] || run_all "the train's run $run_id ended $conclusion, not success"         # guard:green
jobs=$(api "repos/$repo/actions/runs/$run_id/jobs?filter=latest&per_page=100") ||
  run_all "cannot list the jobs of run $run_id"
merge_gate=$(printf '%s' "$jobs" | jq -r '
  [.jobs[] | select(.name == "merge-gate")] | if length == 1 then .[0].conclusion else "missing" end' 2>/dev/null)
[ "$merge_gate" = success ] || run_all "merge-gate in run $run_id is ${merge_gate:-unreadable}"       # guard:merge-gate

decide "the shards are skipped: $sha merged train #$number ($ref at $head), whose run $run_id passed merge-gate;"\
" both have tree $main_tree" true
