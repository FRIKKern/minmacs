"""Wrap Up listener. Restore runs this same command and registers the new instance."""
import os
import runpy
import subprocess

worktree = os.environ.get("WU_GUARD_WORKTREE")
if worktree:
    os.chdir(worktree)
else:
    subprocess.run(
        [os.environ["WU_REGISTER_TOOL"], "register-spawned", str(os.getpid())],
        check=True,
    )
runpy.run_module("http.server", run_name="__main__", alter_sys=True)
