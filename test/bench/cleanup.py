#!/usr/bin/env python3
"""Run the real harness with small fixtures to check cancellation and the cleanup boundary."""
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time


def check_cancel(root, env):
    # The handler records whether the fixture still exists when the worker gets TERM.
    # An alarm bounds the worker's lifetime even if the harness regresses.
    (root / "test/worker.py").write_text("""\
from pathlib import Path
import signal
import sys

fixture = Path(sys.argv[1])

def stop(*_):
    Path("stopped").write_text(str(fixture.is_dir()))
    sys.exit(0)

signal.signal(signal.SIGTERM, stop)
signal.alarm(30)
Path("ready").touch()
signal.pause()
""")
    (root / "test/cancel.sh").write_text("""\
section_tmp="$MINMACS_HOME/bench/run"
mkdir -p "$section_tmp"
run_section_child python3 -I test/worker.py "$section_tmp"
""")

    with (root / "cancel.log").open("w+") as log:
        child = subprocess.Popen(["./test.sh", "cancel"], cwd=root, env=env,
                                 stdout=log, stderr=subprocess.STDOUT)
        try:
            deadline = time.monotonic() + 20
            while not (root / "ready").exists():
                if child.poll() is not None or time.monotonic() >= deadline:
                    raise RuntimeError("fixture worker did not start")
                time.sleep(0.05)
            fixture = next((root / "tmp").glob("minmacs-test.*/bench/run"))
            start = time.monotonic()
            child.terminate()
            status = child.wait(timeout=5)
            elapsed = time.monotonic() - start
            if status != 143 or fixture.exists() or (root / "stopped").read_text() != "True":
                raise RuntimeError(f"expected status 143 and cleanup after the worker stopped, got {status}")
        except (RuntimeError, OSError, StopIteration, subprocess.TimeoutExpired):
            log.seek(0)
            print(log.read(), file=sys.stderr)
            raise
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()
    print(f"  info  bench cleanup: TERM stopped the worker and removed its fixture in {elapsed:.2f} s")


def check_symlink(root, env):
    outside = root / "outside"
    sentinel = outside / "run/sentinel"
    sentinel.parent.mkdir(parents=True)
    sentinel.write_text("keep")
    (root / "test/symlink.sh").write_text("""\
section_tmp="$MINMACS_HOME/bench/run"
ln -s "$ROOT/outside" "$MINMACS_HOME/bench"
""")
    result = subprocess.run(["./test.sh", "symlink"], cwd=root, env=env, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=20)
    if (result.returncode != 1 or "refused or failed to clean fixture" not in result.stdout
            or not sentinel.exists() or sentinel.read_text() != "keep"):
        raise RuntimeError(f"expected cleanup to refuse the parent symlink and preserve the sentinel\n{result.stdout}")
    print("  info  bench cleanup: refused the parent symlink and preserved the sentinel")


def main():
    with tempfile.TemporaryDirectory(prefix="cleanup-", dir=sys.argv[1]) as trial:
        root = Path(trial).resolve()
        (root / "test").mkdir()
        (root / "tmp").mkdir()
        for file in ("test.sh", "test/port.c", "test/realprefs.py"):
            shutil.copy2(file, root / file)
        (root / "test/core.sh").write_text(":\n")
        env = dict(os.environ, TMPDIR=str(root / "tmp"))
        check_cancel(root, env)
        check_symlink(root, env)


if __name__ == "__main__":
    main()
