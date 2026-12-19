"""Fixture cases for tools/ci-plan.py and for ci.yml's queue, test, gate and merge-gate jobs, run by test/harness.sh.

  python3 -I test/lib/ci-plan-cases.py <repository root> <empty work folder>

Prints one line per case, "name<TAB>want<TAB>got", which harness.sh hands to check. Exits 0 when every case ran (a
case that ran and got the wrong answer still exits 0: check reports it), and non-zero when a case could not run.

- The plan: the real tools/ci-plan.py on small git repositories made here, each with GitHub's pull request merge commit
  (first parent the base, second the head) and an event file: an ordinary pull request with and without the macos
  label, a train, a fork, a push and a run by hand, a deletion and a rename, a base that moved, a train behind main,
  a checkout without the merge commit's parents (fetch depth 1), a checkout that is not the merge commit, a broken
  event, and a section in no shard.
- The gate and merge-gate steps: their scripts, read from ci.yml, with each result a job can have (cancelled
  included).
- tools/ci-main-skip.sh, which lets a push to main skip the shards: on fixture repositories with a train's merge
  commit, against a fake gh that serves GitHub's answers from files (or fails, as an API error does). Skips only when
  main's tree is the passed train head's; every other case, and every error, runs the shards.
- tools/ci-admit.sh --once against a fake gh that serves GitHub's answers from files and applies --jq with jq: which
  older pull request runs hold this one back.
- Who gets merge-gate and a self-hosted runner: the job name, the queue job's if and the test job's runs-on, read from
  ci.yml and worked out here for each kind of event by a small evaluator of GitHub's expression language (literals,
  contexts, ! == != && || and parentheses, startsWith, contains, fromJSON; strings compare ignoring case, as GitHub's do).
Standard library only; runs on macOS's /usr/bin/python3 (3.9).
"""

import json
import os
import re
import shutil
import subprocess
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(sys.argv[1]).resolve()
WORK = Path(sys.argv[2]).resolve()
PLAN = ROOT / "tools" / "ci-plan.py"
MAIN_SKIP = ROOT / "tools" / "ci-main-skip.sh"
CI = (ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
REPO = "FRIKKern/minmacs"
FORK = "someone/minmacs"
# A run inside GitHub Actions has its own GITHUB_* (GITHUB_OUTPUT, GITHUB_EVENT_PATH, ...): the plan and the steps
# here must see only what each case sets, or they write to the runner's own output and a case without one passes.
BASE_ENV = {k: v for k, v in os.environ.items() if not k.startswith("GITHUB_")}
GIT_ENV = dict(BASE_ENV, GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, HOME=str(WORK),
               GIT_AUTHOR_NAME="ci-plan cases", GIT_AUTHOR_EMAIL="cases@invalid",
               GIT_COMMITTER_NAME="ci-plan cases", GIT_COMMITTER_EMAIL="cases@invalid", LC_ALL="C")


def emit(name, want, got):
    print(f"{name}\t{want}\t{got}")


# --- the plan on fixture repositories

def git(cwd, *args):
    return subprocess.run(["git", "-c", "init.defaultBranch=main", *args], cwd=cwd, env=GIT_ENV, check=True,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout.decode().strip()


def write(repo, path, text="x\n"):
    p = repo / path
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text)


def commit(repo, message, changes=(), removes=(), moves=()):
    for path in removes:
        git(repo, "rm", "-q", path)
    for old, new in moves:
        (repo / new).parent.mkdir(parents=True, exist_ok=True)
        git(repo, "mv", old, new)
    for path, text in changes:
        write(repo, path, text)
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "--allow-empty", "-m", message)
    return git(repo, "rev-parse", "HEAD")


SECTIONS = sorted(p.name for p in (ROOT / "test").glob("*.sh"))
FILES = ("Sources/Core/Know/MMGit.m", "Sources/Core/Review/MMReview.m", "Sources/Core/Graph/MMGraph.m",
         "Sources/Core/Runtime/MMWorker.m", "Sources/UI/MMView.m", "docs/README.md", "test/git/fixture.txt")
counter = [0]


def fixture(head_changes=None, base_moves=None, train_merges_base=False, mutate_tree=None):
    """A repository with main at B; a head commit H off B (head_changes: a commit() keyword dict); main moved on to B2
    when base_moves is given; and GitHub's merge commit M (parents B2 or B, then H) checked out. With
    train_merges_base the head first merges main, as an up-to-date train does. Returns (repo, head sha, merge sha)."""
    counter[0] += 1
    repo = WORK / f"repo{counter[0]}"
    repo.mkdir()
    git(repo, "init", "-q")
    for name in SECTIONS:
        write(repo, f"test/{name}", "")
    for path in FILES:
        write(repo, path)
    if mutate_tree:
        mutate_tree(repo)
    base = commit(repo, "B")
    git(repo, "checkout", "-q", "-b", "topic")
    commit(repo, "H", **(head_changes or {}))
    git(repo, "checkout", "-q", "main")
    if base_moves:
        commit(repo, "B2", **base_moves)
    if train_merges_base:
        git(repo, "checkout", "-q", "topic")
        git(repo, "merge", "-q", "--no-ff", "--no-edit", "main")
        git(repo, "checkout", "-q", "main")
    head = git(repo, "rev-parse", "topic")
    git(repo, "checkout", "-q", "--detach", "main")
    git(repo, "merge", "-q", "--no-ff", "--no-edit", "-m", "Merge into main", head)
    merge = git(repo, "rev-parse", "HEAD")
    git(repo, "branch", "-q", "merge-ref", merge)
    return repo, head, merge


def shallow(repo, depth):
    """A clone of the merge commit as actions/checkout makes it: fetch-depth commits deep."""
    counter[0] += 1
    clone = WORK / f"clone{counter[0]}"
    git(WORK, "clone", "-q", f"--depth={depth}", "--branch", "merge-ref", repo.as_uri(), str(clone))
    return clone


def pr_event(head, ref="feature/x", head_repo=REPO, base_ref="main", labels=("macos",)):
    """A pull request event. labels: the pull request's label names (the macos label by default, so the cases about
    paths see the review shards; the cases about the label pass their own)."""
    return {"pull_request": {"head": {"sha": head, "ref": ref, "repo": None if head_repo is None else
                                      {"full_name": head_repo}},
                             "base": {"ref": base_ref, "sha": "0" * 40},
                             "labels": [{"name": name, "color": "ededed"} for name in labels]}}


