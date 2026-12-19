import hashlib
import json
import os
from pathlib import Path
import re
import struct
import subprocess as sp
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1]/"v2_probe"))
from fixtures import make, digest, host, write, git

binary, port = map(Path, sys.argv[1:3])


def wait(fn, timeout=22):
    end = time.monotonic()+timeout
    while time.monotonic() < end:
        result = fn()
        if result:
            return result
        time.sleep(.05)
    raise AssertionError("timeout waiting for "+str(fn))


def enrollment(executable):
    info = sp.check_output(["codesign", "-dvvv", executable], stderr=sp.STDOUT, text=True)
    return dict(identifier=re.search(r"^Identifier=(.+)", info, re.M)[1],
                arch="arm64", cdhash=re.search(r"^CDHash=(.+)", info, re.M)[1])


class Service:
    def __init__(self, root, decision="approve", *flags):
        self.root = root
        self.state = root/"v2"
        self.allow = root/"peers.json"
        self.peer = enrollment(port)
        self.daemon = enrollment(binary/"minmacsd-test")
        self.actor = enrollment(binary/"minmacs-act-test")
        self.enrolled = [self.daemon, self.actor, self.peer]
        assert [p["identifier"] for p in self.enrolled] == [
            "no.guerrilla.minmacs.daemon", "no.guerrilla.minmacs.act", "no.guerrilla.minmacs"]
        write(self.allow, self.enrolled)
        self.args = [binary/"minmacsd-test", "--root", root, "--fixture-idle", "--test-cdhash-file",
                     self.allow, "--test-la-decision", decision, *flags]

    def __enter__(self):
        # Restart the same actor state without the daemon's independent
        # 10/30/60-second restart backoff or a stale readiness signal.
        for name in ("starts", "system.pulse.v1.json"):
            (self.state/name).unlink(missing_ok=True)
        self.process = sp.Popen(self.args)
        wait(lambda: (self.state/"system.pulse.v1.json").is_file())
        # A pulse precedes reconciliation. In particular, validating thousands
        # of return markers can outlast the inventory worker's initial tick.
        # Do not send a request to wake the actor during startup recovery.
        if (self.state/"migration.done").is_file():
            wait(lambda: sp.run([port, "unix", self.state/"act.sock"], input=b"", timeout=5).returncode == 0)
        else:
            time.sleep(.9)
        return self

    def __exit__(self, *args):
        if self.process.poll() is None:
            self.process.terminate()
        self.process.wait(timeout=10)

    def call(self, verb, args, error=None, machine=host, duplicate=False, client=port):
        path = self.state/("act.sock" if verb in ("act", "undo") else "core.sock")
        data = json.dumps(dict(v=1, id="test", verb=verb, execution_host_id=machine, args=args)).encode()
        if duplicate:
            data = b'{"v":1,'+data[1:]
        packet = struct.pack("!I", len(data))+data
        raw = sp.check_output([client, "unix", path], input=packet, timeout=5)
        assert raw and len(raw) == 4+struct.unpack("!I", raw[:4])[0], (verb, raw)
        reply = json.loads(raw[4:])
        assert reply["ok"] == (not error) and reply["error"] == error, (verb, args, reply)
        return reply["result"]

    def inspect(self, domain, **kw):
        return self.call("inspect", dict(domain=domain, **kw))["rows"]

    def plan(self, target, mode="reversible"):
        # A target can fall outside the first 100 rows in oversized_preview.
        wait(lambda: any(r["id"] == target and r["class"] in ("P", "R")
                         for r in self.inspect("trees", id=target)))
        plan = self.call("propose", dict(mode=mode, findingIds=[target]))
        assert plan["planId"], plan
        return dict(planId=plan["planId"], planHash=plan["planHash"], reclaim=mode, requestId=target)

    def done(self, ack, status="done"):
        assert ack["status"] == "pending_approval"
        def result():
            rows = self.inspect("jobs", id=ack["jobId"])
            return rows and rows[0]["status"] != "pending_approval" and rows[0]
        row = wait(result)
        assert row["status"] == status, row
        return row


