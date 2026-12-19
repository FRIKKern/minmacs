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


def create(root, corrupt=False, scale=False, extra=False, history=None):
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
                   (rid, expert, "/"*3600 if scale and rid.startswith("closed") else rid,
                    status, timestamp, json.dumps(body)))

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
    def entry_for(source, dest):
        return dict(to=str(source), **{"from": str(dest)}, ino=source.stat().st_ino, dev=source.stat().st_dev)

    def listed(rid, entries):
        write(root/"core/trashed"/(rid+".json"), dict(items=entries))

    if history:
        putback = history in ("putback", "occupied-done")
        tree = root/"from/linked"
        head = git("-C", repo, "rev-parse", "HEAD")
        details = dict(worktree=dict(repo=str(repo), worktree=str(tree), head=head), trackedRecovery=["tracked"])
        git("-C", repo, "worktree", "add", "-q", "--detach", tree, head)
        recovery = root/"workforest/recovery"
        if not putback:
            first = recovery/"first.tracked/tracked"
            first.parent.mkdir(parents=True)
            os.link(tree/"tracked", first)
            git("-C", repo, "worktree", "remove", tree)
            record("first", "done", details, "remove", expert="workforest")
            git("-C", repo, "worktree", "add", "-q", "--detach", "--no-checkout", tree, head)
            git("-C", tree, "read-tree", head)
            os.link(first, tree/"tracked")
            record("first", "restored", details, "remove", expert="workforest")
        last = recovery/"last.tracked/tracked"
        last.parent.mkdir(parents=True)
        os.link(tree/"tracked", last)
        if putback:
            (repo/".git/info/exclude").write_text(".env\n")
            (tree/".env").write_text("saved before removal")
            ignored = recovery/"last"
            ignored.mkdir()
            shutil.copy2(tree/".env", ignored/".env")
            (tree/".env").write_text("edited after put-back")
            details["recovery"] = dict(dir=str(ignored), root=str(tree), saved=[".env"], skipped=[])
            status = "failed" if history == "putback" else "done"
            record("last", status, details, "remove", expert="workforest")
        else:
            git("-C", repo, "worktree", "remove", tree)
            record("last", "done", details, "remove", expert="workforest")
        assert last.stat().st_nlink == 2
        if history == "external":
            os.link(last, root/"unknown")

    if extra or scale:
        tree = root/"from/wrapped"
        head = git("-C", repo, "rev-parse", "HEAD")
        git("-C", repo, "worktree", "add", "-q", "--detach", tree, head)
        tracked = root/"workforest/recovery/w-tree.tracked/tracked"
        tracked.parent.mkdir(parents=True)
        os.link(tree/"tracked", tracked)
        with (tree/"tracked").open("ab") as descriptor:
            git("-C", repo, "worktree", "remove", tree)
            descriptor.write(b"\0late write")
        tracked.chmod(0o640)
        sp.run(["/usr/bin/xattr", "-w", "fixture.late", "metadata", tracked], check=True, timeout=5)
        assert not tree.exists()
        recovery = root/"workforest/recovery/w-tree"
        recovery.mkdir()
        (recovery/".env").write_text("ignored")
        record("wrap", "done", dict(finishing=True), "wrapup", expert="core")
        record("w-tree", "done", dict(worktree=dict(repo=str(repo), worktree=str(tree), head=head),
               trackedRecovery=["tracked"], recovery=dict(dir=str(recovery), root=str(tree), saved=[".env"])),
               "remove", "wrap", "workforest")
        config = root/".Trash/config"
        config.write_text("config")
        cache = root/".Trash/modules"
        cache.mkdir()
        (cache/"package").write_text("cached")
        entries = [entry_for(config, tree/".env.local"), entry_for(cache, tree/"nested/node_modules")]
        listed("w-config", entries)
        record("w-config", "done", dict(trashed=entries), parent="wrap")

        holder = root/".Trash/holder"
        holder.mkdir()
        held = entry_for(holder, root/"from/holder")
        listed("held", [held])
        moved, unmoved = holder/"moved", root/"from/unmoved"
        moved.write_text("returned")
        unmoved.write_text("intact")
        members = [dict(name=f.name, ino=f.stat().st_ino) for f in (moved, unmoved)]
        record("held", "pending", dict(heldCheckpoint=True, held=dict(held, memberDev=held["dev"], members=members)))

        gone, kept = root/".Trash/gone", root/".Trash/survivor"
        gone.write_text("purged")
        kept.write_text("survived")
        entries = [entry_for(f, root/"from"/f.name) for f in (gone, kept)]
        listed("purge", [dict(entries[0], purged=timestamp+86400), entries[1]])
        gone.unlink()
        record("purge", "done", dict(trashed=entries))
    if scale:
        for i in range(4000):
            rid = "live%04d" % i
            f = root/".Trash"/rid
            f.write_bytes(rid.encode())
            entries = [entry_for(f, root/"from"/rid)]
            listed(rid, entries)
            record(rid, "done", dict(trashed=entries))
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
    result = sp.run(args, timeout=150, capture_output=True)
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