def plan(cwd, event_name, event=None, raw_event=None, output=True):
    counter[0] += 1
    ev = WORK / f"event{counter[0]}.json"
    ev.write_text(raw_event if raw_event is not None else json.dumps(event or {}))
    out = WORK / f"output{counter[0]}"
    env = dict(GIT_ENV, GITHUB_EVENT_NAME=event_name, GITHUB_EVENT_PATH=str(ev), GITHUB_REPOSITORY=REPO)
    if output:
        env["GITHUB_OUTPUT"] = str(out)
    p = subprocess.run([sys.executable, "-I", str(PLAN)], cwd=cwd, env=env, stdout=subprocess.PIPE,
                       stderr=subprocess.PIPE)
    values = {}
    if out.exists():
        for line in out.read_text().splitlines():
            key, _, value = line.partition("=")
            values[key] = value
    return p.returncode, values, p.stdout.decode() + p.stderr.decode()


def summary(result):
    rc, out, _ = result
    if rc:
        return f"exit {rc}"
    return f"{out.get('suite')} {out.get('shards')} {out.get('head_tested')}"


def shard5(result):
    jobs = json.loads(result[1].get("matrix", '{"include":[]}'))["include"]
    five = [job for job in jobs if job["shard"] == 5]
    return "bench" if five and "bench" in five[0]["sections"].split() else "no bench"


def plan_cases():
    repo, head, _ = fixture()
    full = plan(repo, "push", {})
    emit("a push to main runs the full suite", "full 1 2 3 4 5 true", summary(full))
    emit("on a push shard 5 runs the bench", "bench", shard5(full))
    jobs = json.loads(full[1]["matrix"])["include"]
    emit("on a push shards 1 and 4 are gui, and 1 renders", "1:gui,render 2:- 3:- 4:gui 5:-",
         " ".join(f"{j['shard']}:" + (",".join(k for k in ("gui", "render") if j[k]) or "-") for j in jobs))
    emit("a run by hand runs the full suite", "full 1 2 3 4 5 true", summary(plan(repo, "workflow_dispatch", {})))

    cases = (
        ("an ordinary pull request changing a doc runs shard 5 alone", {"changes": [("docs/README.md", "y\n")]},
         "review 5"),
        ("one changing git facts runs 2, 3 and 5", {"changes": [("Sources/Core/Know/MMGit.m", "y\n")]},
         "review 2 3 5"),
        ("one changing Review runs 3 and 5", {"changes": [("Sources/Core/Review/MMReview.m", "y\n")]}, "review 3 5"),
        ("a path with no rule runs 2, 3 and 5", {"changes": [("Sources/Core/Runtime/MMWorker.m", "y\n")]},
         "review 2 3 5"),
        ("a new path with no rule runs 2, 3 and 5", {"changes": [("Sources/Brand/New.m", "y\n")]}, "review 2 3 5"),
        ("a deleted file still picks its shard", {"removes": ["Sources/Core/Graph/MMGraph.m"]}, "review 2 5"),
        ("a rename picks the shards of both of its sides",
         {"moves": [("Sources/Core/Review/MMReview.m", "Sources/UI/MMReview.m")]}, "review 3 5"),
        ("a section's own test files pick its shard, a gui section's none",
         {"changes": [("test/git/fixture.txt", "y\n"), ("test/window.sh", "# y\n")]}, "review 2 5"),
        ("a change to ci.yml runs 2, 3 and 5", {"changes": [(".github/workflows/ci.yml", "y\n")]}, "review 2 3 5"),
        ("a change to the plan itself runs 2, 3 and 5", {"changes": [("tools/ci-plan.py", "y\n")]}, "review 2 3 5"),
    )
    for name, change, want in cases:
        repo, head, _ = fixture(head_changes=change)
        result = plan(repo, "pull_request", pr_event(head))
        emit(name, want + " true", summary(result))
    emit("an ordinary pull request's shard 5 runs no bench", "no bench", shard5(result))

    # The macos label: without it an ordinary pull request runs no macOS shard; a train and a push run them all.
    repo, head, _ = fixture(head_changes={"changes": [("Sources/Core/Know/MMGit.m", "y\n")]})
    result = plan(repo, "pull_request", pr_event(head, labels=()))
    emit("an ordinary pull request without the macos label runs no shard", "none  true", summary(result))
    emit("and its matrix is empty", '{"include":[]}', result[1].get("matrix"))
    emit("and says how to run them", "yes", "yes" if "add the label, then push" in result[2] else "no")
    emit("with other labels but not macos it runs no shard", "none  true",
         summary(plan(repo, "pull_request", pr_event(head, labels=("ready", "performance")))))
    emit("a label named like it (macos-later) is not it", "none  true",
         summary(plan(repo, "pull_request", pr_event(head, labels=("macos-later", "not-macos")))))
    emit("with the macos label it runs its review shards", "review 2 3 5 true",
         summary(plan(repo, "pull_request", pr_event(head, labels=("ready", "macos")))))
    emit("the label's case does not matter, as on GitHub", "review 2 3 5 true",
         summary(plan(repo, "pull_request", pr_event(head, labels=("MacOS",)))))
    event = pr_event(head)
    del event["pull_request"]["labels"]
    emit("an event with no labels field runs no shard", "none  true", summary(plan(repo, "pull_request", event)))
    event = pr_event(head)
    event["pull_request"]["labels"] = [None, "macos", {"name": None}]
    emit("odd label entries are not the label", "none  true", summary(plan(repo, "pull_request", event)))

    repo, head, _ = fixture(head_changes={"changes": [("docs/README.md", "y\n")]},
                            base_moves={"changes": [("Sources/Core/Review/MMReview.m", "main\n")]})
    emit("what main changed since the branch point is not the pull request's", "review 5 false",
         summary(plan(repo, "pull_request", pr_event(head))))
    emit("with depth 2, as the plan job fetches, the paths are read", "review 5 false",
         summary(plan(shallow(repo, 2), "pull_request", pr_event(head))))
    result = plan(shallow(repo, 1), "pull_request", pr_event(head))
    emit("without the merge commit's parents (depth 1) it runs every review shard", "review 2 3 5 false",
         summary(result))
    emit("and says why", "yes", "yes" if "::warning::ci-plan: " in result[2] else "no")
    git(repo, "checkout", "-q", "--detach", head)
    emit("a checkout that is not the merge commit runs every review shard", "review 2 3 5 false",
         summary(plan(repo, "pull_request", pr_event(head))))

    # Trains, forks and the head's repository.
    repo, head, _ = fixture(head_changes={"changes": [("docs/README.md", "y\n")]},
                            base_moves={"changes": [("Sources/UI/MMView.m", "main\n")]}, train_merges_base=True)
    emit("this repository's train holding main's newest commit runs the full suite on its own head",
         "full 1 2 3 4 5 true", summary(plan(repo, "pull_request", pr_event(head, "train/7"))))
    emit("a train runs the full suite without the macos label too", "full 1 2 3 4 5 true",
         summary(plan(repo, "pull_request", pr_event(head, "train/7", labels=()))))
    emit("a fork's train/ branch without the label runs no shard", "none  true",
         summary(plan(repo, "pull_request", pr_event(head, "train/7", FORK, labels=()))))
    emit("so does a train to dev-integration", "full 1 2 3 4 5 true",
         summary(plan(repo, "pull_request", pr_event(head, "train/7", base_ref="dev-integration"))))
    emit("a fork's train/ branch is an ordinary pull request", "review 5 true",
         summary(plan(repo, "pull_request", pr_event(head, "train/7", FORK))))
    emit("a deleted fork's head repository is no train", "review 5 true",
         summary(plan(repo, "pull_request", pr_event(head, "train/7", None))))
    emit("a branch with train/ further in is no train", "review 5 true",
         summary(plan(repo, "pull_request", pr_event(head, "x/train/7"))))
    repo, head, _ = fixture(head_changes={"changes": [("docs/README.md", "y\n")]},
                            base_moves={"changes": [("Sources/UI/MMView.m", "main\n")]})
    emit("a train behind main still runs the full suite, but its own head was not tested", "full 1 2 3 4 5 false",
         summary(plan(repo, "pull_request", pr_event(head, "train/8", labels=()))))

    # Errors stop the plan, so gate and merge-gate go red.
    repo, head, _ = fixture(mutate_tree=lambda r: write(r, "test/newsection.sh", ""))
    result = plan(repo, "push", {})
    emit("a section of test/ in no shard stops the plan", "exit 1 no output",
         f"exit {result[0]} " + ("output" if result[1] else "no output"))
    emit("and names it", "yes", "yes" if "In no shard: ['newsection']" in result[2] else "no")
    # test.sh runs ls test/*.sh, which skips dotfiles: an AppleDouble ._know.sh or an editor's .#git.sh is no section.
    repo, head, _ = fixture(mutate_tree=lambda r: (write(r, "test/._know.sh", ""), write(r, "test/.#git.sh", "")))
    emit("a dotfile in test/ such as ._know.sh is no section and does not stop the plan", "full 1 2 3 4 5 true",
         summary(plan(repo, "push", {})))
    repo, head, _ = fixture(mutate_tree=lambda r: (r / "test" / "git.sh").unlink())
    result = plan(repo, "push", {})
    emit("a shard's section with no test/<section>.sh stops the plan", "exit 1 yes",
         f"exit {result[0]} " + ("yes" if "no test/<section>.sh: ['git']" in result[2] else "no"))
    repo, head, _ = fixture()
    emit("a broken event file stops the plan", "exit 1", summary(plan(repo, "pull_request", raw_event="{")))
    emit("an event with no pull request stops the plan", "exit 1", summary(plan(repo, "pull_request", {})))
    emit("an event the plan does not know stops it", "exit 1",
         summary(plan(repo, "pull_request_target", pr_event(head))))
    emit("no GITHUB_OUTPUT stops the plan", "exit 1", summary(plan(repo, "push", {}, output=False)))
    p = subprocess.run([sys.executable, "-I", str(PLAN), "--check-coverage"], cwd=ROOT, stdout=subprocess.PIPE,
                       stderr=subprocess.PIPE)
    emit("this tree's sections are each in one shard", 0, p.returncode)


