"""Check exactly one JSON document and the original decoded values."""

import json
import os
import subprocess
import sys


def output(argv, env=None):
    run = subprocess.run(argv, env=env, check=True, capture_output=True, timeout=30)
    assert not run.stderr, run.stderr
    assert run.stdout.endswith(b"\n"), run.stdout
    return run.stdout


special = 'quote " slash / backslash \\ emoji 😀 \u2028\u2029 '
if len(sys.argv) == 2:
    text = special + "".join(chr(i) for i in range(1, 32))
    env = dict(os.environ, MINMACS_COLD="1", MINMACS_UNATTENDED=text)
    assert json.loads(output([sys.argv[1], "unattended", "--json"], env))["env"] == text
else:
    fixture = sys.argv[2]
    text = special + "".join(chr(i) for i in range(32))
    direct = output([fixture, "direct"])
    assert json.loads(direct) == {
        text: ["ok", None, None, None, True, 0.25],
        "nested": {"text": text, "invalid": None},
    }
    assert b"\0" not in direct and json.loads(direct)[text][4] is True
    assert output([fixture, "buffer"]) == direct
    assert json.loads(output([fixture, "fragment"])) == text