def refused(service, rid, request):
    ack = service.call("undo", dict(rid=rid, requestId=request))
    assert service.done(ack, "failed")["reason"] == "restore_refused"


# Refuse linked sidecars before SQLite ever sees the snapshot. Keep the
# original WAL-only transaction and every staged return untouched.
for suffix in ("-wal", "-shm"):
    for link in ("hard", "symbolic"):
        root = case(link+suffix)
        original, _ = create(root)
        sidecar = root/("minmacs.sqlite"+suffix)
        alias = root/"alias"
        if link == "hard":
            os.link(sidecar, alias)
        else:
            sidecar.rename(alias)
            sidecar.symlink_to(alias)
        migrate(root, 74)
        assert all(sha(p) == digest for p, digest in original.items())
        assert (root/"staged/a-old").exists() and not (root/"v2/migration.done").exists()

for history in ("repeat", "putback", "occupied-done", "external"):
    root = case(history)
    create(root, history=history)
    source = root/"workforest/recovery/last.tracked/tracked"
    target = root/"from/linked/tracked"
    saved = source.stat()
    if history == "occupied-done":
        migrate(root, 74)
        assert not (root/"v2/migrate-plan.ndjson").exists() and source.samefile(target)
        continue
    if history == "putback":
        live = target.with_name(".env")
        original = live.stat()
        ignored = root/"workforest/recovery/last/.env"
        recovered = root/"v2/returns/last/last.ignored/.env"
        saved_copy = ignored.stat()
        live.rename(root/"spare")
        live.symlink_to(root/"spare")
        migrate(root, 74)
        assert not (root/"v2/migrate-plan.ndjson").exists()
        (root/"spare").replace(live)
        os.link(ignored, root/"unknown")
        migrate(root, 74)
        assert not (root/"v2/migrate-plan.ndjson").exists()
        (root/"unknown").unlink()
    if history == "external":
        migrate(root, 74)
        assert not (root/"v2/migration.done").exists() and source.samefile(root/"unknown")
        continue
    migrate(root, 86, "post-done")
    moved = root/"v2/returns/last/last.tracked/tracked"
    assert not source.exists() and moved.stat().st_ino == saved.st_ino
    os.link(moved, root/"unknown")
    migrate(root, 74)
    assert not (root/"v2/migration.done").exists()
    (root/"unknown").unlink()
    if history == "putback":
        recovered.write_text("changed after migration")
        migrate(root, 74)
        assert not (root/"v2/migration.done").exists()
        recovered.write_text("saved before removal")
        os.utime(recovered, ns=(saved_copy.st_atime_ns, saved_copy.st_mtime_ns))
    if history == "repeat":
        # Keeping the total link count while moving one name outside the
        # recorded directories must not satisfy the sealed alias inventory.
        first = root/"workforest/recovery/first.tracked/tracked"
        first.rename(root/"unknown")
        assert moved.stat().st_nlink == 2
        migrate(root, 74)
        (root/"unknown").rename(first)
    migrate(root)
    if history == "putback":
        manifest = root/"v2/legacy-manifests/last"
        before = sha(manifest)
        migrate(root)
        assert sha(manifest) == before and not ignored.parent.exists()
        copy = next(i for i in json.loads(manifest.read_bytes())["items"] if i["kind"] == "copy")
        assert copy["source"] == str(recovered) and copy["destination"] == str(live)
        assert recovered.stat().st_ino == saved_copy.st_ino and recovered.read_text() == "saved before removal"
    with Service(root) as service:
        if history == "putback":
            refused(service, "last", "occupied")
            assert target.samefile(moved)
            assert live.stat().st_ino == original.st_ino and live.read_text() == "edited after put-back"
            assert recovered.read_text() == "saved before removal" and not (root/"v2/returns/last/.restored").exists()
        else:
            assert moved.samefile(first)
            os.link(moved, root/"unknown")
            refused(service, "last", "extra")
            assert not target.exists()
            (root/"unknown").unlink()
            service.done(service.call("undo", dict(rid="last", requestId="retry")), "restored")
            assert target.samefile(first) and target.stat().st_ino == saved.st_ino