# --- tools/ci-main-skip.sh: a push to main that merged a train

# The fake gh: "gh api <path>" prints the file named after the path, and fails, as an API error does, when there is
# none. A file holding only "!fail" fails too.
FAKE_GH = """#!/bin/sh
[ "$1" = api ] || exit 2
f="$FAKE_GH_DIR/$(printf '%s' "$2" | tr -c 'A-Za-z0-9._-' '_')"
[ -f "$f" ] || { echo "fake gh: no answer for $2" >&2; exit 1; }
[ "$(cat "$f")" = "!fail" ] && { echo "fake gh: HTTP 502 for $2" >&2; exit 1; }
cat "$f"
"""


# --- tools/ci-admit.sh: which older pull request runs hold this one back

ADMIT = ROOT / "tools" / "ci-admit.sh"
# The fake gh for ci-admit.sh: "gh api <path> [--jq <filter>]" prints the file named after the path, through jq -r
# when a filter is given (gh's --jq prints strings raw), and fails, as an API error does, when there is none.
FAKE_GH_JQ = """#!/bin/sh
[ "$1" = api ] || exit 2
f="$FAKE_GH_DIR/$(printf '%s' "$2" | tr -c 'A-Za-z0-9._-' '_')"
[ -f "$f" ] || { echo "fake gh: no answer for $2" >&2; exit 1; }
if [ "${3:-}" = --jq ]; then jq -r "$4" "$f"; else cat "$f"; fi
"""
ME = 5000


def fake_key(path):
    return re.sub(r"[^A-Za-z0-9._-]", "_", path)


