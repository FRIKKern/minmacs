#!/usr/bin/env python3
"""Exercise the real harness with disposable cancellation and path fixtures."""
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time


def prepare(root):
    (root / "test/lib").mkdir(parents=True)
    (root / "Sources/Core/Act").mkdir(parents=True)
    (root / "tools").mkdir()
    (root / "tmp").mkdir()
    for file in ("test.sh", "test/lib/fixtures.sh", "test/lib/no-browser.sh", "test/port.c", "Sources/Core/Act/MMTestSpawned.h", "test/realprefs.py", "tools/fixture-group.pl"):
        shutil.copy2(file, root / file)
    (root / "test/core.sh").write_text(":\n")
    env = dict(os.environ, TMPDIR=str(root / "tmp"))
    # The copy's cleanup stops every fixture group recorded where it looks: never the outer run's records.
    env.pop("MINMACS_FIXTURE_GROUPS", None)
    return env


def process_details(pid, field):
    return subprocess.run(["ps", "-p", str(pid), "-o", f"{field}="],
                          text=True, capture_output=True).stdout.strip()


def check_cancel(root, env, sig, during_launch=False, stubborn=False):
    worker = root / "test/worker.py"
    worker.write_text("""\
import os
from pathlib import Path
import signal
import subprocess
import sys
role, fixture, stubborn = sys.argv[1:]
fixture = Path(fixture)

def stop(*_):
    Path(role + ".stopped").write_text(str(fixture.is_dir()))
    sys.exit(0)

signal.signal(signal.SIGTERM, signal.SIG_IGN if role == "descendant" and stubborn == "True" else stop)
signal.alarm(25)
Path(role + ".pid.tmp").write_text(str(os.getpid()))
Path(role + ".pid.tmp").rename(role + ".pid")
if role == "worker":
    subprocess.Popen([sys.executable, __file__, "descendant", str(fixture), stubborn])
signal.pause()
""")
    (root / "test/cancel.sh").write_text(f"""\
section_tmp="$MINMACS_HOME/bench/run"
mkdir -p "$section_tmp"
run_section_child python3 -I "$ROOT/test/worker.py" worker "$section_tmp" {stubborn}
""")
    harness = root / "test.sh"
    script = harness.read_text()
    # Instrument the copy so the harness reports its id only after recording it.
    script, count = re.subn(r'^  (section_(?:child|pgid))=\$!$', lambda m: (
        m[0] + f'\n  printf "%s\\n" "${m[1]}" >"$ROOT/group.tmp"'
        '\n  mv "$ROOT/group.tmp" "$ROOT/group"'), script, flags=re.MULTILINE)
    if count != 1:
        raise RuntimeError("cannot locate the harness's process group registration")
    if during_launch:
        launch = '  "$@" &\n'
        if script.count(launch) != 1:
            raise RuntimeError("cannot locate the worker launch")
        script = script.replace(launch, launch + """\
  while [ ! -s "$ROOT/descendant.pid" ]; do sleep 0.05; done
  kill -TERM "$$"
""")
    harness.write_text(script)

    group = root / "group"
    pid_files = [root / "worker.pid", root / "descendant.pid"]
    with (root / "cancel.log").open("w+") as log:
        child = subprocess.Popen(["./test.sh", "cancel"], cwd=root, env=env, start_new_session=True,
                                 stdout=log, stderr=subprocess.STDOUT)
        try:
            start = time.monotonic()
            if not during_launch:
                deadline = start + 20
                while not all(path.exists() for path in [group, *pid_files]):
                    if child.poll() is not None or time.monotonic() >= deadline:
                        raise RuntimeError("fixture process group did not start")
                    time.sleep(0.05)
                child.send_signal(sig)
                start = time.monotonic()
            status = child.wait(timeout=20 if during_launch else 5)
            elapsed = time.monotonic() - start
            running = [path.name for path in pid_files
                       if (state := process_details(int(path.read_text()), "stat")) and not state.startswith("Z")]
            if running:
                raise RuntimeError(f"fixture processes survived {sig.name}: {', '.join(running)}")
            if (status != 128 + sig or list((root / "tmp").iterdir())
                    or group.read_text().strip() != pid_files[0].read_text()
                    or (root / "worker.stopped").read_text() != "True"
                    or (not stubborn and (root / "descendant.stopped").read_text() != "True")):
                raise RuntimeError(f"expected {128 + sig} and cleanup after the group stopped, got {status}")
        except (RuntimeError, OSError, subprocess.TimeoutExpired) as error:
            log.seek(0)
            raise RuntimeError(f"{error}\n{log.read()}") from error
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()
            # Only the disposable workers for this probe, even when testing a broken harness.
            for path in pid_files:
                if path.exists():
                    pid = int(path.read_text())
                    if str(worker) in process_details(pid, "command"):
                        try:
                            os.kill(pid, signal.SIGKILL)
                        except ProcessLookupError:
                            pass
    print(f"  info  bench cleanup: {sig.name} stopped the group and removed its fixture in {elapsed:.2f} s")


