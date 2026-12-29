"""Wrap Up listener. Restore runs this same command and registers the new instance."""
import os
import runpy
import socket
import subprocess

worktree = os.environ.get("WU_GUARD_WORKTREE")
if worktree:
    os.chdir(worktree)
else:
    subprocess.run(
        [os.environ["WU_REGISTER_TOOL"], "register-spawned", str(os.getpid())],
        check=True,
    )
# http.server looks up its address's name after bind and before listen. On a CI runner where a start took about 35
# seconds, Restore rightly gave up on it after 30. The fixture needs no name, so it asks for none.
socket.getfqdn = lambda name="": name
runpy.run_module("http.server", run_name="__main__", alter_sys=True)
