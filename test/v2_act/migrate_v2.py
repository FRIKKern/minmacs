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
from reversible import Service, binary, host, write


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


start = int(datetime.datetime(2026, 12, 5, tzinfo=datetime.timezone.utc).timestamp())


def create(root, corrupt):
    root.mkdir(mode=0o700)
    state = root/"v2"
    state.mkdir(mode=0o700)
    (state/"core.lock").write_text(host)
    (state/"core.lock").chmod(0o600)
    (root/"from").mkdir()
    db = sqlite3.connect(root/"writer")
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("PRAGMA wal_autocheckpoint=0")
    db.execute("create table rows(row integer primary key, rid text, tbl text, state text, at real, body text)")
    db.execute("create table points(series text, bucket integer, at real, value real)")
    db.commit()
    db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    for day in range(9):
        if day in (2, 6):
            continue
        ts = start + day*86400
        for hour in range(24):
            now = ts + hour*3600
            for series, value in (("core.memory.used", 123+hour), ("core.disk.free", 999-hour)):
                db.execute("insert into points values (?,?,?,?)", (series, now, now, value))
        for i in reversed(range(23)):
            db.execute("insert into points values (?,?,?,?)", ("noonoo.disk.k%02d" % i, ts, ts, i+day))
        db.execute("insert into points values ('noonoo.disk.-volume',?,?,?)", (ts, ts, 88888))
    for rid, status, age in (("old", "waiting", 52), ("recent", "done", 21), ("archive", "done", 38),
                             ("standalone", "done", 10)):
        db.execute("insert into rows(rid,tbl,state,at,body) values (?,'undo',?,?,?)",
                   (rid, status, int(time.time())-age*86400, "{}"))
        folder = root/("returns" if rid == "standalone" else "staged")/rid
        folder.mkdir(mode=0o700, parents=True)
        (folder/".minmacs").write_text(rid)
        item = folder/"0.kept"
        item.write_bytes((rid+"\n").encode())
        item.chmod(0o640)
        entry = {"from": str(root/"from"/rid), "part": rid+"-part", "dev": item.stat().st_dev,
                 "ino": item.stat().st_ino, "sha256": "f"*64 if corrupt else sha(item)}
        write(folder/".minmacs-items", {item.name: entry})
    db.commit()
    original = {}
    for suffix in ("", "-wal", "-shm"):
        target = root/("minmacs.sqlite"+suffix)
        shutil.copy2(root/("writer"+suffix), target)
        original[target] = sha(target)
    db.close()
    return original


def migrate(root, success):
    result = sp.run([binary/"minmacs-act-test", "migrate", "--root", root], timeout=30, capture_output=True)
    assert result.returncode == (0 if success else 74), result
    if success and result.stdout:
        assert json.loads(result.stdout)["archiveReclaimedBytes"] == 0


bad = binary.parent/("bad%d" % os.getpid())
create(bad, True)
migrate(bad, False)
assert (bad/"staged/old/0.kept").exists() and not (bad/"v2/migration.done").exists()
root = binary.parent/("upgrade%d" % os.getpid())
db = create(root, False)
state = root/"v2"
migrate(root, True)
ring = sha(state/"telemetry.ring")
migrate(root, True)
assert sha(state/"telemetry.ring") == ring and all(sha(p) == old for p, old in db.items())
sp.run([binary/"ringcheck", state, str(start)], timeout=5, check=True)
assert (state/"returns/standalone/0.kept").exists()
assert (state/"returns/recent/0.kept").exists() and (state/"archive/archive/0.kept").exists()
idx = state/"legacy-undo.idx"
good = idx.read_bytes()
idx.write_bytes(good[:-1]+bytes([good[-1]^1]))
migrate(root, False)
idx.write_bytes(good)
with Service(root) as service:
    service.inspect("jobs")
    args = dict(rid="old", requestId="first")
    service.done(service.call("undo", args), "restored")
    service.call("undo", dict(args, requestId="again"), "conflict")
    item = root/"from/old"
    assert item.read_bytes() == b"old\n" and item.stat().st_mode & 0o777 == 0o640
    assert (state/"returns/old/.restored").exists()
