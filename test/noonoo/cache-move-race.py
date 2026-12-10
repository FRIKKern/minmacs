"""Swap an aged fixture after inspection and the Trash journal write."""
import os
from pathlib import Path
import select
import subprocess
import sys


tool, change, raw_path = sys.argv[1:]
path = Path(raw_path)
home = Path(os.environ["MINMACS_HOME"]).resolve(strict=True)
if not path.resolve(strict=True).is_relative_to(home):
    raise ValueError("replacement path is outside the fixture")

env = dict(os.environ, MINMACS_TEST_HOLD_TRASH="before-move")
with subprocess.Popen(
    [tool, "verb", "clean", str(path)],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env,
) as process:
    try:
        if not select.select([process.stdout], [], [], 15)[0]:
            raise RuntimeError("timed out waiting for the Trash move boundary")
        ready = process.stdout.readline()
        if ready != b"held\n":
            out, err = process.communicate(timeout=15)
            detail = (ready + out + err).decode(errors="replace").strip()
            raise RuntimeError(f"clean exited {process.returncode} before the Trash move boundary: {detail}")
        leaf = path / "SDK/module.pcm"
        original = {"item": path, "parent": path.parent, "descendant": leaf}[change]
        saved = original.with_name(original.name + ".saved")
        original.rename(saved)
        leaf.parent.mkdir(parents=True, exist_ok=True)
        leaf.write_text("replacement\n")
        out, err = process.communicate(timeout=15)
        saved_leaf = saved / leaf.relative_to(original)
        trash = home / "Trash"
        print(
            process.returncode,
            b"changed since MinMacs looked" in out + err,
            leaf.read_text() == "replacement\n" and saved_leaf.read_text() == "old fixture\n",
            not trash.exists() or not any(trash.iterdir()),
        )
    finally:
        if process.poll() is None:
            process.kill()