def swap(path, spare):
    before = path.stat()
    path.rename(spare)
    if spare.is_dir():
        # Keep the original member inode so only the holder's identity changes.
        path.mkdir()
        (spare/"moved").rename(path/"moved")
        shutil.copystat(spare, path)
    else:
        shutil.copy2(spare, path)
        assert sha(path) == sha(spare)
    os.utime(path, ns=(before.st_atime_ns, before.st_mtime_ns))
    after = path.stat()
    assert (before.st_mtime_ns, before.st_mode) == (after.st_mtime_ns, after.st_mode)
    assert before.st_ino != after.st_ino


for name, rid in ((".Trash/kept", "trash"), (".Trash/holder", "held"),
                  (".Trash/holder/moved", "held"), ("from/unmoved", "held")):
    root = case("swap-"+Path(name).name)
    create(root, extra=True)
    state = root/"v2"
    migrate(root, 86, "post-index")
    path, spare = root/name, root/"spare"
    manifest = json.loads((state/"legacy-manifests"/rid).read_bytes())
    saved = manifest["witnesses"].get(str(path)) or next(i for i in manifest["items"] if i["source"] == str(path))
    st = path.stat()
    assert (saved["dev"], saved["ino"], saved["mode"]) == (st.st_dev, st.st_ino, st.st_mode)
    swap(path, spare)
    migrate(root, 74)
    assert not (state/"migration.done").exists()
    if path.is_dir():
        (path/"moved").rename(spare/"moved")
        path.rmdir()
    spare.replace(path)
    migrate(root)
    swap(path, spare)
    with Service(root) as service:
        refused(service, rid, "replacement")
    assert path.exists() and not (root/"from"/("trash" if rid == "trash" else "moved")).exists()
    assert not (state/"returns"/rid/".restored").exists()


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
for missing in ("from/unmoved", ".Trash/holder/moved", ".Trash/survivor", "workforest/recovery/w-tree.tracked/tracked"):
    root = case("absent-"+Path(missing).name)
    create(root, extra=True)
    (root/missing).unlink()
    migrate(root, 74)
    assert (root/"staged/a-old/0.kept").exists()

