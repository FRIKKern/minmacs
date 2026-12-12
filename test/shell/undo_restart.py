"""Run the real restore CLI against the shell fixture, holding the listener until a FIFO tells it to bind."""

import contextlib
import errno
import json
import os
from pathlib import Path
import secrets
import select
import shlex
import signal
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time


def recv(fd, timeout=8):
    deadline = time.monotonic() + timeout
    line = bytearray()
    while not line.endswith(b"\n"):
        remaining = max(0, deadline - time.monotonic())
        assert select.select([fd], [], [], remaining)[0], "fixture handshake timed out"
        byte = os.read(fd, 1)
        assert byte, "fixture closed its handshake"
        line += byte
    return bytes(line)


def listen(folder, port):
    with (folder / "launches").open("a") as launches:
        print(os.getpid(), file=launches)
    # The signals this command was started with blocked, which exec carries over from its launcher.
    (folder / "sigmask").write_text(" ".join(sorted(str(int(s)) for s in signal.pthread_sigmask(signal.SIG_BLOCK, []))))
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
def process(env, *args, executable=None):
    child = subprocess.Popen([executable or BINARY, *args], env=env, stdout=subprocess.PIPE)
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
        with socket.socket(socket.AF_UNIX) as peer:
            peer.settimeout(8)
            peer.connect(str(Path(env["MINMACS_HOME"]) / "core.sock"))
            peer.sendall(b'{"verb":"ping"}\n')
            assert json.loads(recv(peer.fileno()))["pid"] == child.pid
        yield child


@contextlib.contextmanager
def listener_files(folder, port):
    for name in ("events", "commands"):
        os.mkfifo(folder / name, 0o600)
    events = os.open(folder / "events", os.O_RDWR)
    commands = os.open(folder / "commands", os.O_RDWR)
    command = "exec " + shlex.join([sys.executable, __file__, "--listen", str(folder), str(port)])
    try:
        yield command, events, commands
    finally:
        os.close(commands)
        os.close(events)


def fixture_port():
    # Stay below the system's ephemeral range and check both wildcard families, like the restart preflight.
    for _ in range(50):
        port = 20000 + secrets.randbelow(20000)
        with socket.socket() as ipv4, socket.socket(socket.AF_INET6) as ipv6:
            ipv6.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
            try:
                ipv4.bind(("0.0.0.0", port))
                ipv6.bind(("::", port))
            except OSError as error:
                if error.errno != errno.EADDRINUSE:
                    raise
            else:
                return port
    raise RuntimeError("could not reserve a private fixture port")


@contextlib.contextmanager
def setup(home, timeout=30):
    with tempfile.TemporaryDirectory(prefix="undo-", dir=home) as tmp:
        folder = Path(tmp)
        env = dict(os.environ, MINMACS_HOME=tmp, SHELL_RESTART_FIXTURE="1", SHELL_RESTART_TIMEOUT=str(timeout))
        env.pop("MINMACS_COLD", None)
        env.pop("WORKFOREST_HOME", None)
        port = fixture_port()
        with listener_files(folder, port) as (command, events, commands):
            yield folder, env, port, command, events, commands


def finish_listener(events, commands):
    os.write(commands, b"finish\n")
    assert recv(events) == b"finished\n"


def verify_socket(env, rid):
    status = run(env, "status", "--json")
    return status.returncode == 0 and json.loads(status.stdout)["app"] and record(env, rid).get("restartState") == "starting"


def git(env, *args):
    return subprocess.check_output(["/usr/bin/git", *args], env=env, text=True, stderr=subprocess.PIPE).strip()


@contextlib.contextmanager
def watch_exit(pid):
    assert isinstance(pid, int) and pid > 1
    change = select.kevent(pid, filter=select.KQ_FILTER_PROC, flags=select.KQ_EV_ADD | select.KQ_EV_ONESHOT,
                           fflags=select.KQ_NOTE_EXIT)
    with contextlib.closing(select.kqueue()) as queue:
        queue.control([change], 0, 0)
        yield queue


