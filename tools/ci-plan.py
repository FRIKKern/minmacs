"""Plans CI's macOS shards: the plan job in .github/workflows/ci.yml runs it first, on ubuntu-latest.

It checks that every section of test/ but core and soak is in exactly one shard, then picks the shards:
- the full suite, all five shards with the renders on shard 1 and the bench in shard 5: a push, a run by hand, and a
  pull request from a train/* branch of this repository (merge trains, built by mm-train.sh in barkpark-supervision);
- any other pull request with the macos label (MACOS_LABEL): shard 5 without the bench as the smoke check, plus shard
  2 and/or 3 for the paths it changes (PATH_SHARDS). A path no rule names gets 2, 3 and 5. When the changed paths
  cannot be read, it gets 2, 3 and 5 too;
- any other pull request without that label: no macOS shard at all (suite none). Such a pull request cannot reach
  main by itself; its changes are tested on the train. The label is read from the run's event, so add it, then push
  or close and reopen the pull request (a label alone starts no run).
The gui shards 1 and 4 and the bench run on the train, which must pass before anything reaches main.

It writes to $GITHUB_OUTPUT: matrix (the test job's strategy.matrix), shards ("1 2 3 4 5", e.g. "3 5", or empty for
none), suite (full, review or none) and head_tested (true when the tree CI tests is the pull request head's own tree,
as on a train that holds the newest main; always true on a push or a run by hand). The merge-gate job reads suite,
shards and head_tested.
Where a job runs, self-hosted or hosted, is decided in ci.yml from GitHub's own event, never from these outputs.

Runs with python3 -I on ubuntu-latest and on macOS's /usr/bin/python3 (3.9), with only the standard library.
  python3 -I tools/ci-plan.py                     plan this run (GITHUB_EVENT_NAME, GITHUB_EVENT_PATH,
                                                  GITHUB_REPOSITORY, GITHUB_OUTPUT), from the checkout's root
  python3 -I tools/ci-plan.py --check-coverage    only the section check
test/harness.sh runs it on fixture repositories and events.
"""

import json
import os
import subprocess
import sys
from collections import Counter
from fnmatch import fnmatchcase
from pathlib import Path

# The sections of test/ in five shards, balanced by their time on CI: GitHub runs five macOS jobs at once on this plan.
# Each shard runs ./test.sh with its sections, and test.sh runs core first. soak runs in soak.yml, nightly and by hand.
SHARDS = {
    1: "locohost ask",
    2: "git graph idle links net performance removal fixes headers log harness v2_phase v2_pulse v2_ring v2_probe v2_inspect_propose v2_act",
    3: "investigate linked migrate quiet settling shell wire workforest provision release review perms stuck",
    4: "docs gains know noonoo senses window wrapup store ui unsized minmacs",
    5: "act bench device history insomnia polish unattended",
}
SHARDS[2] += " v2_permanent"
GUI_SHARDS = {1, 4}       # render-bin's windows and PNGs, the window tests: the Air's mm/gui runners
RENDER_SHARD = 1
REVIEW_SHARDS = {2, 3, 5}
SMOKE_SHARD = 5           # every pull request run with MACOS_LABEL, without the bench section
BENCH = "bench"
# Keep the production refusal fixture alongside the migration and review checks.
SHARDS[3] += " m0"
# A pull request that is not a train runs macOS shards only with this label: the hosted macOS slots are shared by
# every repository on the account, and an ordinary pull request reaches main only on a train, which runs them all.
MACOS_LABEL = "macos"

