"""Run the real restore CLI against the shell fixture, holding the listener until a FIFO tells it to bind."""

import contextlib
import json
import os
from pathlib import Path
import select
import shlex
import socket
import subprocess
import sys
import tempfile


def recv(fd, timeout=8):
    assert select.select([fd], [], [], timeout)[0], "fixture handshake timed out"
    data = os.read(fd, 256)
    assert data, "fixture closed its handshake"
    return data


def listen(folder, port):
    with (folder / "launches").open("a") as launches:
        print(os.getpid(), file=launches)
    with (folder / "commands").open("rb", buffering=0) as commands:
        with (folder / "events").open("wb", buffering=0) as events:
            events.write(b"started\n")
            if recv(commands.fileno(), timeout=40) != b"bind\n":
                return
            with socket.socket() as listener:
                listener.bind(("127.0.0.1", port))
                listener.listen(1)
                events.write(b"listening\n")
                recv(commands.fileno())
            events.write(b"finished\n")


def check(name, ok):
    print(f"undo restart: {name}\tyes\t{'yes' if ok else 'no'}", flush=True)


def run(env, *args, timeout=8):
    return subprocess.run([BINARY, *args], env=env, capture_output=True, text=True, timeout=timeout)


def seed(env, port, command, *mode):
    result = run(env, "_restart-record", str(port), command, *mode)
    assert result.returncode == 0, result.stderr
    return result.stdout.strip()


def record(env, rid):
    result = run(env, "restore", "--list", "--json")
    assert result.returncode == 0, result.stderr
    return next(row for row in json.loads(result.stdout)["records"] if row["rid"] == rid)


@contextlib.contextmanager
def process(env, *args):
    child = subprocess.Popen([BINARY, *args], env=env, stdout=subprocess.PIPE)
    try:
        yield child
    finally:
        if child.poll() is None:
            child.terminate()
        child.wait(timeout=8)
        child.stdout.close()


@contextlib.contextmanager
def server(env, *args):
    with process(env, "_serve", *args) as child:
        assert recv(child.stdout.fileno()).startswith(b"serving ")
        yield child


@contextlib.contextmanager
def setup(home):
    with tempfile.TemporaryDirectory(prefix="undo-", dir=home) as tmp:
        folder = Path(tmp)
        env = dict(os.environ, MINMACS_HOME=tmp)
        env.pop("MINMACS_COLD", None)
        for name in ("events", "commands"):
            os.mkfifo(folder / name, 0o600)
        events = os.open(folder / "events", os.O_RDWR)
        commands = os.open(folder / "commands", os.O_RDWR)
        with socket.socket() as reservation:
            reservation.bind(("127.0.0.1", 0))
            port = reservation.getsockname()[1]
        command = "exec " + shlex.join([sys.executable, __file__, "--listen", tmp, str(port)])
        try:
            yield folder, env, port, command, events, commands
        finally:
            os.close(commands)
            os.close(events)


def durability_and_socket(home):
    with setup(home) as (folder, env, port, command, events, commands):
        rid = seed(env, port, command)
        with server(env):
            with process(env, "restore", rid, "--json"):
                assert recv(events) == b"started\n"
                # Keep the command blocked until a real serial socket request and the record read both finish.
                status = run(env, "status", "--json")
                check("a serial status call answers during CLI restore",
                      status.returncode == 0 and json.loads(status.stdout)["app"])
                check("the CLI list shows the durable attempt starting",
                      record(env, rid).get("restartState") == "starting")
        with server(env, "recover") as replacement:
            os.write(commands, b"bind\n")
            assert recv(events) == b"listening\n"
            assert recv(replacement.stdout.fileno()) == b"restart recovery complete\n"
            check("a replacement Core completes the original launch",
                  record(env, rid)["state"] == "restored" and len((folder / "launches").read_text().splitlines()) == 1)
            os.write(commands, b"finish\n")
            assert recv(events) == b"finished\n"


def same_port(home):
    with setup(home) as (folder, env, port, command, events, commands):
        first = seed(env, port, command, "port-only")
        duplicate = folder / "duplicate"
        second = seed(env, port, "touch " + shlex.quote(str(duplicate)))
        with server(env):
            with process(env, "restore", first, "--json") as restoring:
                assert recv(events) == b"started\n"
                # The original launcher cannot bind until the request for the second record has answered.
                refused = run(env, "restore", second, "--json", timeout=40)
                body = json.loads(refused.stdout)["restored"][0]
                check("a port-only record blocks a competing record on the same port",
                      refused.returncode == 1 and "another restart is still running" in body["problem"]
                      and not duplicate.exists())
                assert restoring.wait(timeout=8) == 1
                check("the completed wait leaves a live expired attempt retryable",
                      record(env, first).get("restartState") == "expired")
                os.write(commands, b"bind\n")
                assert recv(events) == b"listening\n"
                check("a retry adopts a listener that bound after expiry",
                      run(env, "restore", first, "--json").returncode == 0
                      and record(env, first)["state"] == "restored"
                      and len((folder / "launches").read_text().splitlines()) == 1)
                os.write(commands, b"finish\n")
                assert recv(events) == b"finished\n"


if __name__ == "__main__":
    if sys.argv[1] == "--listen":
        listen(Path(sys.argv[2]), int(sys.argv[3]))
    else:
        BINARY = sys.argv[1]
        durability_and_socket(sys.argv[2])
        same_port(sys.argv[2])
