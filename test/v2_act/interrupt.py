"""Crash real workers, then restart the daemon against the same fixture."""
import os
import subprocess as sp
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from reversible import Service, binary, digest, make, wait


def run(fault):
    root = binary.parent/("fail-%d-%s" % (os.getpid(), fault))
    state = root/"v2"
    _, (tree, other) = make(root)
    target = tree/".env"
    target.write_bytes(b"original")
    identity = target.stat().st_ino
    key = digest(digest(str(tree))[:32]+"/.env")[:32]
    undo = fault in ("restoring", "undo-moved", "saturated")
    if undo:
        with Service(root) as server:
            rid = server.done(server.call("act", server.plan(key)))["rid"]
        assert not target.exists()
    if fault == "saturated":
        sp.run([binary/"journal", state, rid], check=True, timeout=10)
        with Service(root) as server:
            recent = server.inspect("jobs")
            assert len(recent) >= 100 and not any(r.get("rid") == rid for r in recent)
            old, = server.inspect("returns", id=rid)
            assert old["rid"] == rid and old["mode"] == "reversible" and old["canRestore"]
            server.call("act", server.plan(digest(str(other))[:32]), "unavailable")
            target.write_bytes(b"occupied")
            for i in range(32):
                args = dict(rid=rid, requestId="refused%d" % i)
                ack = server.call("undo", args)
                assert server.done(ack, "failed")["reason"] == "restore_refused"
                assert server.call("undo", args) == ack
            assert not (state/"journal/5").exists() and target.read_bytes() == b"occupied"
            target.unlink()
            server.done(server.call("undo", dict(rid=rid, requestId="recover")), "restored")
            assert (state/"journal/5").stat().st_size > 0
    else:
        with Service(root, "approve", "--fault", fault) as server:
            if undo:
                server.call("undo", dict(rid=rid, requestId="interrupt"))
            else:
                ack = server.call("act", server.plan(key))
            if fault.startswith("journal-"):
                server.done(ack, "failed")
            else:
                wait(lambda: (state/"fault-hit").exists())
                assert (state/"fault-hit").read_text() == fault
        if fault == "trash-renamed":
            folder, = (state/"returns").iterdir()
            witness = (folder/"trash-list").read_bytes()
            saved = root/".Trash"/target.name
            assert not target.exists() and not (folder/"manifest").exists()
            with Service(root) as server:
                assert server.inspect("jobs", id="actor")[0]["reason"] == "reconcile_blocked"
                assert (folder/"trash-list").read_bytes() == witness
                assert not target.exists() and saved.stat().st_ino == identity and saved.read_bytes() == b"original"
            print("  blocked safely after Trash rename", flush=True)
            return
        if fault == "isolated":
            # Model an orphan after isolation. Nothing contacts either
            # service socket until startup alone has put the target back.
            folder, = (state/"returns").iterdir()
            q = root/".minmacs-quarantine"
            q.mkdir(mode=0o700)
            target.rename(q/folder.name)
        elif not undo and fault != "post-move":
            assert target.stat().st_ino == identity and target.read_bytes() == b"original"
        with Service(root) as server:
            if fault == "isolated":
                wait(target.exists)
            rows = server.inspect("jobs")
            assert not any(r.get("reason") == "reconcile_blocked" for r in rows), rows
            if fault in ("post-move", "restoring"):
                row = next(r for r in rows if r.get("canRestore"))
                server.done(server.call("undo", dict(rid=row["rid"], requestId="retry")), "restored")
            if undo:
                server.call("undo", dict(rid=rid, requestId="again"), "conflict")
    assert target.stat().st_ino == identity and target.read_bytes() == b"original"
    print("  restarted", fault, flush=True)


for step in ("journal-write", "journal-sync", "prepared", "isolated", "committing", "trash-renamed", "post-move",
             "restoring", "undo-moved", "saturated"):
    run(step)