def fixture(index, kind, decision="approve", *flags):
    root = binary.parent/("case%d-%d" % (os.getpid(), index))
    repo, (tree, other) = make(root)
    target = digest(str(tree))[:32]
    outputs = {}
    if kind in ("P1", "P2", "interrupt"):
        folder = tree/"node_modules"
        folder.mkdir()
        for i in range(5 if kind == "P1" else 1):
            name = "output\n"+str(i)
            path = folder/name
            path.write_bytes(bytes([i])*(21*1024*1024 if kind == "P1" else 512))
            path.chmod(0o640)
            outputs[path] = (hashlib.sha256(path.read_bytes()).hexdigest(), path.stat().st_mtime_ns)
        chain = ""
        for path, (sha, _) in outputs.items():
            chain = digest(chain+":"+str(path.relative_to(tree))+":"+sha)
        write(root/"v2/producers"/(target+".json"), dict(producer="npm", recipe="npm-ci",
              directory="node_modules", pid=2147483646, startTime=1, outputs=chain))
        if kind == "P2":
            target = digest(target+"/node_modules")[:32]
        if kind == "interrupt":
            (root/"v2/interrupt-copy").touch()
    if kind == "R":
        (tree/".env").write_text("private fixture")
        target = digest(target+"/.env")[:32]
    with Service(root, decision, *flags) as service:
        if index == 0:
            parallel = service.plan(digest(str(other))[:32])
        q = service.plan(target)
        if kind in ("P1", "P2"):
            single = service.call("propose", dict(mode="permanent", findingIds=[target]))
            assert not single["planId"] and not single["planHash"] and not single["expiresAtMonoMs"], single
            service.call("act", dict(q, reclaim="permanent"), "invalid")
        assert (root/"v2/act.sock").stat().st_mode & 0o777 == 0o600
        if flags:
            service.call("act", q, "denied")
            assert tree.exists()
            return
        if index == 0:
            service.call("act", q, "invalid", machine="wrong")
            service.call("act", q, "invalid", duplicate=True)
            service.call("act", dict(q, reclaim="permanent"), "invalid")
            service.call("act", dict(q, extra=True), "invalid")
            service.call("act", dict(q, requestId=1), "invalid")
            service.call("act", dict(q, planHash=None), "invalid")
            service.call("act", dict(q, reclaim="automatic"), "invalid")
            # The peer is explicitly enrolled, but for the wrong role.
            wrong = binary/"wrong-peer"
            write(service.allow, [service.daemon, enrollment(wrong)])
            service.call("act", q, "denied", client=wrong)
            service.allow.unlink()
            service.call("act", q, "denied")
            write(service.allow, [service.daemon, service.actor, dict(service.peer, cdhash="0"*40)])
            service.call("act", q, "denied")
            write(service.allow, service.enrolled)
            service.allow.chmod(0o666)
            service.call("act", q, "denied")
            service.allow.chmod(0o600)
        start = time.monotonic()
        ack = service.call("act", q)
        elapsed = time.monotonic()-start
        assert elapsed <= .15, elapsed
        if index == 0:
            service.call("act", parallel, "busy")
            assert service.inspect("jobs", id=ack["jobId"])[0]["status"] == "pending_approval"
            pending, = service.inspect("jobs", id=q["requestId"])
            assert pending["jobId"] == ack["jobId"] and pending["requestId"] == q["requestId"]
        assert service.call("act", q) == ack
        service.call("act", dict(q, requestId="other"), "conflict")
        service.call("act", dict(q, planHash="f"*64), "conflict")
        if decision in ("cancel", "unavailable", "delay_cancel:100") or kind == "interrupt":
            row = service.done(ack, "failed")
            assert not row["canRestore"] and tree.exists() and all(p.exists() for p in outputs)
            return
        row = service.done(ack)
        removed = tree if kind == "P1" else tree/("node_modules" if kind == "P2" else ".env")
        assert row["canRestore"] and not removed.exists(), row
        assert row["beforeBytes"] > 0 and 0 < row["afterBytes"] < 2**64-1
        assert service.inspect("jobs", id=q["requestId"]) == [row]
        opened, = service.inspect("returns", id=row["rid"])
        assert opened == {k: row[k] for k in ("rid", "jobId", "mode", "status", "canRestore")}
        args = dict(rid=row["rid"], requestId="undo")
        if kind == "R":
            removed.write_text("occupied")
            service.done(service.call("undo", dict(args, requestId="occupied")), "failed")
            assert removed.read_text() == "occupied"
            removed.unlink()
        start = time.monotonic()
        undo_ack = service.call("undo", args)
        assert time.monotonic()-start <= .15
        assert service.call("undo", args) == undo_ack
        restored = service.done(undo_ack, "restored")
        assert service.inspect("jobs", id="undo") == [restored] and not restored["canRestore"]
        assert not service.inspect("returns", id=row["rid"])
        service.call("undo", dict(args, requestId="twice"), "conflict")
        assert removed.exists()
        if kind == "R":
            assert removed.read_text() == "private fixture"
        for path, (sha, mtime) in outputs.items():
            assert path.stat().st_mode & 0o777 == 0o640 and path.stat().st_mtime_ns == mtime
            assert hashlib.sha256(path.read_bytes()).hexdigest() == sha
        if kind == "P1":
            assert git("-C", tree, "status", "--porcelain") == ""
            assert git("-C", tree, "branch", "--show-current") == tree.name
    print("  verified", kind, decision, "ack", round(elapsed*1000), "ms", flush=True)