def set_attempt_fields(folder, rid, change):
    # This fixture is the only writer of these test rows. Add a new row just as the undo log does.
    with contextlib.closing(sqlite3.connect(folder / "minmacs.sqlite")) as db, db:
        row = db.execute("SELECT rid, tbl, expert, subject, state, at, body FROM rows WHERE rid = ? ORDER BY row DESC LIMIT 1",
                         (rid,)).fetchone()
        body = json.loads(row[-1])
        change(body["payload"]["restartAttempt"])
        db.execute("INSERT INTO rows (rid, tbl, expert, subject, state, at, body) VALUES (?, ?, ?, ?, ?, ?, ?)",
                   (*row[:-1], json.dumps(body)))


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
            finish_listener(events, commands)


def same_port(home):
    with setup(home, timeout=2) as (folder, env, port, command, events, commands):
        first = seed(env, port, command, "port-only")
        duplicate = folder / "duplicate"
        second = seed(env, port, "touch " + shlex.quote(str(duplicate)))
        with server(env):
            with process(env, "restore", first, "--json") as restoring:
                assert recv(events) == b"started\n"
                # The original launcher cannot bind until the request for the second record has answered.
                group = record(env, first)["restartGroup"]
                refused = run(env, "restore", second, "--json")
                problem = json.loads(refused.stdout)["restored"][0]["problem"]
                check("a port-only record blocks a competing record and names its group",
                      refused.returncode == 1 and "another restart is still running" in problem
                      and first in problem and f"process group {group}" in problem and not duplicate.exists())
                assert restoring.wait(timeout=8) == 1
                check("the completed wait leaves a live expired attempt retryable",
                      record(env, first).get("restartState") == "expired")
                os.write(commands, b"bind\n")
                assert recv(events) == b"listening\n"
                check("a retry adopts a listener that bound after expiry",
                      run(env, "restore", first, "--json").returncode == 0
                      and record(env, first)["state"] == "restored"
                      and len((folder / "launches").read_text().splitlines()) == 1)
                finish_listener(events, commands)


def resolved_restore(home, spelling):
    with setup(home) as (folder, env, port, command, events, commands):
        executable = None
        if spelling in ("trees", "worktrees", "workforest"):
            repo, tree = folder / "repo", folder / "restored-tree"
            git(env, "init", "-q", str(repo))
            git(env, "-C", str(repo), "-c", "user.name=Fixture", "-c", "user.email=fixture@example.com",
                "commit", "--allow-empty", "-qm", "fixture")
            head = git(env, "-C", str(repo), "rev-parse", "HEAD")
            rid = seed(env, port, command, "wrap-up", str(tree), str(repo), head)
            args = [spelling, "restore", str(tree), "--json"]
            if spelling == "workforest":
                executable = folder / "workforest"
                executable.symlink_to(BINARY)
                args.pop(0)
        else:
            rid = seed(env, port, command)
            executable = folder / "locohost"
            executable.symlink_to(BINARY)
            args = [spelling, rid if spelling == "restore" else str(port), "--json"]
        with server(env), process(env, *args, executable=executable) as restoring:
            assert recv(events) == b"started\n"
            label = " ".join(args[:-2]) if executable is None else f"{executable.name} {args[0]}"
            check(f"{label} leaves status and restore --list responsive", verify_socket(env, rid))
            os.write(commands, b"bind\n")
            assert recv(events) == b"listening\n"
            check(f"{label} completes the restore",
                  restoring.wait(timeout=8) == 0 and record(env, rid)["state"] == "restored"
                  and (spelling not in ("trees", "worktrees", "workforest") or tree.is_dir()))
            finish_listener(events, commands)