# Paths to the review shards that test them, besides the smoke shard 5. The first rule that matches wins; fnmatch's *
# also matches /. An empty set: shard 5 alone (the gui shards and the bench cover the rest on the train).
PATH_SHARDS = (
    (("Sources/Actor/*",), {2}),
    (("docs/PRIVACY.md", "docs/PROVISION.md"), {3}),
    (("*.md", "Sources/UI/*", "tools/render*.m", "tools/render.sh", "tui/*"), set()),
    (("Sources/Core/Act/MMWorktreeAct.*", "Sources/Core/Act/MMUndo*"), {2, 3}),
    (("Sources/Core/Act/*", "Sources/Core/Graph/*", "Sources/Core/MMPerformance.*"), {2}),
    (("Sources/Core/Know/MMGit*", "Sources/Core/Know/MMFactCache.*", "Sources/Core/Know/MMPulls.*",
      "Sources/Core/Know/MMRemote.*", "Sources/Core/Know/MMRepoIndex.*",
      "Sources/Core/Know/MMSizer.*", "Sources/Core/Know/MMTreeDisk.*"), {2, 3}),
    (("Sources/Core/Know/MMClutter.*", "Sources/Core/Know/MMSessions.*", "registry/clutter/*"), {2}),
    (("Sources/Core/Know/*", "registry/*"), {3}),
    (("Sources/Core/Senses/MMPerm*", "Sources/Core/Senses/MMDisplay.*"), {3}),
    (("Sources/Core/Senses/MMAwakeOthers.m",), set()),
    (("Sources/Core/Senses/*", "Sources/Core/Store/MMLog*", "Sources/Core/Store/MMGains*"), {2}),
    (("Sources/Core/Review/*", "Sources/Core/Store/*", "Sources/Core/Runtime/MMCoreSocket.*",
      "Sources/Core/Runtime/MMStall.*", "Sources/Core/Runtime/MMTCP*"), {3}),
    (("Sources/Shell/MMWindow*", "Sources/Shell/MMAsk*", "Sources/CLI/MMDevice*",
      "Sources/CLI/MMHistoryCLI.m"), set()),
    (("Sources/CLI/*", "Sources/Shell/*", "Sources/main.m"), {3}),
    (("Sources/Experts/WorkForest/*",), {2, 3}),
    (("Sources/Experts/LocoHost/*", "Sources/Experts/NooNoo/*"), {2}),
    (("Sources/Experts/MinMacs/*", "Sources/Experts/Insomnia/*", "tools/bench/*"), set()),
    (("test/window/log.m", "test/window/window.m"), {2}),
    (("test/headless/*", "test/senses-resilience/*", "tools/provision.sh",
      "packaging/*", "install.sh", "uninstall.sh", "release.sh"), {3}),
)


def warn(message):
    print("::warning::ci-plan: " + message)


def check_coverage(root="."):
    # The sections test.sh runs: ls test/*.sh, whose glob skips dotfiles. pathlib's glob does not, so a dotfile such as
    # macOS's AppleDouble ._know.sh or an editor's .#know.sh lock is left out here too: test.sh never runs it.
    expected = {path.stem for path in Path(root, "test").glob("*.sh")
                if not path.name.startswith(".")} - {"core", "soak"}
    counts = Counter(section for sections in SHARDS.values() for section in sections.split())
    missing = sorted(expected - counts.keys())
    unknown = sorted(counts.keys() - expected)
    twice = sorted(section for section, count in counts.items() if count > 1)
    if missing or unknown or twice:
        sys.exit("ci-plan: every section of test/ but core and soak must be in exactly one shard (SHARDS in "
                 f"tools/ci-plan.py). In no shard: {missing}. In a shard, but no test/<section>.sh: {unknown}. "
                 f"In more than one: {twice}.")


def review_shards(path):
    for patterns, shards in PATH_SHARDS:
        if any(fnmatchcase(path, pattern) for pattern in patterns):
            return set(shards)
    if path.startswith("test/") and path.count("/") >= 1:
        name = path.split("/", 2)[1]
        section = name[:-3] if name.endswith(".sh") else name
        for shard, sections in SHARDS.items():
            if section in sections.split():
                return {shard} & REVIEW_SHARDS
    return set(REVIEW_SHARDS)


def matrix(full, paths, shards=True):
    if not shards:
        return {"include": []}
    selected = set(SHARDS) if full else {SMOKE_SHARD}
    if not full:
        for path in paths:
            selected |= review_shards(path)
    jobs = []
    for shard in sorted(selected):
        sections = SHARDS[shard].split()
        if not full and shard == SMOKE_SHARD:
            sections.remove(BENCH)
        jobs.append({"shard": shard, "sections": " ".join(sections), "gui": shard in GUI_SHARDS,
                     "render": shard == RENDER_SHARD})
    return {"include": jobs}


