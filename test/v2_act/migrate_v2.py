import datetime
import hashlib
import json
import os
import shutil
import sqlite3
import subprocess as sp
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from reversible import Service, binary, git, host, wait, write


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


start = int(datetime.datetime(2026, 12, 5, tzinfo=datetime.timezone.utc).timestamp())


def create(root, corrupt=False, scale=False):
    root.mkdir(mode=0o700)
    state = root/"v2"
    state.mkdir(mode=0o700)
    (state/"core.lock").write_text(host)
    (state/"core.lock").chmod(0o600)
    (root/"from").mkdir()
    db = sqlite3.connect(root/"writer")
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("PRAGMA wal_autocheckpoint=0")
    db.execute("create table rows(row integer primary key autoincrement, rid text not null, tbl text not null,"
               "expert text, subject text, state text, at real not null, body text)")
    db.execute("create table points(series text, bucket integer, at real, value real, primary key(series,bucket))")
    db.commit()
    db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    for day in range(9):
        if day in (2, 6):
            continue
        ts = start + day*86400
        for hour in range(24):
            now = ts + hour*3600
            for series, value, skip in (("core.memory.used", 123+hour, 3), ("core.disk.free", 999-hour, 5)):
                if hour != skip:
                    db.execute("insert into points values (?,?,?,?)", (series, now//3600, now+9, value))
        for i in reversed(range(23)):
            db.execute("insert into points values (?,?,?,?)", ("noonoo.disk.k%02d" % i, ts//86400, ts+300, i+day))
        db.execute("insert into points values ('noonoo.disk.-volume',?,?,?)", (ts//86400, ts, 88888))
    db.execute("insert into points values ('unknown.fixture',1,?,42)", (start,))
    reference = list(db.execute("select series, bucket, at, value from points order by series, bucket"))
    timestamp = int(time.time()) - 52*86400

    def record(rid, status, payload, kind="clutter", parent=None, expert="noonoo"):
        body = dict(rid=rid, expert=expert, kind=kind, subject=rid, at=timestamp, state=status,
                    payload=payload, freedBytes=0, by="person")
        if parent:
            body["parentRid"] = parent
        db.execute("insert into rows(rid,tbl,expert,subject,state,at,body) values (?,'undo',?,?,?,?,?)",
                   (rid, expert, rid, status, timestamp, json.dumps(body)))

    def staged(rid, status, standalone=False):
        part = rid if standalone else rid+"-part"
        folder = root/("returns" if standalone else "staged")/rid
        folder.mkdir(mode=0o700, parents=True)
        (folder/".minmacs").write_text(rid)
        (folder/".gitignore").write_text("*\n")
        item = folder/"0.kept"
        item.write_bytes((rid+"\n").encode())
        item.chmod(0o640)
        entry = {"from": str(root/"from"/rid), "dev": item.stat().st_dev, "ino": item.stat().st_ino}
        write(folder/".minmacs-items", {item.name: dict(entry, part=part, sha256="f"*64 if corrupt else sha(item))})
        if not standalone:
            record(rid, status, {"finishing": True}, "wrapup", expert="core")
        record(part, status, dict(staged=[dict(entry, to=str(item))], stagedIn=str(folder)),
               parent=None if standalone else rid)

    if not scale:
        record("a-old", "pending", {"owner": {"pid": 2147483646, "start": 1}}, "wrapup", expert="core")
    staged("a-old", "failed")
    staged("archive", "restored")
    staged("standalone", "done", True)
    if scale:
        for i in range(20):
            staged("sample%02d" % i, "done", True)
    item = root/".Trash/kept"
    item.parent.mkdir(mode=0o700)
    item.write_text("from Trash")
    entry = {"from": str(root/"from/trash"), "to": str(item), "dev": item.stat().st_dev, "ino": item.stat().st_ino}
    write(root/"core/trashed/trash.json", dict(items=[dict(entry, at=timestamp)]))
    record("trash", "done", dict(trashed=[entry]))
    folder = root/"noonoo/recovery/copy"
    folder.mkdir(parents=True)
    (folder/"saved").write_text("recovery")
    (folder/"nested").mkdir()
    (folder/"nested/config").write_bytes(b"nested\0data")
    record("copy", "failed", dict(recovery=dict(dir=str(folder), root=str(root/"from"), saved=["saved", "nested/config"], skipped=[])))
    repo = root/"repo"
    git("init", "-q", "-b", "main", repo)
    (repo/"tracked").write_text("saved commit")
    git("-C", repo, "add", ".")
    git("-C", repo, "commit", "-qm", "fixture")
    bundle = root/"workforest/bundles/git.bundle"
    bundle.parent.mkdir(parents=True)
    git("-C", repo, "bundle", "create", bundle, "HEAD")
    record("git", "failed", dict(bundle=dict(path=str(bundle), repo=str(repo), worktree=str(root/"from/tree"),
            head=git("-C", repo, "rev-parse", "HEAD"), commits=1)), "worktree", expert="workforest")
    if scale:
        count = db.execute("select count(*) from rows").fetchone()[0]
        for i in range(42912-count):
            record("closed%05d" % i, "restored", dict(movedBack=["fixture"]))
    db.commit()
    original = {}
    for suffix in ("", "-wal", "-shm"):
        target = root/("minmacs.sqlite"+suffix)
        shutil.copy2(root/("writer"+suffix), target)
        original[target] = sha(target)
    db.close()
    return original, reference


def migrate(root, code=0, fault=None):
    args = [binary/"minmacs-act-test", "migrate", "--root", root]
    if fault:
        args.extend(["--fault", fault])
    result = sp.run(args, timeout=60, capture_output=True)
    assert result.returncode == code, (root, fault, result)
    if not code:
        report = json.loads(result.stdout)
        assert report["archiveReclaimedBytes"] == 0
        assert report["archiveSnapshotBytes"] == sum(p.stat().st_size for p in
                                                      (root/"v2/archive/legacy-staging").iterdir()) > 0
    return result.stderr


def verify_points(state, reference):
    owners = sorted({s for s, *_ in reference if s.startswith("noonoo.disk.") and not s.endswith("-volume")})
    mapping = {s: i+1 for i, s in enumerate(owners)}
    assert len(mapping) == 23 and json.loads((state/"owner-map.json").read_bytes()) == mapping
    expected = []
    for s, bucket, at, value in reference:
        if s.startswith("unknown"):
            assert json.loads((state/"archive/unknown-series.json").read_bytes()) == [[s, bucket, at, value]]
        else:
            expected.append(f"{mapping.get(s, s)} {bucket*(3600 if s.startswith('core.') else 86400)} {int(value)}")
    actual = sp.check_output([binary/"ringcheck", state, str(start)], timeout=5, text=True)
    assert sorted(actual.splitlines()) == sorted(expected)


def case(name):
    return binary.parent/(name+str(os.getpid()))


bad = case("bad")
create(bad, True)
migrate(bad, 74)
assert (bad/"staged/a-old/0.kept").exists() and not (bad/"v2/migration.done").exists()
for missing in ("core/trashed/trash.json", "workforest/bundles/git.bundle", "noonoo/recovery/copy/saved"):
    root = case(Path(missing).stem)
    create(root)
    (root/missing).unlink()
    migrate(root, 74)
    assert (root/"staged/a-old/0.kept").is_file() and not (root/"v2/migration.done").exists()
for step in ("inventory", "prepared", "isolated", "committing", "post-move", "post-done", "post-index"):
    root = case(step)
    original, _ = create(root)
    state = root/"v2"
    migrate(root, 86, step)
    assert not (state/"migration.done").exists()
    plan = json.loads((state/"migrate-plan.json").read_bytes())
    history = [row["body"] for row in plan["rows"] if row["rid"] == "a-old"]
    assert [b["state"] for b in history] == ["pending", "failed"]
    chain = plan["chains"]["a-old"]
    assert chain["members"]["a-old-part"]["parentRid"] == "a-old" and chain["open"]
    if step in ("post-move", "post-done", "post-index"):
        assert not Path(chain["source"]).exists() and Path(chain["destination"]).exists()
    if step == "prepared":
        with Service(root) as service:
            assert service.inspect("jobs", id="actor")[0]["reason"] == "reconcile_blocked"
    if step == "post-index":
        assert (state/"legacy-undo.idx").exists()
    migrate(root)
    migrate(root)
    assert all(sha(p) == old for p, old in original.items())
    assert (state/"returns/a-old/0.kept").read_bytes() == b"a-old\n"
    assert list(state.rglob("minmacs.sqlite")) == [state/"archive/legacy-staging/minmacs.sqlite"]
    assert not list(state.glob("migration-*"))
    if step in ("post-done", "post-index"):
        fault = "restoring" if step == "post-done" else "undo-moved"
        with Service(root, "approve", "--fault", fault) as service:
            service.call("undo", dict(rid="a-old", requestId="interrupted"))
            wait(lambda: (state/"fault-hit").exists())
        with Service(root) as service:
            if fault == "restoring":
                service.done(service.call("undo", dict(rid="a-old", requestId="retry")), "restored")
            service.call("undo", dict(rid="a-old", requestId="repeat"), "conflict")
            assert (root/"from/a-old").read_bytes() == b"a-old\n"
for step in ("both", "digest"):
    root = case(step)
    create(root)
    migrate(root, 86, "post-move")
    if step == "both":
        shutil.copytree(root/"v2/returns/a-old", root/"staged/a-old")
    else:
        (root/"v2/returns/a-old/0.kept").write_text("changed")
    migrate(root, 74)
    assert not (root/"v2/migration.done").exists()

root = case("upgrade")
db, reference = create(root, scale=True)
state = root/"v2"
assert b"unknown.fixture" in migrate(root)
ring = sha(state/"telemetry.ring")
migrate(root)
assert sha(state/"telemetry.ring") == ring and all(sha(p) == old for p, old in db.items())
verify_points(state, reference)
assert (state/"returns/standalone/0.kept").exists() and (state/"archive/archive/0.kept").exists()
idx = state/"legacy-undo.idx"
good = idx.read_bytes()
assert len(good) == 42912*236, len(good)
idx.write_bytes(good[:-1]+bytes([good[-1]^1]))
migrate(root, 74)
idx.write_bytes(good)
with Service(root) as service:
    assert service.inspect("jobs", id="a-old")[0]["canRestore"]
    timings = []
    for rid in ["a-old", "standalone", "trash", "copy", "git"] + ["sample%02d" % i for i in range(20)]:
        t = time.monotonic()
        ack = service.call("undo", dict(rid=rid, requestId="restore-"+rid))
        timings.append(1000*(time.monotonic()-t))
        service.done(ack, "restored")
        service.call("undo", dict(rid=rid, requestId="again-"+rid), "conflict")
    print("  42,912 rows, %d undo acks, p95 %.2f ms, max %.2f ms" %
          (len(timings), sorted(timings)[-2], max(timings)), flush=True)
    assert max(timings) < 100
    assert (root/"from/a-old").read_bytes() == b"a-old\n"
    assert (root/"from/a-old").stat().st_mode & 0o777 == 0o640
    assert (root/"from/trash").read_text() == "from Trash"
    assert (root/"from/saved").read_text() == "recovery"
    assert (root/"from/nested/config").read_bytes() == b"nested\0data"
    assert (root/"from/tree/tracked").read_text() == "saved commit"
    assert (state/"returns/a-old/.restored").exists()
with Service(root) as service:
    service.call("undo", dict(rid="a-old-part", requestId="twice"), "conflict")
