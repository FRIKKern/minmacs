"""Swap a fixture at the Trash move boundary, after the inspection and journal write."""
import os
import pathlib
import select
import subprocess
import sys


tool, kind, raw_path = sys.argv[1:]
path = pathlib.Path(raw_path)
if not path.is_relative_to(os.environ["MINMACS_HOME"]):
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
        original = path if kind == "item" else path.parent
        saved = original.with_name(original.name + ".saved")
        original.rename(saved)
        if kind == "parent":
            original.mkdir()
        path.write_text("replacement\n")
        out, err = process.communicate(timeout=15)
        saved_item = saved if kind == "item" else saved / path.name
        print(
            process.returncode,
            b"changed before the move" in out + err,
            path.read_text() == "replacement\n",
            saved_item.read_text() == "old fixture\n",
            not (pathlib.Path(env["MINMACS_HOME"]) / "Trash" / path.name).exists(),
        )
    finally:
        if process.poll() is None:
            process.kill()
            process.wait()
