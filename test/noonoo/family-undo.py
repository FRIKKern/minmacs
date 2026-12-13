"""Exercise the family clean's recovery record while the CLI is paused or interrupted."""

from contextlib import contextmanager
import json
import os
from pathlib import Path
import select
import sqlite3
import subprocess
import sys
import time


tool, fixtures, rows, case = sys.argv[1:]
timeout = 20 * int(os.environ.get("MINMACS_TEST_TIME_SCALE", "8" if os.environ.get("CI") == "true" else "1"))


def run(env, *args, check=True):
    return subprocess.run([tool, *args], env=env, capture_output=True, text=True, check=check, timeout=timeout)


def fixture(case):
    home = Path(fixtures) / f"{case}.noindex"
    root = home / "root"
    (root / "home").mkdir(parents=True)
    members = [root / "private/tmp" / f"undo-family-{0x100000 + i:06x}" for i in range(5)]
    old = time.time() - 30 * 86400
    for member in members:
        member.mkdir(parents=True)
        os.utime(member, (old, old))
    inodes = {member: member.stat().st_ino for member in members}
    env = dict(os.environ, MINMACS_HOME=str(home), MINMACS_CLUTTER_ROOT=str(root), MINMACS_CLUTTER_ROWS=rows,
               CLAUDE_CONFIG_DIR=str(home / "claude"), CODEX_HOME=str(home / "codex"), NN_PROJECTS="", NN_MERGED="")
    run(env, "opt-in", "temp", "on")
    run(env, "scan")
    return home, inodes, env


@contextmanager
def paused_clean(env, inodes, point):
    with subprocess.Popen([tool, "verb", "clean", str(next(iter(inodes)))],
                          env=dict(env, MINMACS_TEST_HOLD_TRASH=point),
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as child:
        try:
            ready, _, _ = select.select([child.stdout], [], [], timeout)
            if not ready or child.stdout.readline().strip() != "held":
                raise RuntimeError(f"clean did not reach {point}")
            yield child
        finally:
            if child.poll() is None:
                child.kill()


def reject_write(home, condition):
    with sqlite3.connect(home / "minmacs.sqlite") as db:
        db.executescript(f"""CREATE TRIGGER reject_held BEFORE INSERT ON rows
            WHEN NEW.tbl = 'undo' AND json_type(NEW.body, '$.payload.held') IS NOT NULL AND ({condition})
            BEGIN SELECT RAISE(ABORT, 'fixture refused family undo write'); END;""")


def missing(inodes):
    return [str(path) for path, ino in inodes.items() if not path.is_dir() or path.stat().st_ino != ino]


def record(env):
    (only,) = json.loads(run(env, "undo").stdout)
    return only


def rejected_plan():
    home, inodes, env = fixture("rejected-plan")
    with paused_clean(env, inodes, "before-held-record") as child:
        reject_write(home, "1")
        output, errors = child.communicate(timeout=timeout)
    row = record(env)
    if missing(inodes) or child.returncode != 1 or row["state"] != "failed" or row["canRestore"]:
        raise RuntimeError(f"clean exited {child.returncode}, missing members: {missing(inodes)}, record: {row}\n{output}{errors}")
    if "fixture refused family undo write" not in errors:
        raise RuntimeError(f"the undo write was not rejected\n{output}{errors}")


def interrupted_clean(case):
    home, inodes, env = fixture(case)
    with paused_clean(env, inodes, "after-member-move") as child:
        row = record(env)
        held = row["payload"]["held"]
        planned = {m["name"]: m["ino"] for m in held["members"]}
        if planned != {path.name: ino for path, ino in inodes.items()} or len(missing(inodes)) != 1:
            raise RuntimeError(f"the committed list did not cover the members at the first move: {row}")
        denied = run(env, "verb", "clean", "--undo", row["rid"], check=False)
        if row["canRestore"] or denied.returncode != 1 or "still running" not in denied.stderr:
            raise RuntimeError(f"Undo did not refuse the running clean: {denied}")

        if case == "rejected-finish":
            reject_write(home, "NEW.state = 'done'")
        else:
            child.kill()
        output, errors = child.communicate(timeout=timeout)
    if case == "rejected-finish":
        if child.returncode != 1 or "fixture refused family undo write" not in errors or row["rid"] not in output:
            raise RuntimeError(f"clean did not report the failed final write\n{output}{errors}")
        if len(missing(inodes)) != len(inodes):
            raise RuntimeError("clean did not finish moving the family")
    elif len(missing(inodes)) != 1:
        raise RuntimeError("clean did not stop after the first member")

    row = record(env)
    if row["state"] != "pending" or not row["canRestore"]:
        raise RuntimeError(f"the pending family is not available for Undo: {row}")
    run(env, "verb", "clean", "--undo", row["rid"], "--dry-run")
    run(env, "verb", "clean", "--undo", row["rid"])
    if missing(inodes) or record(env)["state"] != "restored" or any(Path(held["to"]).iterdir()):
        raise RuntimeError(f"Undo did not put back the exact family: {missing(inodes)}")


if case == "rejected-plan":
    rejected_plan()
elif case in ("rejected-finish", "crash"):
    interrupted_clean(case)
else:
    raise ValueError(f"unknown case: {case}")
