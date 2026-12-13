"""Issue #319: change what the move's own use checks see, after the action's fresh checks said the payload is free.

payload-move-race.py <tool> <payload> <why> <command>: cleans <payload> and holds it at "after-match", after the fresh
inspect and the tree match and before the move-time use checks. Runs <command> with /bin/sh there, then lets the move
go on. Prints the exit status, whether the output says <why>, and whether the payload is in place and not in the Trash.
"""
import os
from pathlib import Path
import select
import subprocess
import sys


tool, raw_path, why, command = sys.argv[1:]
path = Path(raw_path)
home = Path(os.environ["MINMACS_HOME"]).resolve(strict=True)
if not path.resolve(strict=True).is_relative_to(home):
    raise ValueError("the payload is outside the fixture")

env = dict(os.environ, MINMACS_TEST_HOLD_TRASH="after-match")
with subprocess.Popen(
    [tool, "verb", "clean", str(path)],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env,
) as process:
    try:
        if not select.select([process.stdout], [], [], 30)[0]:
            raise RuntimeError("timed out waiting for the move's hold")
        ready = process.stdout.readline()
        if ready != b"held\n":
            out, err = process.communicate(timeout=30)
            detail = (ready + out + err).decode(errors="replace").strip()
            raise RuntimeError(f"clean exited {process.returncode} before the move's hold: {detail}")
        # A process the command leaves running must not hold this script's pipes: its output goes nowhere.
        changed = subprocess.run(["/bin/sh", "-c", command], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, timeout=30)
        if changed.returncode != 0:
            raise RuntimeError(f"the change at the hold exited {changed.returncode}")
        out, err = process.communicate(timeout=60)
        said = why.encode() in out + err
        if not said:
            sys.stderr.write((out + err).decode(errors="replace"))
        trash = home / "Trash" / path.name
        print(process.returncode, said, path.exists() and not trash.exists())
    finally:
        if process.poll() is None:
            process.kill()
