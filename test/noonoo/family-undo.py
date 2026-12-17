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
def paused(env, args, point):
    with subprocess.Popen([tool, *args], env=dict(env, MINMACS_TEST_HOLD_TRASH=point),
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as child:
        try:
            ready, _, _ = select.select([child.stdout], [], [], timeout)
            if not ready or child.stdout.readline().strip() != "held":
                raise RuntimeError(f"{' '.join(args)} did not reach {point}")
            yield child
        finally:
            if child.poll() is None:
                child.kill()


def paused_clean(env, inodes, point):
    return paused(env, ["verb", "clean", str(next(iter(inodes)))], point)


def interrupt_clean(child):
    # EOF releases the fixture to move the next member. Keep stdin open until
    # the paused child has exited, even if delivery of the signal takes time.
    child.kill()
    child.wait(timeout=timeout)


def reject_write(home, condition):
    with sqlite3.connect(home / "minmacs.sqlite") as db:
        db.executescript(f"""CREATE TRIGGER reject_held BEFORE INSERT ON rows
            WHEN NEW.tbl = 'undo' AND json_type(NEW.body, '$.payload.held') IS NOT NULL AND ({condition})
            BEGIN SELECT RAISE(ABORT, 'fixture refused family undo write'); END;""")


def missing(inodes):
    return [str(path) for path, ino in inodes.items() if not path.is_dir() or path.stat().st_ino != ino]


def records(env):
    return json.loads(run(env, "undo").stdout)


def record(env, rid=None):
    rows = records(env)
    if rid:
        return next(r for r in rows if r["rid"] == rid)
    (only,) = rows
    return only


def lock_file(home, rid):
    return home / "family-undo" / f"{rid}.lock"


def holder_gone(home, rid):
    """No folder of the clean waits in the test Trash, and MinMacs's Trash list names none: nothing is stranded."""
    trash = home / "Trash"
    left = list(trash.iterdir()) if trash.is_dir() else []
    listed = home / "core" / "trashed" / f"{rid}.json"
    entries = json.loads(listed.read_text()).get("items", []) if listed.exists() else []
    return not left and not entries, f"Trash holds {left}, the list names {entries}"


def crashed_after_first(case):
    """A clean that stops after its first member moved: its record is pending and every member is planned."""
    home, inodes, env = fixture(case)
    with paused_clean(env, inodes, "after-member-move") as child:
        row = record(env)
        interrupt_clean(child)
    moved = missing(inodes)
    if len(moved) != 1 or row["state"] != "pending":
        raise RuntimeError(f"clean did not stop after the first member: moved {moved}, record {row}")
    return home, inodes, env, row, Path(moved[0])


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
    # Issue #340: the empty folder that went to the Trash before the rejected write is taken out again.
    gone, why = holder_gone(home, row["rid"])
    if not gone:
        raise RuntimeError(f"the empty family folder is stranded in the Trash: {why}")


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
        if not lock_file(home, row["rid"]).is_file():
            raise RuntimeError("the running clean holds no lock file of its own record")

        if case == "rejected-finish":
            reject_write(home, "NEW.state = 'done'")
        else:
            interrupt_clean(child)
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
    if case == "crash":
        # Issue #340: a lock file that went missing after the crash is made again the same way by the listing and the
        # Undo, so the record is listed as restorable and Undo works.
        lock_file(home, row["rid"]).unlink(missing_ok=True)
        if not record(env)["canRestore"]:
            raise RuntimeError("a crashed clean whose lock file is missing is not listed as restorable")
    run(env, "verb", "clean", "--undo", row["rid"], "--dry-run")
    run(env, "verb", "clean", "--undo", row["rid"])
    if missing(inodes) or record(env)["state"] != "restored" or any(Path(held["to"]).iterdir()):
        raise RuntimeError(f"Undo did not put back the exact family: {missing(inodes)}")


def undo(env, rid=None, check=False):
    return run(env, "verb", "clean", "--undo", *([rid] if rid else []), check=check)


def gone_member():
    """Issue #340: members that cannot come back no longer hold a partly undone record open."""
    home, inodes, env, row, moved = crashed_after_first("gone-member")
    unmoved = [path for path in inodes if path != moved]
    vanished, replaced = unmoved[0], unmoved[1]
    vanished.rmdir()                       # a temp folder that went by itself before the clean moved it
    replaced.rmdir(); replaced.mkdir()     # another folder now at an unmoved member's path
    replaced_ino = replaced.stat().st_ino
    if not record(env)["canRestore"]:
        raise RuntimeError("the crashed clean is not offered for Undo")
    result = undo(env, row["rid"])
    after = record(env)
    words = result.stderr
    if result.returncode != 1 or "closed the record" not in words or "2 members cannot come back" not in words:
        raise RuntimeError(f"Undo did not say which members cannot come back: {result}")
    if f"{vanished.name}: it is neither in the folder in the Trash nor at {vanished}" not in words:
        raise RuntimeError(f"Undo did not name the member that went by itself: {words}")
    if f"{replaced.name}: it is not in the folder in the Trash, and another file now sits at {replaced}" not in words:
        raise RuntimeError(f"Undo did not name the member whose path another file holds: {words}")
    if "the Trash no longer holds" in words:
        raise RuntimeError(f"Undo said a member that never went to the Trash left it: {words}")
    if not moved.is_dir() or moved.stat().st_ino != inodes[moved] or replaced.stat().st_ino != replaced_ino:
        raise RuntimeError("Undo did not put back the moved member, or touched the other folder")
    if after["state"] != "restored" or after["canRestore"] or after["payload"]["restored"].get("missingCount") != 2:
        raise RuntimeError(f"the record stays open: {after}")
    again = undo(env)
    if again.returncode != 1 or "no clean to undo" not in again.stderr:
        raise RuntimeError(f"a bare Undo still offers the closed record: {again}")


def deleted_from_trash():
    """A finished clean whose member was deleted from the Trash: the rest comes back and the record closes."""
    home, inodes, env = fixture("deleted-from-trash")
    run(env, "verb", "clean", str(next(iter(inodes))))
    row = record(env)
    held = Path(row["payload"]["held"]["to"])
    if row["state"] != "done" or len(missing(inodes)) != len(inodes):
        raise RuntimeError(f"the clean did not finish: {row}")
    deleted = held / next(iter(inodes)).name
    deleted.rmdir()
    result = undo(env, row["rid"])
    after = record(env)
    if result.returncode != 1 or f"{deleted.name}: it is neither in the folder in the Trash" not in result.stderr or "It was deleted from the Trash" not in result.stderr:
        raise RuntimeError(f"Undo did not name the member deleted from the Trash: {result}")
    if len(missing(inodes)) != 1 or after["state"] != "restored" or after["canRestore"]:
        raise RuntimeError(f"Undo did not put back the rest and close the record: {missing(inodes)} {after}")


def taken_path():
    """Interrupted halfway, then restored: a member whose old path is taken keeps the record open until it is free."""
    home, inodes, env, row, moved = crashed_after_first("taken-path")
    moved.mkdir()
    blocked = undo(env, row["rid"])
    after = record(env)
    if blocked.returncode != 1 or f"something already exists at {moved}" not in blocked.stderr:
        raise RuntimeError(f"Undo did not refuse to write over the taken path: {blocked}")
    if after["state"] != "pending" or not after["canRestore"]:
        raise RuntimeError(f"a member that may still come back closed the record: {after}")
    moved.rmdir()
    undo(env, row["rid"], check=True)
    if missing(inodes) or record(env)["state"] != "restored" or any(Path(row["payload"]["held"]["to"]).iterdir()):
        raise RuntimeError(f"Undo did not put back the exact family once its path was free: {missing(inodes)}")


def undo_race():
    """Two Undos of one record: the second is refused while the first holds the lock, then finds it restored."""
    home, inodes, env, row, moved = crashed_after_first("undo-race")
    rid = row["rid"]
    with paused(env, ["verb", "clean", "--undo", rid], "family-undo-locked") as first:
        second = undo(env, rid)
        listed = record(env)
        if second.returncode != 1 or "another Undo of it is still running" not in second.stderr or listed["canRestore"]:
            raise RuntimeError(f"a second Undo was not refused while the first held the lock: {second} {listed}")
        if moved.exists():
            raise RuntimeError("the refused Undo moved a member")
        output, errors = first.communicate(timeout=timeout)
    if first.returncode != 0 or missing(inodes):
        raise RuntimeError(f"the first Undo did not put back the family: {output}{errors}")
    third = undo(env, rid)
    if third.returncode != 1 or "already restored" not in third.stderr or lock_file(home, rid).exists():
        raise RuntimeError(f"a later Undo did not find the record restored, or the lock file stayed: {third}")
    # Eight at once, unpaused: exactly one moves the family back, and no member is lost or written over.
    home, inodes, env, row, moved = crashed_after_first("undo-race-free")
    children = [subprocess.Popen([tool, "verb", "clean", "--undo", row["rid"]], env=env, stdout=subprocess.PIPE,
                                 stderr=subprocess.PIPE, text=True) for _ in range(8)]
    results = [(c.wait(timeout=timeout), c.communicate()[1]) for c in children]
    ok = [r for r in results if r[0] == 0]
    others = [r for r in results if r[0] != 0]
    if len(ok) != 1 or any("still running" not in e and "already restored" not in e for _, e in others):
        raise RuntimeError(f"racing Undos did not give one success and clean refusals: {results}")
    if missing(inodes) or record(env)["state"] != "restored":
        raise RuntimeError(f"racing Undos lost a member: {missing(inodes)}")


def scoped_lock():
    """A running family clean holds back only the Undo of its own record."""
    home, inodes, env = fixture("scoped-lock")
    run(env, "verb", "clean", str(next(iter(inodes))))
    first = record(env)
    root = next(iter(inodes)).parent
    old = time.time() - 30 * 86400
    later = [root / f"undo-family-{0x200000 + i:06x}" for i in range(5)]
    for member in later:
        member.mkdir()
        os.utime(member, (old, old))
    later_inodes = {member: member.stat().st_ino for member in later}
    run(env, "scan")
    with paused_clean(env, later_inodes, "after-member-move") as child:
        if not record(env, first["rid"])["canRestore"]:
            raise RuntimeError("the finished clean is not offered for Undo while another family clean runs")
        result = undo(env, first["rid"])
        if result.returncode != 0 or missing(inodes):
            raise RuntimeError(f"Undo of a finished clean was refused while another family clean ran: {result}")
        child.communicate(timeout=timeout)
    if len(missing(later_inodes)) != len(later_inodes):
        raise RuntimeError("the later clean did not finish after the other Undo")


def lock_removed():
    """The lock file removed during a live clean: an Undo may then run, and the clean moves no further member."""
    home, inodes, env = fixture("lock-removed")
    with paused_clean(env, inodes, "after-member-move") as child:
        row = record(env)
        lock_file(home, row["rid"]).unlink()
        undo(env, row["rid"], check=True)
        output, errors = child.communicate(timeout=timeout)
    if missing(inodes):
        raise RuntimeError(f"members left after the Undo while the clean ran: {missing(inodes)}\n{output}{errors}")
    if "undo lock was removed" not in output + errors + json.dumps(record(env)):
        raise RuntimeError(f"the clean did not say it stopped for the removed lock\n{output}{errors}")
    if any(Path(row["payload"]["held"]["to"]).iterdir()):
        raise RuntimeError("the clean moved members after its lock was removed")


def damaged(where):
    """Issue #340: the listing and the Undo of a pending family ask one question of a damaged record."""
    home, inodes, env, row, moved = crashed_after_first(f"damaged-{where}")
    with sqlite3.connect(home / "minmacs.sqlite") as db:
        (text,) = db.execute("SELECT body FROM rows WHERE tbl = 'undo' AND rid = ? ORDER BY row DESC LIMIT 1", (row["rid"],)).fetchone()
        body = json.loads(text)
        if where == "outside":
            body["payload"]["removal"] = "no dictionary"
        else:
            body["payload"]["held"]["memberVol"] = 7
        db.execute("INSERT INTO rows (rid, tbl, expert, subject, state, at, body) SELECT rid, tbl, expert, subject, state, at, ? "
                   "FROM rows WHERE tbl = 'undo' AND rid = ? ORDER BY row DESC LIMIT 1", (json.dumps(body), row["rid"]))
    listed = record(env)
    result = undo(env, row["rid"])
    if where == "outside":
        if not listed["canRestore"] or result.returncode != 0 or missing(inodes):
            raise RuntimeError(f"damage outside the member list held back the Undo it lists: {listed['canRestore']} {result}")
    elif listed["canRestore"] or result.returncode != 1 or "damaged" not in result.stderr or "has not finished" in result.stderr:
        raise RuntimeError(f"a damaged member list was listed {listed['canRestore']} and refused with: {result}")


if case == "rejected-plan":
    rejected_plan()
elif case in ("rejected-finish", "crash"):
    interrupted_clean(case)
elif case == "gone-member":
    gone_member()
elif case == "deleted-from-trash":
    deleted_from_trash()
elif case == "taken-path":
    taken_path()
elif case == "undo-race":
    undo_race()
elif case == "scoped-lock":
    scoped_lock()
elif case == "lock-removed":
    lock_removed()
elif case in ("damaged-outside", "damaged-held"):
    damaged(case.split("-")[1])
else:
    raise ValueError(f"unknown case: {case}")