for step in ("inventory-checksum", "inventory", "inventory-verified", "prepared", "isolated", "committing", "post-move", "post-done", "post-index"):
    root = case(step)
    original, _ = create(root)
    state = root/"v2"
    migrate(root, 86, step)
    assert not (state/"migration.done").exists()
    plan = state/"migrate-plan.ndjson"
    if step == "inventory-checksum":
        assert not plan.exists() and (state/".migrate-plan.pending").is_file()
        assert (root/"staged/a-old").exists()
        migrate(root)
        continue
    lines = plan.read_bytes().splitlines(keepends=True)
    assert hashlib.sha256(b"".join(lines[:-1])).hexdigest() == json.loads(lines[-1])["sha256"]
    records = [json.loads(line) for line in lines[:-1]]
    history = [row["body"] for row in records if "body" in row and row["rid"] == "a-old"]
    assert [b["state"] for b in history] == ["pending", "failed"]
    chain = next(r["chain"] for r in records if r.get("chain", {}).get("rid") == "a-old")
    assert "members" not in chain and chain["open"] and dict(rid="a-old-part", root="a-old") in records
    if step in ("inventory", "inventory-verified"):
        assert Path(chain["source"]).exists() and not Path(chain["destination"]).exists()
        plan.write_bytes(b"".join(lines[:-1]))
        migrate(root, 74)
        assert Path(chain["source"]).exists()
        plan.write_bytes(b"".join(lines))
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
tracked = root/"workforest/recovery/w-tree.tracked/tracked"
saved = tracked.stat()
unmoved = (root/"from/unmoved").stat()
migrate(root, 86, "inventory-verified")
plan = state/"migrate-plan.ndjson"
assert plan.stat().st_size > 256*1024*1024, plan.stat()
assert tracked.exists() and (root/"staged/a-old").exists() and not list((state/"journal").iterdir())
migrate(root, 86, "post-move")
assert not (root/"staged/a-old").exists()
assert b"unknown.fixture" in migrate(root)
assert not tracked.exists() and (state/"returns/wrap/w-tree.tracked/tracked").stat().st_ino == saved.st_ino
assert sum(p.stat().st_size for p in (state/"journal").iterdir()) < 2048
ring = sha(state/"telemetry.ring")
migrate(root)
assert sha(state/"telemetry.ring") == ring and all(sha(p) == old for p, old in db.items())
verify_points(state, reference)
assert (state/"returns/standalone/0.kept").exists() and (state/"archive/archive/0.kept").exists()
idx = state/"legacy-undo.idx"
good = idx.read_bytes()
assert len(good) == 42912*236, len(good)
open_roots = sum(good[i+232] and good[i+4:i+69] == good[i+69:i+134] for i in range(0, len(good), 236))
assert open_roots >= 4000
idx.write_bytes(good[:-1]+bytes([good[-1]^1]))
migrate(root, 74)
idx.write_bytes(good)
with Service(root) as service:
    assert service.inspect("jobs", id="a-old")[0]["canRestore"]
    first = service.call("inspect", dict(domain="returns", limit=100))
    assert first["nextCursor"] == len(first["rows"]) == 100
    last = service.call("inspect", dict(domain="returns", cursor=open_roots-1))
    assert last["revision"] == first["revision"] and last["nextCursor"] is None
    tail, = last["rows"]
    assert tail["mode"] == "migration" and tail["canRestore"]
    assert service.inspect("returns", id=tail["rid"]) == [tail]
    assert not service.inspect("returns", id="a-old-part")
    timings = []
    for rid in ["a-old", "standalone", "trash", "copy", "git", "w-config", "held", "purge",
                "live0000", "live2000", "live3999"] + ["sample%02d" % i for i in range(20)]:
        t = time.monotonic()
        ack = service.call("undo", dict(rid=rid, requestId="restore-"+rid))
        timings.append(1000*(time.monotonic()-t))
        service.done(ack, "restored")
        service.call("undo", dict(rid=rid, requestId="again-"+rid), "conflict")
    print("  42,912 rows, %d open chains, %d MiB plan, %d undo acks, p95 %.2f ms, max %.2f ms" %
          (open_roots, plan.stat().st_size//2**20, len(timings), sorted(timings)[-2], max(timings)), flush=True)
    assert max(timings) < 100
    assert (root/"from/a-old").read_bytes() == b"a-old\n"
    assert (root/"from/a-old").stat().st_mode & 0o777 == 0o640
    assert (root/"from/trash").read_text() == "from Trash"
    assert (root/"from/saved").read_text() == "recovery"
    assert (root/"from/nested/config").read_bytes() == b"nested\0data"
    assert (root/"from/tree/tracked").read_text() == "saved commit"
    assert (state/"returns/a-old/.restored").exists()
    assert not service.inspect("returns", id="a-old")
    assert service.call("inspect", dict(domain="returns", limit=1))["revision"] != first["revision"]
    tree = root/"from/wrapped"
    assert git("-C", tree, "rev-parse", "HEAD") == git("-C", root/"repo", "rev-parse", "HEAD")
    original = tree/"tracked"
    assert original.read_bytes() == b"saved commit\0late write"
    restored = original.stat()
    assert (restored.st_ino, restored.st_mode, restored.st_mtime_ns) == (saved.st_ino, saved.st_mode, saved.st_mtime_ns)
    assert sp.check_output(["/usr/bin/xattr", "-p", "fixture.late", original], timeout=5).strip() == b"metadata"
    assert (tree/".env").read_text() == "ignored" and (tree/".env.local").read_text() == "config"
    assert (tree/"nested/node_modules/package").read_text() == "cached"
    assert (root/"from/unmoved").stat().st_ino == unmoved.st_ino and (root/"from/unmoved").read_text() == "intact"
    assert (root/"from/moved").read_text() == "returned"
    assert (root/"from/survivor").read_text() == "survived" and not (root/"from/gone").exists()
    for rid in ("live0000", "live2000", "live3999"):
        assert (root/"from"/rid).read_text() == rid
with Service(root) as service:
    service.call("undo", dict(rid="a-old-part", requestId="twice"), "conflict")