def check_symlink(root, env, missing=False):
    outside = root / "outside"
    sentinel = outside / "run/sentinel"
    sentinel.parent.mkdir(parents=True)
    sentinel.write_text("keep")
    leaf = "missing/run" if missing else "run"
    (root / "test/symlink.sh").write_text(f"""\
section_tmp="$MINMACS_HOME/bench/{leaf}"
ln -s "$ROOT/outside" "$MINMACS_HOME/bench"
""")
    result = subprocess.run(["./test.sh", "symlink"], cwd=root, env=env, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=20)
    if (result.returncode != 1 or "refused or failed to clean fixture" not in result.stdout
            or not sentinel.exists() or sentinel.read_text() != "keep"):
        raise RuntimeError(f"expected cleanup to refuse the parent symlink and preserve the sentinel\n{result.stdout}")
    print("  info  bench cleanup: refused the parent symlink and preserved the sentinel")


def check_tmpdir(root, env):
    safe = root / "safe"
    safe.mkdir()
    (root / "tmp-alias").symlink_to(safe, target_is_directory=True)
    env["TMPDIR"] = str(root / "tmp-alias")
    (root / "test/retarget.py").write_text("""\
from pathlib import Path
import sys

target = Path("outside") / Path(sys.argv[1]).name
sentinel = target / "bench/run/sentinel"
sentinel.parent.mkdir(parents=True)
sentinel.write_text("keep")
Path("safe").rename("original")
Path("safe").symlink_to(Path("outside").resolve(), target_is_directory=True)
""")
    (root / "test/retarget.sh").write_text("""\
section_tmp="$MINMACS_HOME/bench/run"
python3 -I test/retarget.py "$MINMACS_HOME" || exit 2
exit 0
""")
    result = subprocess.run(["./test.sh", "retarget"], cwd=root, env=env, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=20)
    sentinels = list((root / "outside").glob("*/bench/run/sentinel"))
    if (result.returncode != 1 or result.stdout.count("refused or failed to clean fixture") != 2
            or len(sentinels) != 1 or sentinels[0].read_text() != "keep"):
        raise RuntimeError(f"expected both cleanups to refuse the redirected TMPDIR\n{result.stdout}")
    print("  info  bench cleanup: final teardown refused the redirected TMPDIR and preserved the sentinel")


def main():
    probes = [
        ("launch-term", check_cancel, dict(sig=signal.SIGTERM, during_launch=True)),
        ("descendant-term", check_cancel, dict(sig=signal.SIGTERM)),
        ("descendant-int", check_cancel, dict(sig=signal.SIGINT, stubborn=True)),
        ("parent-link", check_symlink, {}),
        ("missing-under-link", check_symlink, dict(missing=True)),
        ("temp-root-link", check_tmpdir, {}),
    ]
    failed = False
    with tempfile.TemporaryDirectory(prefix="cleanup-", dir=sys.argv[1]) as trial:
        for name, check, options in probes:
            root = Path(trial).resolve() / name
            root.mkdir()
            try:
                check(root, prepare(root), **options)
            except (RuntimeError, OSError, subprocess.TimeoutExpired) as error:
                print(f"bench cleanup {name}: {error}", file=sys.stderr)
                failed = True
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