def main_skip(cwd, sha, answers, env=None):
    """Runs tools/ci-main-skip.sh in cwd for a push of sha, with GitHub's answers ({api path: JSON or None for an
    error}). Returns (exit status, main_skip output or "unset", what it printed)."""
    counter[0] += 1
    d = WORK / f"gh{counter[0]}"
    d.mkdir()
    gh = d / "gh"
    gh.write_text(FAKE_GH)
    gh.chmod(0o755)
    for path, answer in answers.items():
        (d / fake_key(path)).write_text("!fail" if answer is None else
                                        answer if isinstance(answer, str) else json.dumps(answer))
    out = WORK / f"skip-output{counter[0]}"
    e = dict(GIT_ENV, GITHUB_EVENT_NAME="push", GITHUB_REF="refs/heads/main", GITHUB_SHA=sha, GITHUB_REPOSITORY=REPO,
             GITHUB_WORKFLOW_REF=f"{REPO}/.github/workflows/ci.yml@refs/heads/main", GITHUB_OUTPUT=str(out),
             CI_MAIN_SKIP_GH=str(gh), FAKE_GH_DIR=str(d), CI_MAIN_SKIP_TRIES="2", CI_MAIN_SKIP_PAUSE="0")
    e.update(env or {})
    e = {k: v for k, v in e.items() if v is not None}
    p = subprocess.run(["bash", str(MAIN_SKIP)], cwd=cwd, env=e, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    got = "unset"
    if out.exists():
        for line in out.read_text().splitlines():
            if line.startswith("main_skip="):
                got = line.partition("=")[2]
    return p.returncode, got, p.stdout.decode() + p.stderr.decode()


def train_answers(repo, merge, head, ref="train/12", head_repo=REPO, merge_commit=None, run_status="completed",
                  conclusion="success", merge_gate="success", older=None, run_repo=None, run_ref=None):
    """GitHub's answers for a push of merge, the merge of train head on ref: the pull request, the head's commit (with
    its real tree, from the fixture), the workflow's runs on the head and the newest run's jobs."""
    tree = git(repo, "rev-parse", head + "^{tree}")
    runs = [{"id": 900, "head_sha": head, "head_branch": run_ref or ref,
             "head_repository": {"full_name": run_repo or head_repo},
             "status": run_status, "conclusion": conclusion if run_status == "completed" else None}]
    if older:
        runs.append(dict(runs[0], id=800, status="completed", conclusion=older))
    jobs = [{"name": "plan", "conclusion": "success"}, {"name": "gate", "conclusion": "success"}]
    if merge_gate:
        jobs.append({"name": "merge-gate", "conclusion": merge_gate})
    return {
        f"repos/{REPO}/commits/{merge}/pulls": [
            {"number": 404, "merged_at": "2026-12-13T09:00:53Z", "merge_commit_sha": merge_commit or merge,
             "base": {"ref": "main"}, "head": {"sha": head, "ref": ref, "repo": {"full_name": head_repo}}}],
        f"repos/{REPO}/git/commits/{head}": {"sha": head, "tree": {"sha": tree}},
        f"repos/{REPO}/actions/workflows/ci.yml/runs?head_sha={head}&event=pull_request&per_page=100":
            {"total_count": len(runs), "workflow_runs": runs},
        f"repos/{REPO}/actions/runs/900/jobs?filter=latest&per_page=100": {"total_count": len(jobs), "jobs": jobs},
    }


def main_skip_cases():
    # A train that holds main's newest commit: main's merge commit has the train head's own tree.
    repo, head, merge = fixture(head_changes={"changes": [("docs/README.md", "y\n")]},
                                base_moves={"changes": [("Sources/UI/MMView.m", "main\n")]}, train_merges_base=True)
    emit("main-skip fixture: the merge has the train head's tree", "same",
         "same" if git(repo, "rev-parse", merge + "^{tree}") == git(repo, "rev-parse", head + "^{tree}") else "differs")
    good = train_answers(repo, merge, head)
    rc, got, text = main_skip(repo, merge, good)
    emit("main-skip: main's tree is the train head's, whose run passed merge-gate: skip", "0 true", f"{rc} {got}")
    emit("main-skip: and it says which train and run", "yes",
         "yes" if "merged train #404" in text and "run 900 passed merge-gate" in text else "no")

    def case(name, answers=None, env=None, cwd=repo, sha=merge):
        rc, got, _ = main_skip(cwd, sha, good if answers is None else answers, env)
        emit(f"main-skip: {name}: the shards run", "0 false", f"{rc} {got}")

    def changed(path, value):
        return dict(good, **{path: value})

    pulls = f"repos/{REPO}/commits/{merge}/pulls"
    commit_path = f"repos/{REPO}/git/commits/{head}"
    runs_path = f"repos/{REPO}/actions/workflows/ci.yml/runs?head_sha={head}&event=pull_request&per_page=100"
    jobs_path = f"repos/{REPO}/actions/runs/900/jobs?filter=latest&per_page=100"

    # A train behind main: GitHub's merge has main's newer files, so its tree is not the head's.
    brepo, bhead, bmerge = fixture(head_changes={"changes": [("docs/README.md", "y\n")]},
                                   base_moves={"changes": [("Sources/UI/MMView.m", "main\n")]})
    emit("main-skip fixture: a train behind main merges to another tree", "differs",
         "same" if git(brepo, "rev-parse", bmerge + "^{tree}") == git(brepo, "rev-parse", bhead + "^{tree}")
         else "differs")
    case("main's tree differs from the train head's", train_answers(brepo, bmerge, bhead), cwd=brepo, sha=bmerge)
    case("GitHub gives the head another tree", changed(commit_path, {"sha": head, "tree": {"sha": "1" * 40}}))
    case("GitHub gives the head no tree", changed(commit_path, {"sha": head}))
    case("reading the head's tree is an API error", changed(commit_path, None))
    case("the pull request is not from a train/ branch", train_answers(repo, merge, head, ref="feature/x"))
    case("a train/ branch further in is no train", train_answers(repo, merge, head, ref="x/train/12"))
    case("the train/ branch is a fork's", train_answers(repo, merge, head, head_repo=FORK))
    case("the train/ branch is a fork's, though this repository ran the same head",
         train_answers(repo, merge, head, head_repo=FORK, run_repo=REPO))
    case("the head's only run is a fork's", train_answers(repo, merge, head, run_repo=FORK))
    case("the head's only run is of another branch", train_answers(repo, merge, head, run_ref="feature/x"))
    case("the commit is in the train but not its merge", train_answers(repo, merge, head, merge_commit="2" * 40))
    case("no pull request merged it (a direct push)", changed(pulls, []))
    case("two pull requests claim it", changed(pulls, good[pulls] * 2))
    case("the pull request was never merged", changed(pulls, [dict(good[pulls][0], merged_at=None)]))
    case("the pull request went to another base",
         changed(pulls, [dict(good[pulls][0], base={"ref": "dev-integration"})]))
    case("listing its pull requests is an API error", changed(pulls, None))
    case("GitHub answers with something not JSON", changed(pulls, "<html>rate limited</html>"))
    case("the train head has no run of this workflow", changed(runs_path, {"total_count": 0, "workflow_runs": []}))
    case("the train's run failed", train_answers(repo, merge, head, conclusion="failure"))
    case("the train's run was cancelled", train_answers(repo, merge, head, conclusion="cancelled"))
    case("the newest run failed though an older one passed",
         train_answers(repo, merge, head, conclusion="failure", older="success"))
    case("the train's run is still going after every look", train_answers(repo, merge, head, run_status="in_progress"))
    case("the train's run has no merge-gate job", train_answers(repo, merge, head, merge_gate=None))
    case("the train's merge-gate failed", train_answers(repo, merge, head, merge_gate="failure"))
    case("the train's merge-gate was skipped", train_answers(repo, merge, head, merge_gate="skipped"))
    case("listing the train's runs is an API error", changed(runs_path, None))
    case("listing the run's jobs is an API error", changed(jobs_path, None))
    case("a pull request run, not a push", env={"GITHUB_EVENT_NAME": "pull_request"})
    case("a push to another branch", env={"GITHUB_REF": "refs/heads/dev-integration"})
    case("a push with no GITHUB_SHA", env={"GITHUB_SHA": None})
    case("the workflow's file cannot be read", env={"GITHUB_WORKFLOW_REF": None})
    git(repo, "checkout", "-q", "--detach", head)
    case("the checkout is not the pushed commit")
    git(repo, "checkout", "-q", "--detach", merge)
    rc, got, _ = main_skip(repo, merge, good, {"GITHUB_OUTPUT": None})
    emit("main-skip: with no GITHUB_OUTPUT it still exits 0", "0 unset", f"{rc} {got}")


def admit(runs, jobs, cap="1", fail=(), more=None, once=True, days_ago=0):
    """tools/ci-admit.sh --once as run ME (started 10:00), with the workflow's pull request runs (dicts: id, minute
    started, status, branch, head repository) and each run's jobs ({run id: [(name, status), ...]}). fail: run ids
    whose jobs cannot be read. more: more settings for the script. once: with --once. days_ago: every run started that
    many days ago. Returns (exit status, the run ids it printed as ahead)."""
    counter[0] += 1
    d = WORK / f"admit{counter[0]}"
    d.mkdir()
    gh = d / "gh"
    gh.write_text(FAKE_GH_JQ)
    gh.chmod(0o755)
    day = datetime.now(timezone.utc) - timedelta(days=days_ago)
    stamp = lambda minute: f"{day:%Y-%m-%d}T{minute}:00Z"

    def answer(path, value):
        (d / fake_key(path)).write_text(json.dumps(value))
    answer(f"repos/{REPO}/actions/runs/{ME}", {"id": ME, "workflow_id": 77, "run_started_at": stamp("10:00")})
    answer(f"repos/{REPO}/actions/workflows/77/runs?event=pull_request&per_page=100", {"workflow_runs": [
        {"id": r["id"], "run_started_at": stamp(r["at"]), "status": r["status"], "head_branch": r.get("branch", "x"),
         "head_repository": {"full_name": r.get("repo", REPO)}} for r in runs]})
    for run_id, run_jobs in jobs.items():
        if run_id not in fail:
            answer(f"repos/{REPO}/actions/runs/{run_id}/jobs?filter=latest&per_page=100",
                   {"jobs": [{"name": n, "status": st} for n, st in run_jobs]})
    env = dict(BASE_ENV, PATH=f"{d}{os.pathsep}{BASE_ENV.get('PATH', '')}", FAKE_GH_DIR=str(d),
               GITHUB_REPOSITORY=REPO, GITHUB_RUN_ID=str(ME), PR_RUN_CAP=cap, PR_RUN_STALE="24")
    env.update(more or {})
    p = subprocess.run(["bash", str(ADMIT)] + ["--once"] * once, env=env, stdout=subprocess.PIPE,
                       stderr=subprocess.PIPE)
    ahead = sorted(int(line.split()[0]) for line in p.stdout.decode().splitlines() if re.match(r"\d+ ", line))
    return p.returncode, " ".join(map(str, ahead)) or "none"


def admit_cases():
    shards_queued = [("plan", "completed"), ("queue", "completed"), ("test 2", "queued"), ("test 5", "queued")]
    shards_running = [("plan", "completed"), ("queue", "completed"), ("test 2", "in_progress"), ("test 5", "queued")]
    shards_done = [("plan", "completed"), ("queue", "completed"), ("test 5", "completed"), ("gate", "in_progress")]
    waiting_for_admit = [("plan", "completed"), ("queue", "queued")]
    no_shards = [("plan", "completed"), ("queue", "completed"), ("test ${{ matrix.shard }}", "completed"),
                 ("gate", "in_progress")]

    def case(name, want, runs, jobs, **kw):
        rc, ahead = admit(runs, jobs, **kw)
        emit(f"ci-admit: {name}", want, f"{'waits' if rc == 3 else 'goes' if rc == 0 else f'exit {rc}'} {ahead}")
    case("an older run reported queued, its shards waiting for macOS slots, holds this one", "waits 41",
         [{"id": 41, "at": "09:50", "status": "queued"}], {41: shards_queued})
    case("an older run with a shard running and one queued holds this one", "waits 42",
         [{"id": 42, "at": "09:50", "status": "queued"}], {42: shards_running})
    case("so does one reported in_progress", "waits 43",
         [{"id": 43, "at": "09:50", "status": "in_progress"}], {43: shards_running})
    case("an older run still waiting for the admit runner does not", "goes none",
         [{"id": 44, "at": "09:50", "status": "queued"}], {44: waiting_for_admit})
    case("an older run whose shards have all ended does not", "goes none",
         [{"id": 45, "at": "09:50", "status": "in_progress"}], {45: shards_done})
    case("an older run that picked no shard (no macos label) does not", "goes none",
         [{"id": 46, "at": "09:50", "status": "in_progress"}], {46: no_shards})
    case("a completed older run does not", "goes none",
         [{"id": 47, "at": "09:50", "status": "completed"}], {47: shards_queued})
    case("an older train does not", "goes none",
         [{"id": 48, "at": "09:50", "status": "queued", "branch": "train/13"}], {48: shards_queued})
    case("a fork's older train/ branch does", "waits 49",
         [{"id": 49, "at": "09:50", "status": "queued", "branch": "train/13", "repo": FORK}], {49: shards_queued})
    case("a newer run does not", "goes none",
         [{"id": 50, "at": "10:05", "status": "queued"}], {50: shards_queued})
    case("with cap 2, one older run with shards lets this one go", "goes 41",
         [{"id": 41, "at": "09:50", "status": "queued"}, {"id": 44, "at": "09:55", "status": "queued"}],
         {41: shards_queued, 44: waiting_for_admit}, cap="2")
    case("with cap 2, two do not", "waits 41 42",
         [{"id": 41, "at": "09:50", "status": "queued"}, {"id": 42, "at": "09:55", "status": "in_progress"}],
         {41: shards_queued, 42: shards_running}, cap="2")
    case("the last run listed having no shard does not hide the one before", "waits 41",
         [{"id": 41, "at": "09:50", "status": "queued"}, {"id": 45, "at": "09:55", "status": "in_progress"}],
         {41: shards_queued, 45: shards_done})
    # A setting with a leading zero is still a whole number in decimal: bash's $(( )) read 08 as a bad octal number,
    # which left no deadline, so the first wait failed the run; and the cap 00 is 0, no cap.
    # Without --once: this run started a day ago, held by an older run, so 8 minutes are past and it goes anyway.
    case("PR_RUN_WAIT_MAX 08 is 8 minutes: a run held past them goes anyway", "goes 41",
         [{"id": 41, "at": "09:50", "status": "queued"}], {41: shards_queued}, once=False, days_ago=1,
         more={"PR_RUN_WAIT_MAX": "08", "PR_RUN_STALE": "72"})
    case("PR_RUN_CAP 00 is no cap", "goes none",
         [{"id": 41, "at": "09:50", "status": "queued"}], {41: shards_queued}, cap="00")
    rc, _ = admit([{"id": 41, "at": "09:50", "status": "queued"}], {41: shards_queued}, fail=(41,))
    emit("ci-admit: a run's jobs it cannot read: --once says so and lets the run go, as on any API error", 0, rc)


# --- ci.yml's steps and expressions

def job_block(job):
    m = re.search(rf"^  {re.escape(job)}:\n(.*?)(?=^  [A-Za-z][\w-]*:\n|\Z)", CI, re.S | re.M)
    if not m:
        raise SystemExit(f"ci-plan-cases: no job {job} in ci.yml")
    return m.group(1)


def field(job, name, indent=4):
    m = re.search(rf"^{' ' * indent}{name}: \$\{{\{{ (.*) \}}\}}$", job_block(job), re.M)
    if not m:
        raise SystemExit(f"ci-plan-cases: no {name} expression in job {job}")
    return m.group(1)


def run_script(job):
    m = re.search(r"^        run: \|\n((?:^          .*\n|^\s*\n)+)", job_block(job), re.M)
    if not m:
        raise SystemExit(f"ci-plan-cases: no run script in job {job}")
    return "set -e\n" + "".join(line[10:] + "\n" for line in m.group(1).splitlines())


def step(job, env):
    p = subprocess.run(["bash", "-c", run_script(job)], env=dict(BASE_ENV, **env), stdout=subprocess.PIPE,
                       stderr=subprocess.PIPE)
    return p.returncode


class Expr:
    """GitHub Actions expressions: enough of the language for the lines ci.yml routes and names jobs with."""

    TOKEN = re.compile(r"\s*(?:(?P<str>'(?:[^']|'')*')|(?P<num>-?\d+(?:\.\d+)?)|(?P<op>==|!=|&&|\|\||[!().,\[\]*])"
                       r"|(?P<name>[A-Za-z_][\w-]*))")

    def __init__(self, text, context):
        self.tokens, pos = [], 0
        while pos < len(text):
            m = self.TOKEN.match(text, pos)
            if not m or m.end() == pos:
                if text[pos:].strip() == "":
                    break
                raise ValueError(f"cannot read the expression at {text[pos:]!r}")
            kind = m.lastgroup
            self.tokens.append((kind, m.group(kind)))
            pos = m.end()
        self.i, self.context = 0, context

    def value(self):
        v = self.or_()
        if self.i != len(self.tokens):
            raise ValueError(f"unexpected {self.tokens[self.i]}")
        return v

    def peek(self, *ops):
        return self.i < len(self.tokens) and self.tokens[self.i][0] == "op" and self.tokens[self.i][1] in ops

    def take(self, op):
        if not self.peek(op):
            raise ValueError(f"expected {op}")
        self.i += 1

    def or_(self):
        v = self.and_()
        while self.peek("||"):
            self.i += 1
            right = self.and_()
            v = v if truthy(v) else right
        return v

    def and_(self):
        v = self.eq()
        while self.peek("&&"):
            self.i += 1
            right = self.eq()
            v = right if truthy(v) else v
        return v

    def eq(self):
        v = self.unary()
        while self.peek("==", "!="):
            op = self.tokens[self.i][1]
            self.i += 1
            same = equal(v, self.unary())
            v = same if op == "==" else not same
        return v

    def unary(self):
        if self.peek("!"):
            self.i += 1
            return not truthy(self.unary())
        return self.primary()

    def primary(self):
        kind, text = self.tokens[self.i]
        self.i += 1
        if kind == "op" and text == "(":
            v = self.or_()
            self.take(")")
            return v
        if kind == "str":
            return text[1:-1].replace("''", "'")
        if kind == "num":
            return float(text)
        if kind != "name":
            raise ValueError(f"unexpected {text}")
        if text in ("true", "false"):
            return text == "true"
        if text == "null":
            return None
        if self.peek("("):
            self.i += 1
            args = []
            while not self.peek(")"):
                args.append(self.or_())
                if self.peek(","):
                    self.i += 1
            self.take(")")
            return call(text, args)
        v = self.context.get(text)
        star = False     # after .*, each later .key applies to every item (GitHub's object filter)
        while self.peek("."):
            self.i += 1
            key = self.tokens[self.i][1]
            self.i += 1
            if key == "*":
                v = list(v.values()) if isinstance(v, dict) else list(v) if isinstance(v, list) else []
                star = True
            elif star:
                v = [x.get(key) if isinstance(x, dict) else None for x in v]
            else:
                v = v.get(key) if isinstance(v, dict) else None
        return v


def truthy(v):
    return not (v is None or v is False or v == 0 or v == "")


def number(v):
    if v is None:
        return 0.0
    if isinstance(v, bool):
        return float(v)
    if isinstance(v, float):
        return v
    try:
        return float(v.strip() or 0) if isinstance(v, str) else float("nan")
    except ValueError:
        return float("nan")


def equal(a, b):
    if isinstance(a, str) and isinstance(b, str):
        return a.casefold() == b.casefold()
    if type(a) is type(b) and not isinstance(a, (str, float)):
        return a == b
    return number(a) == number(b)


def call(name, args):
    name = name.lower()
    if name == "startswith":
        return isinstance(args[0], str) and args[0].casefold().startswith(str(args[1]).casefold())
    if name == "contains":
        if isinstance(args[0], list):
            return any(equal(x, args[1]) for x in args[0])
        return str(args[1]).casefold() in str(args[0] or "").casefold()
    if name == "fromjson":
        return json.loads(args[0])
    if name == "cancelled":
        return False
    raise ValueError(f"no function {name}")


def evaluate(text, context):
    return Expr(text, context).value()


def contexts():
    """(name, github context) for each kind of run, as GitHub fills it."""
    def pr(head_repo, ref, base="main", labels=()):
        event = {"pull_request": {"head": {"ref": ref, "repo": None if head_repo is None else
                                           {"full_name": head_repo}}, "base": {"ref": base},
                                  "labels": [{"name": name} for name in labels]}}
        return {"event_name": "pull_request", "repository": REPO, "head_ref": ref, "base_ref": base, "event": event}
    return (
        ("an internal train to main", pr(REPO, "train/7")),
        ("an internal train to dev-integration", pr(REPO, "train/7", "dev-integration")),
        ("an ordinary internal pull request", pr(REPO, "feature/x", labels=("macos",))),
        ("an ordinary internal pull request without the macos label", pr(REPO, "feature/x", labels=("ready",))),
        ("an internal branch with train/ further in", pr(REPO, "x/train/7", labels=("ready", "macos"))),
        ("a fork's train/ pull request", pr(FORK, "train/7")),
        ("a fork's ordinary pull request", pr(FORK, "feature/x", labels=("macos",))),
        ("a deleted fork's pull request", pr(None, "train/7")),
        ("a push to main", {"event_name": "push", "repository": REPO, "head_ref": "", "base_ref": "", "event": {}}),
        ("a run by hand", {"event_name": "workflow_dispatch", "repository": REPO, "head_ref": "", "base_ref": "",
                           "event": {}}),
    )


def expression_cases():
    name = field("train-gate", "name")
    emit("merge-gate's step reads the same expression as its name", "same",
         "same" if re.search(r"^          CHECK: \$\{\{ " + re.escape(name) + r" \}\}$", job_block("train-gate"), re.M)
         else "differs")
    queue_if = field("queue", "if")
    runs_on = field("test", "runs-on")
    for what, github in contexts():
        internal_train = what == "an internal train to main"
        emit(f"{what}: the check is", "merge-gate" if internal_train else "not a train",
             evaluate(name, {"github": github}))
        own = github["event_name"] != "pull_request" or (
            (github["event"]["pull_request"]["head"]["repo"] or {}).get("full_name") == REPO)
        admitted = what in ("an ordinary internal pull request", "an internal branch with train/ further in")
        emit(f"{what}: the queue job, which runs self-hosted, runs", "yes" if admitted else "no",
             "yes" if truthy(evaluate(queue_if, {"github": github, "vars": {"PR_ADMIT_RUNNER": "true"}})) else "no")
        for gui in (True, False):
            for vars_ in ({"USE_STUDIO_RUNNER": "true"}, {"GUI_SHARDS_HOSTED": "true"}):
                got = evaluate(runs_on, {"github": github, "vars": vars_, "matrix": {"gui": gui}})
                if not own:
                    want = "macos-15"
                elif gui:
                    want = "macos-15" if vars_.get("GUI_SHARDS_HOSTED") == "true" else "self-hosted,mm,gui"
                else:
                    want = "self-hosted,mm" if vars_.get("USE_STUDIO_RUNNER") == "true" else "macos-15"
                emit(f"{what}: a {'gui' if gui else 'non-gui'} shard with {','.join(vars_)} runs on", want,
                     ",".join(got) if isinstance(got, list) else got)
    # The name is case-blind, as GitHub's startsWith is; the plan is not, so such a train fails closed.
    train_caps = contexts()[0][1]
    train_caps = dict(train_caps, event={"pull_request": {"head": {"ref": "Train/7", "repo": {"full_name": REPO}},
                                                          "base": {"ref": "main"}}})
    emit("an internal Train/7 is named merge-gate, but the plan runs no full suite on it", "merge-gate",
         evaluate(name, {"github": train_caps}))

    # The shards are skipped only on the plan's main_skip 'true', and the plan's step that writes it runs only on a push
    # and cannot fail the plan.
    test_if = field("test", "if")
    for skip, want in (("true", "no"), ("false", "yes"), ("", "yes"), (None, "yes"), ("TRUE", "no")):
        needs = {"plan": {"result": "success", "outputs": {"shards": "5", "main_skip": skip}}}
        emit(f"the shards with the plan's main_skip {skip!r} run", want,
             "yes" if truthy(evaluate(test_if, {"needs": needs})) else "no")
    plan_block = job_block("plan")
    skip_step = re.search(r"^      - name: [^\n]*\n        id: main-skip\n((?:^        .*\n)+)", plan_block, re.M)
    emit("the plan's main-skip step runs on a push only, cannot fail the plan, and runs the script",
         "if push, continue-on-error, tools/ci-main-skip.sh",
         ", ".join(x for x, pattern in (
             ("if push", r"^        if: \$\{\{ github\.event_name == 'push' \}\}$"),
             ("continue-on-error", r"^        continue-on-error: true$"),
             ("tools/ci-main-skip.sh", r"^        run: tools/ci-main-skip\.sh$"))
             if skip_step and re.search(pattern, skip_step.group(1), re.M)) or "no such step")
    emit("the plan's main_skip output is that step's", "yes",
         "yes" if re.search(r"^      main_skip: \$\{\{ steps\.main-skip\.outputs\.main_skip \}\}$", plan_block, re.M)
         else "no")

    # The shards run only when the plan picked some: an empty shards output (a pull request without the macos label)
    # skips them, and gate passes on that.
    test_if = field("test", "if")
    for shards, want in (("1 2 3 4 5", "yes"), ("5", "yes"), ("", "no"), (None, "no")):
        needs = {"plan": {"result": "success", "outputs": {"shards": shards}}}
        emit(f"the shards with the plan's shards {shards!r} run", want,
             "yes" if truthy(evaluate(test_if, {"needs": needs})) else "no")
    emit("the shards with the plan failed run", "no",
         "yes" if truthy(evaluate(test_if, {"needs": {"plan": {"result": "failure", "outputs": {"shards": "5"}}}}))
         else "no")

    # Only the queue and test jobs may name a self-hosted runner, no runner choice reads the plan's outputs, and a label
    # never starts a run.
    lines = [line.strip() for line in CI.splitlines() if line.strip().startswith("runs-on:")]
    emit("only the queue and test jobs name self-hosted runners", 2, sum("self-hosted" in line for line in lines))
    emit("no runs-on and no queue if reads another job's output", "none",
         ", ".join(line for line in lines + [queue_if] if "needs." in line) or "none")
    emit("a label starts no run", "no", "yes" if re.search(r"^    types: .*labeled", CI, re.M) else "no")
    emit("no job's id is merge-gate", "no", "yes" if re.search(r"^  merge-gate:", CI, re.M) else "no")


def step_cases():
    for plan_result, tests, want in (("success", "success", 0), ("success", "failure", 1),
                                     ("success", "cancelled", 1), ("success", "skipped", 1),
                                     ("failure", "skipped", 1), ("cancelled", "cancelled", 1), ("", "", 1)):
        emit(f"gate with the plan {plan_result or 'unknown'} and the shards {tests or 'unknown'} exits", want,
             step("gate", {"PLAN": plan_result, "TESTS": tests, "SHARDS": "5"}))
    # A push to main whose shards ci-main-skip.sh skipped: gate passes on that alone.
    for event, plan_result, tests, skip, want in (
            ("push", "success", "skipped", "true", 0),
            ("push", "success", "skipped", "false", 1),
            ("push", "success", "skipped", "", 1),
            ("pull_request", "success", "skipped", "true", 1),
            ("workflow_dispatch", "success", "skipped", "true", 1),
            ("push", "success", "failure", "true", 1),
            ("push", "success", "cancelled", "true", 1),
            ("push", "failure", "skipped", "true", 1),
            ("push", "success", "success", "false", 0)):
        emit(f"gate on a {event} with the plan {plan_result}, the shards {tests}, main_skip {skip or 'unset'} exits",
             want, step("gate", {"PLAN": plan_result, "TESTS": tests, "SHARDS": "1 2 3 4 5", "EVENT": event,
                                 "MAIN_SKIP": skip}))
    good = {"CHECK": "merge-gate", "PLAN": "success", "GATE": "success", "SUITE": "full", "SHARDS": "1 2 3 4 5",
            "HEAD_TESTED": "true"}
    emit("merge-gate on a train that passed the full suite on its own head exits", 0, step("train-gate", good))
    for change, what in (({"SUITE": "review", "SHARDS": "5"}, "a review suite"),
                         ({"SHARDS": "1 2 3 5"}, "a shard missing"),
                         ({"GATE": "failure"}, "gate red"),
                         ({"GATE": "cancelled"}, "gate cancelled"),
                         ({"GATE": "skipped"}, "gate skipped"),
                         ({"PLAN": "failure", "SUITE": "", "SHARDS": "", "HEAD_TESTED": ""}, "no plan"),
                         ({"HEAD_TESTED": "false"}, "a train behind main")):
        emit(f"merge-gate on a train with {what} exits", 1, step("train-gate", dict(good, **change)))
    # A pull request without the macos label: the plan picked no shard, so gate passes with the shards skipped.
    for event, suite, shards, tests, want in (
            ("pull_request", "none", "", "skipped", 0),
            ("pull_request", "review", "5", "skipped", 1),
            ("pull_request", "none", "5", "skipped", 1),
            ("pull_request", "", "", "skipped", 1),
            ("push", "none", "", "skipped", 1),
            ("workflow_dispatch", "none", "", "skipped", 1),
            ("pull_request", "none", "", "cancelled", 1),
            ("pull_request", "none", "", "failure", 1)):
        emit(f"gate on a {event} with the suite {suite or 'unset'}, shards {shards or 'none'}, "
             f"the shards {tests} exits",
             want, step("gate", {"PLAN": "success", "TESTS": tests, "SHARDS": shards, "SUITE": suite, "EVENT": event}))
    emit("gate on a pull request with no label whose plan failed exits", 1,
         step("gate", {"PLAN": "failure", "TESTS": "skipped", "SHARDS": "", "SUITE": "none", "EVENT": "pull_request"}))
    emit("on any other run, named not a train, it passes whatever ran", 0,
         step("train-gate", {"CHECK": "not a train", "PLAN": "failure", "GATE": "cancelled"}))


if __name__ == "__main__":
    if WORK.exists():
        shutil.rmtree(WORK)
    WORK.mkdir(parents=True)
    plan_cases()
    main_skip_cases()
    admit_cases()
    step_cases()
    expression_cases()
