"""Use PORT for socket probes, then benchmark the framed protocol on one live connection."""
import json
from pathlib import Path
import socket
import sqlite3
import stat
import struct
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
from contracts import contract

root, port, pid, reader, mode = sys.argv[1:]
root = Path(root)
state = root / "v2"
pulse = state / "system.pulse.v1.json"
hud = state / "hud.state.json"
sock = state / "core.sock"


def snapshot():
    raw = pulse.read_bytes()
    contract("system.pulse.v1.json", raw)
    return json.loads(raw)


def wait_for_new(seq, epoch):
    end = time.monotonic() + 16
    while time.monotonic() < end:
        if pulse.exists() and hud.exists() and sock.is_socket():
            data = snapshot()
            info = json.loads(hud.read_bytes())
            if ((data["epoch"], data["seq"]) > (epoch, seq)
                    and (info["epoch"], info["seq"]) == (data["epoch"], data["seq"])):
                return data
        time.sleep(.025)
    raise AssertionError("no new pulse")


def frame(raw):
    return struct.pack("!I", len(raw)) + raw


def send(request):
    raw = request if isinstance(request, bytes) else json.dumps(request).encode()
    answer = subprocess.check_output([port, "unix", str(sock)], input=frame(raw), timeout=4)
    assert len(answer) > 4 and struct.unpack("!I", answer[:4])[0] == len(answer) - 4
    parsed = json.loads(answer[4:])
    assert set(parsed) == {"v", "id", "run", "seq", "ok", "result", "error"}
    return parsed


if mode == "restart":
    old = json.loads((root / "old").read_bytes())
    new = wait_for_new(2**64, old["epoch"])
    assert new["epoch"] == old["epoch"] + 1 and old["run"] != new["run"] and old["host"] == new["host"]
    assert (state / (".mm-" + old["host"] + "-system.pulse.v1.json.tmp")).read_text() == "partial"
    assert (state / "other.tmp").read_text() == "unrelated"
    sys.exit()

first = wait_for_new(0, 0)
(root / "old").write_bytes(pulse.read_bytes())
assert first["ts"] == 1000 and first["epoch"] == 1
assert not list(state.glob(".mm-*.tmp"))
assert (state / "telemetry.ring").stat().st_size == 4194304
for path in [root, state, *state.iterdir()]:
    assert stat.S_IMODE(path.stat().st_mode) == (0o700 if path.is_dir() else 0o600), path

# Hold an exclusive SQLite transaction through the next real five-second tick.
db = sqlite3.connect(root / "log.sqlite")
db.execute("create table fixture (data blob)")
db.execute("insert into fixture values (zeroblob(33554432))")
db.commit()
db.execute("begin exclusive")
second = wait_for_new(first["seq"], first["epoch"])
assert second["ts"] == first["ts"] and second["run"] == first["run"] and second["cpuPct"] is not None
contract("hud.state.v1.json", hud.read_bytes())
assert json.loads(hud.read_bytes())["summary"]["quiet"]
subprocess.run([reader, str(state), second["host"], pid], check=True, timeout=10)
request = dict(v=1, id="test-1", verb="pulse", execution_host_id=second["host"], args={})
for bad in (dict(v=2), dict(id=False), dict(args=[]), dict(args={"unknown": 1}), dict(verb="erase"),
            dict(execution_host_id="other"), dict(extra=1)):
    reply = send({**request, **bad})
    assert reply["ok"] is False and reply["error"] == "invalid"
for bad in (b'{"v":1,' + json.dumps(request).encode()[1:], b'{"v":1,', b'\xff', b'{}'):
    assert send(bad)["ok"] is False

assert send(request)["ok"]
assert send(json.dumps(request).encode().ljust(65536))["ok"]
for length in (0, 65537):
    answer = subprocess.check_output([port, "unix", str(sock)], input=struct.pack("!I", length), timeout=4)
    assert answer == b""

# Measure the RPC itself. One request outstanding at a time, on one connection.
packet = frame(json.dumps(request).encode())
times = []
with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
    client.settimeout(3)
    client.connect(str(sock))
    with client.makefile("rb") as replies:
        for i in range(1000):
            start = time.monotonic_ns()
            client.sendall(packet)
            length, = struct.unpack("!I", replies.read(4))
            assert 0 < length <= 65536
            body = replies.read(length)
            times.append((time.monotonic_ns() - start) / 1e6)
            reply = json.loads(body)
            result = reply["result"]
            assert reply["ok"] and reply["id"] == request["id"] and reply["error"] is None
            assert result["run"] == reply["run"] == first["run"] and result["seq"] == reply["seq"]
            if i == 0:
                contract("system.pulse.v1.json", json.dumps(result).encode())
p95 = sorted(times)[949]
print("  pulse p95 %.3f ms (1000 framed round trips)" % p95)
assert p95 < 10
# Keep fifteen partial frames open. The sixteenth client still gets its answer,
# and a seventeenth one cannot displace any of the others.
from contextlib import ExitStack
with ExitStack() as stack:
    for i in range(15):
        partial = stack.enter_context(socket.socket(socket.AF_UNIX, socket.SOCK_STREAM))
        partial.settimeout(2)
        partial.connect(str(sock))
        partial.sendall(packet[:1])
    active = stack.enter_context(socket.socket(socket.AF_UNIX, socket.SOCK_STREAM))
    active.settimeout(2)
    active.connect(str(sock))
    active.sendall(packet)
    with active.makefile("rb") as replies:
        length, = struct.unpack("!I", replies.read(4))
        assert json.loads(replies.read(length))["ok"]
        extra = stack.enter_context(socket.socket(socket.AF_UNIX, socket.SOCK_STREAM))
        extra.settimeout(2)
        extra.connect(str(sock))
        try:
            assert extra.recv(1) == b""
        except ConnectionResetError:
            pass
        active.sendall(packet)
        length, = struct.unpack("!I", replies.read(4))
        assert json.loads(replies.read(length))["ok"]
db.rollback()
db.close()