def release_reservation(home, cause):
    with setup(home, timeout=2) as (folder, env, port, command, events, commands):
        first = seed(env, port, command)
        lane = folder / "second"
        lane.mkdir()
        with listener_files(lane, port) as (other_command, other_events, other_commands):
            second = seed(env, port, other_command)
            with server(env), process(env, "restore", first, "--json") as restoring:
                assert recv(events) == b"started\n"
                group = record(env, first)["restartGroup"]
                with watch_exit(group) as exit_watch:
                    assert restoring.wait(timeout=8) == 1
                    if cause == "ceiling":
                        set_attempt_fields(folder, first, lambda attempt: attempt.update(deadline=attempt["deadline"] - 31))
                        assert record(env, first)["restartGroup"] == group
                    elif cause == "unreadable":
                        set_attempt_fields(folder, first, lambda attempt: attempt.update(boot="previous boot", deadline=attempt["deadline"] + 10))
                        check("an attempt from a previous boot shows as expired", record(env, first)["restartState"] == "expired")
                        set_attempt_fields(folder, first, lambda attempt: attempt.update(boot=None))
                        row = record(env, first)
                        check("a missing boot session shows an expired attempt", row["restartState"] == "expired" and "restartGroup" not in row)
                    else:
                        os.write(commands, b"abort\n")
                        assert exit_watch.control(None, 1, 8), "the original listener did not exit"
                    with process(env, "restore", second, "--json") as next_restore:
                        assert recv(other_events) == b"started\n"
                        if cause != "dead":
                            assert not exit_watch.control(None, 1, 0), "the original group must still be alive"
                        os.write(other_commands, b"bind\n")
                        assert recv(other_events) == b"listening\n"
                        check(f"the {cause} reservation lets another record use the port",
                              next_restore.wait(timeout=8) == 0 and record(env, second)["state"] == "restored")
                        finish_listener(other_events, other_commands)
                    if cause != "dead":
                        os.write(commands, b"abort\n")
                        assert exit_watch.control(None, 1, 8), "the original launcher did not exit"


def crash_before_release(home):
    with setup(home) as (folder, env, port, command, events, commands):
        rid = seed(env, port, command)
        with server(env, "hold-release") as core, process(env, "restore", rid, "--json"):
            assert recv(core.stdout.fileno()) == b"restart committed\n"
            group = record(env, rid)["restartGroup"]
            with watch_exit(group) as exit_watch:
                core.terminate()
                core.wait(timeout=8)
                assert exit_watch.control(None, 1, 8), "closing the gate should exit its waiting launcher"
        check("Core can die before release without running the saved command", not (folder / "launches").exists())
        with server(env, "recover") as replacement:
            assert recv(replacement.stdout.fileno()) == b"restart recovery complete\n"
            row = record(env, rid)
            check("startup settles the unreleased attempt as retryable",
                  row["state"] == "done" and row["restartState"] == "failed" and "restartGroup" not in row)
            with process(env, "restore", rid, "--json") as retry:
                assert recv(events) == b"started\n"
                os.write(commands, b"bind\n")
                assert recv(events) == b"listening\n"
                check("an explicit retry launches exactly once after the gate crash",
                      retry.wait(timeout=8) == 0 and len((folder / "launches").read_text().splitlines()) == 1)
                finish_listener(events, commands)


def signal_mask(home):
    # Core restores on a dispatch worker thread, which blocks SIGTERM and the other asynchronous signals.
    # The restarted command must start with none blocked, so a later Stop's SIGTERM ends it.
    with setup(home, timeout=2) as (folder, env, port, command, events, commands):
        rid = seed(env, port, command)
        with server(env), process(env, "restore", rid, "--json"):
            assert recv(events) == b"started\n"
            check("a restarted command starts with no signal blocked", (folder / "sigmask").read_text() == "")
            pid = int((folder / "launches").read_text().split()[0])
            # It waits up to 40 seconds for bind, so only SIGTERM can end it within this wait.
            with watch_exit(pid) as exit_watch:
                os.kill(pid, signal.SIGTERM)
                check("a restarted command ends on SIGTERM", bool(exit_watch.control(None, 1, 8)))


if __name__ == "__main__":
    if sys.argv[1] == "--listen":
        listen(Path(sys.argv[2]), int(sys.argv[3]))
    else:
        BINARY = sys.argv[1]
        durability_and_socket(sys.argv[2])
        same_port(sys.argv[2])
        for spelling in ("trees", "worktrees", "workforest", "restore", "restart"):
            resolved_restore(sys.argv[2], spelling)
        for cause in ("ceiling", "unreadable", "dead"):
            release_reservation(sys.argv[2], cause)
        crash_before_release(sys.argv[2])
        signal_mask(sys.argv[2])