def late_enrollment():
    root = binary.parent/("late%d" % os.getpid())
    _, (tree, _) = make(root)
    service = Service(root)
    write(service.allow, [service.actor, service.peer])
    with service:
        blocked = [dict(id="actor", reason="daemon_unverified")]
        assert service.inspect("jobs", id="actor") == blocked
        assert not (service.state/"returns").exists()
        write(service.allow, service.enrolled)
        assert service.inspect("jobs", id="actor") == blocked
        service.call("act", service.plan(digest(str(tree))[:32]), "denied")
        assert tree.exists()
    with service:
        assert service.inspect("jobs", id="actor") == []
        assert (service.state/"returns").is_dir() and tree.exists()
        sp.run([binary/"hud-peer-check", service.state/"core.sock", service.state/"act.sock",
                service.allow], check=True, timeout=5)


def oversized_preview():
    root = binary.parent/("big%d" % os.getpid())
    _, trees = make(root)
    # Unregistered checkouts are protected. Their full paths alone exceed the cap.
    for i in range(300):
        (root/"pilot-worktrees"/(str(i)+"x"*220)).mkdir()
    with Service(root) as service:
        ids = [digest(str(t))[:32] for t in trees]
        wait(lambda: all(any(r["class"] == "P" for r in service.inspect("trees", id=k)) for k in ids))
        args = dict(mode="permanent", findingIds=ids)
        result = service.call("propose", args)
        assert result["truncated"] is True and result["reason"] == "preview_too_large", result
        assert result["limitBytes"] == 63000 and result["exclusionCount"] == 300 and result["targetCount"] == 2
        assert all(result[k] is None for k in ("planId", "planHash", "expiresAtMonoMs"))
        assert result["preview"] == result["targets"] == result["exclusions"] == []
        assert service.call("propose", args) == result
        assert service.plan(ids[0])["planId"] and all(t.exists() for t in trees)


if __name__ == "__main__":
    late_enrollment()
    oversized_preview()
    fixture(0, "R", "delay_approve:500")
    fixture(1, "P1")
    fixture(2, "P2")
    fixture(3, "interrupt")
    fixture(4, "R", "cancel")
    fixture(5, "R", "unavailable")
    fixture(6, "R", "approve", "--studio-stop")
    fixture(7, "R", "delay_cancel:100")
