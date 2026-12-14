"""Issue #319: write to a file in a payload folder after the tree check and before the move, keeping its inode."""
import os
from pathlib import Path
import select
import subprocess
import sys


tool, raw_path, raw_leaf = sys.argv[1:]
path, leaf = Path(raw_path), Path(raw_leaf)
home = Path(os.environ["MINMACS_HOME"]).resolve(strict=True)
if not path.resolve(strict=True).is_relative_to(home) or not leaf.resolve(strict=True).is_relative_to(path.resolve()):
    raise ValueError("the payload or its file is outside the fixture")

env = dict(os.environ, MINMACS_TEST_HOLD_TRASH="after-match")
with subprocess.Popen(
    [tool, "verb", "clean", str(path)],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env,
) as process:
    try:
        if not select.select([process.stdout], [], [], 30)[0]:
            raise RuntimeError("timed out waiting for the tree check")
        ready = process.stdout.readline()
        if ready != b"held\n":
            out, err = process.communicate(timeout=30)
            detail = (ready + out + err).decode(errors="replace").strip()
            raise RuntimeError(f"clean exited {process.returncode} before the tree check: {detail}")
        inode = leaf.stat().st_ino
        with leaf.open("ab") as f:
            f.write(b"written by an updater\n")
        out, err = process.communicate(timeout=60)
        trash = home / "Trash" / path.name
        print(
            process.returncode,
            b"it changed while MinMacs checked whether it is in use" in out + err,
            leaf.stat().st_ino == inode and leaf.read_bytes().endswith(b"written by an updater\n"),
            not trash.exists(),
        )
    finally:
        if process.poll() is None:
            process.kill()
