"""Change only fixture directories while the clean CLI waits after recheck or before the Trash move."""

from contextlib import ExitStack
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import time


tool, test_home, rows = sys.argv[1:]
old = time.time() - 30 * 86400


def age(path):
    for member in path.rglob("*"):
        os.utime(member, (old, old))
    os.utime(path, (old, old))


def fixture(name):
    home = Path(test_home) / name
    root = home / "root"
    for folder in (root / "home", home / "claude", home / "codex"):
        folder.mkdir(parents=True)
    env = dict(os.environ, MINMACS_HOME=str(home), MINMACS_CLUTTER_ROOT=str(root),
               MINMACS_CLUTTER_ROWS=rows, CLAUDE_CONFIG_DIR=str(home / "claude"),
               CODEX_HOME=str(home / "codex"), NN_PROJECTS="", NN_MERGED="",
               MINMACS_TEST_HOLD_TRASH="before-move")
    subprocess.run([tool, "opt-in", "temp", "on"], env=env, check=True, timeout=30)
    return home, root, env


def clean_during_change(env, path, change, expected_exit):
    subprocess.run([tool, "scan"], env=env, check=True, stdout=subprocess.DEVNULL, timeout=30)
    with subprocess.Popen([tool, "verb", "clean", str(path)], env=env, text=True,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as child:
        try:
            ready, _, _ = select.select([child.stdout], [], [], 20)
            if not ready or child.stdout.readline().strip() != "held":
                raise RuntimeError(f"clean did not reach {env['MINMACS_TEST_HOLD_TRASH']} for {path}")
            change()
            output, errors = child.communicate(timeout=20)
            if child.returncode != expected_exit:
                raise RuntimeError(f"clean exited {child.returncode} for {path}: {output} {errors}")
        finally:
            if child.poll() is None:
                child.kill()
    return json.loads(subprocess.check_output([tool, "undo"], env=env, timeout=20))[0]


home, root, env = fixture("race-family")
family = [root / "private/tmp" / f"race-clean-{0x100000 + index:06x}" for index in range(5)]
for path in family:
    path.mkdir(parents=True)
    age(path)
original_inode = family[0].stat().st_ino


def change_family():
    family[0].rename(home / "original")
    family[0].mkdir()
    age(family[0])
    (family[1] / "new.txt").write_text("new data")


record = clean_during_change(env, family[0], change_family, 0)
members = {m["name"] for m in record["payload"]["held"]["members"]}
holder = Path(record["payload"]["held"]["to"])
results = {
    "familyReplacementKept": family[0].is_dir() and family[0].stat().st_ino != original_inode,
    "familyMutationKept": (family[1] / "new.txt").read_text() == "new data",
    "familyRecordMatches": members == {p.name for p in family[2:]} == {p.name for p in holder.iterdir()},
}

for name in ("scratchReplacementKept", "scratchMutationKept", "scratchWriteAfterRecheckKept", "scratchReadAfterRecheckKept"):
    home, root, env = fixture(name)
    if name == "scratchWriteAfterRecheckKept":
        env["MINMACS_TEST_HOLD_TRASH"] = "after-recheck"
    session = root / "private/tmp/claude-501/-code-acme/0b1d2c3e-0000-4000-8000-00000000dead"
    leaf = session / "scratchpad/run/out.txt"
    leaf.parent.mkdir(parents=True)
    leaf.write_text("old data")
    age(session)
    original_inode = session.stat().st_ino
    original_leaf = leaf.stat()
    reading = name == "scratchReadAfterRecheckKept"

    def change_scratch():
        if reading:
            readers.enter_context(leaf.open("rb"))
            return
        if name == "scratchReplacementKept":
            session.rename(home / "original")
            leaf.parent.mkdir(parents=True)
        leaf.write_text("new data")

    with ExitStack() as readers:
        record = clean_during_change(env, session, change_scratch, 1)
    same_directory = session.stat().st_ino == original_inode
    results[name] = (leaf.read_text() == ("old data" if reading else "new data")
                     and same_directory == (name != "scratchReplacementKept")
                     and record["state"] == "failed" and not record["canRestore"]
                     and not record["payload"].get("trashed") and not any((home / "Trash").iterdir()))
    if reading:
        after = leaf.stat()
        results[name] = (results[name] and after.st_mtime_ns == original_leaf.st_mtime_ns
                         and after.st_ctime_ns == original_leaf.st_ctime_ns
                         and "a running process has a file open in it" in record["error"])

print(json.dumps(results))