def git(*args):
    return subprocess.run(["git", *args], check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout


def rev(name):
    return git("rev-parse", "--verify", "--quiet", name + "^{commit}").decode().strip()


def changed_paths(head_sha):
    """The paths the pull request changes, read from the checkout: GitHub's merge commit, whose first parent is the base
    it was merged onto and whose second is the head. Both sides of a rename, and deleted paths. None when the checkout
    is not that merge commit or its parents were not fetched (then the caller takes every review shard)."""
    try:
        if rev("HEAD^2") != head_sha:
            warn(f"the checkout is not the merge commit of head {head_sha}; testing every review shard")
            return None
        rev("HEAD^1")
        out = git("diff", "--name-only", "-z", "--no-renames", "HEAD^1", "HEAD", "--")
    except (subprocess.CalledProcessError, OSError) as error:
        warn(f"cannot read the changed paths ({error}); testing every review shard")
        return None
    return [os.fsdecode(path) for path in out.split(b"\0") if path]


def head_tested(head_sha):
    """True when the tested merge commit has the head's own tree: the head already holds the base it was merged onto."""
    try:
        return rev("HEAD^2") == head_sha and git("rev-parse", "HEAD^{tree}") == git("rev-parse", head_sha + "^{tree}")
    except (subprocess.CalledProcessError, OSError):
        return False


def main():
    check_coverage()
    local = not sys.argv[1:] and "GITHUB_EVENT_NAME" not in os.environ and "GITHUB_ACTIONS" not in os.environ
    if local or sys.argv[1:] == ["--check-coverage"]:
        print("ci-plan: every section of test/ is in exactly one shard")
        return
    if sys.argv[1:]:
        sys.exit("usage: ci-plan.py [--check-coverage]")

    event = os.environ["GITHUB_EVENT_NAME"]
    repository = os.environ["GITHUB_REPOSITORY"]
    output = os.environ["GITHUB_OUTPUT"]
    pr = None
    labelled = False
    if event == "pull_request":
        with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as source:
            pr = json.load(source)["pull_request"]
        head_sha = pr["head"]["sha"]
        head_repo = (pr["head"].get("repo") or {}).get("full_name")
        train = head_repo == repository and pr["head"]["ref"].startswith("train/")
        # GitHub's label names are unique ignoring case.
        labelled = any(isinstance(label, dict) and str(label.get("name", "")).casefold() == MACOS_LABEL
                       for label in pr.get("labels") or [])
    elif event in ("push", "workflow_dispatch"):
        train = False
    else:
        sys.exit(f"ci-plan: no plan for the event {event!r}")

    full = pr is None or train
    shards_wanted = full or labelled
    paths = []
    if shards_wanted and not full:
        paths = changed_paths(head_sha)
        if paths is None:
            paths = ["(unknown)"]   # no rule matches it: every review shard
    tested = True if pr is None else head_tested(head_sha)

    jobs = matrix(full, paths, shards_wanted)
    shards = " ".join(str(job["shard"]) for job in jobs["include"])
    suite = "full" if full else "review" if shards_wanted else "none"
    if suite == "none":
        print(f"ci-plan: no macOS shards: a pull request without the {MACOS_LABEL} label (its changes are tested on "
              "the train; to run the review shards here, add the label, then push or close and reopen it)")
    else:
        print(f"ci-plan: {suite} suite, macOS shards {shards}" +
              ("" if full else f", from {len(paths)} changed path(s)"))
    if pr is not None and train and not tested:
        print("ci-plan: the train does not hold its base's newest commit, so merge-gate will fail: rebuild the train")
    with open(output, "a", encoding="utf-8") as out:
        print("matrix=" + json.dumps(jobs, separators=(",", ":")), file=out)
        print("shards=" + shards, file=out)
        print("suite=" + suite, file=out)
        print("head_tested=" + json.dumps(tested), file=out)


if __name__ == "__main__":
    main()
