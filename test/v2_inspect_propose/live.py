import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import time

here = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(here / "v2_probe"), str(here / "v2_pulse")]
from fixtures import make, digest, host, write
from contracts import contract, bind

root, port, mode = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
if mode == "github-create":
    repo, paths = make(root)
    tree = digest(str(paths[0]))[:32]
    owner = root / "v2/owners" / (tree+".json")
    data = json.loads(owner.read_text())
    write(root / "v2/receipts" / (tree+".json"),
          dict(repoId=data["repoId"], baseRefName="main", state="MERGED", headRefOid=data["targetOid"]))
    write(owner, dict(data, targetOid="", confirmedAt=0))
    sys.exit()
if mode == "create":
    repo, paths = make(root)
    (paths[1] / ".env").write_text("local")
    (root / "pilot-worktrees/unknown").mkdir()
    sys.exit()
state = root / "v2"
sock = str(state / "core.sock")


def until(fn, seconds=16):
    deadline = time.monotonic()+seconds
    while time.monotonic() < deadline:
        if fn():
            return
        time.sleep(.025)
    raise AssertionError("timeout: "+str(fn))


def frame(verb, args):
    raw = json.dumps(dict(v=1, id="fixture", execution_host_id=host, verb=verb, args=args)).encode()
    return struct.pack("!I", len(raw))+raw


until(lambda: (state / "system.pulse.v1.json").exists())
if mode == "stale":
    until(lambda: json.loads((state / "system.pulse.v1.json").read_bytes())["ts"] == 1000)
assert subprocess.check_output([port, "unix", sock], input=frame("pulse", {}), timeout=5)
client = socket.socket(socket.AF_UNIX)
client.settimeout(2)
client.connect(sock)
reader = client.makefile("rb")


def send(packet, error=None):
    client.sendall(packet)
    size, = struct.unpack("!I", reader.read(4))
    assert 0 < size <= 65536
    reply = json.loads(reader.read(size))
    assert reply["error"] == error and reply["ok"] == (not error), reply
    return reply["result"]


def inspect(domain, **kw):
    return send(frame("inspect", dict(domain=domain, **kw)))


def propose(ids, error=None, **kw):
    return send(frame("propose", dict(findingIds=ids, **kw)), error)


a = digest(str(root / "pilot-worktrees/pilot"))[:32]
b = digest(str(root / ".t3/worktrees/repo/linked"))[:32]
if mode == "github":
    def proof_state():
        rows = inspect("trees", id=a)["rows"]
        return rows[0]["reason"] if rows else None
    until(lambda: proof_state() == "github_pending")
    pending = propose([a], mode="permanent")
    assert not pending["targets"] and pending["pending"] == [dict(id=a, reason="github_pending")]
    until(lambda: proof_state() == "verified")
    assert propose([a], mode="permanent")["targets"][0]["id"] == a
    sys.exit()
if mode == "stale":
    propose([a], "stale")
    sys.exit()
until(lambda: list(root.glob("group-*")))
first = send(frame("pulse", {}))
for domain in ("disk", "trees", "ports", "agents", "history", "jobs", "staged"):
    assert set(inspect(domain)) == {"ageSec", "rows", "nextCursor"}
rows = inspect("trees")["rows"]
assert sorted(r["class"] for r in rows) == ["P", "R", "V"], (rows, inspect("jobs"))
assert inspect("staged", id="record-1")["rows"][0]["reason"] == "waiting"
page = inspect("trees", limit=1)
assert page["nextCursor"] == 1
assert inspect("trees", cursor=1)["rows"] == rows[1:]
assert inspect("trees", id=a)["rows"][0]["class"] == "P"
propose(["missing"], "invalid")
propose([a]*65, "invalid")
propose([a, a], "overlap")
propose([a], "invalid", mode="auto")
send(frame("inspect", {"domain": "trees", "limit": 101}), "invalid")
send(frame("inspect", {"domain": "wrong"}), "invalid")
raw = frame("propose", dict(findingIds=[a]))[4:].replace(b'"findingIds":', b'"mode":"permanent","mode":"reversible","findingIds":')
send(struct.pack("!I", len(raw))+raw, "invalid")
plan = propose([b, a])
assert plan["mode"] == "reversible" and len(plan["targets"]) == 2
bound = dict(host=host, run=first["run"], uid=os.getuid(), mode=plan["mode"], policyVersion=1,
             targets=plan["targets"], expiresAt=plan["expiresAtMonoMs"]//1000, planHash=plan["planHash"])
contract("plan.v1.json", json.dumps(bound).encode())
# Python's monotonic clock can exclude time asleep on Darwin.
bind(bound, int(time.clock_gettime(time.CLOCK_MONOTONIC)))
plan = propose([b, a], mode="permanent")
assert [t["id"] for t in plan["targets"]] == [a] and plan["rejected"][0]["id"] == b
unknown = next(r["id"] for r in rows if r["class"] == "V")
assert propose([unknown])["pending"] and propose([unknown])["planHash"] is None
for verb, args, budget, worst in (("inspect", {"domain": "trees"}, 20, 150),
                                 ("propose", {"findingIds": [a, b]}, 50, 500), ("pulse", {}, 10, 150)):
    packet = frame(verb, args)
    times = []
    for _ in range(1000):
        start = time.monotonic_ns()
        send(packet)
        times.append((time.monotonic_ns()-start)/1e6)
    times.sort()
    print("  %s p95 %.3f ms max %.3f ms" % (verb, times[949], times[-1]))
    assert times[949] < budget and times[-1] < worst
assert inspect("jobs")["rows"][0]["busy"]
until(lambda: inspect("jobs")["rows"][0]["pauseSec"] > 0)
jobs = inspect("jobs")["rows"][0]
assert jobs["failures"] == 3 and 880 <= jobs["pauseSec"] <= 900, jobs
groups = list(root.glob("group-*"))
assert len(groups) == 3
for group in groups:
    pgid, child, grandchild = map(int, group.read_text().split())
    assert pgid > 1 and child > 1 and grandchild > 1 and len({pgid, child, grandchild}) == 3
    try:
        os.killpg(pgid, 0)
        raise AssertionError("nonempty group")
    except ProcessLookupError:
        pass
second = send(frame("pulse", {}))
assert second["seq"] > first["seq"] and second["disk"]["reclaimMiB"] is not None
assert second["disk"]["retention"] and second["disk"]["reclaimDirty"]
contract("system.pulse.v1.json", json.dumps(second).encode())
contract("hud.state.v1.json", (state / "hud.state.json").read_bytes())
