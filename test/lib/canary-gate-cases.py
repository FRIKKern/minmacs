"""Fixture cases for the local gate of tools/canary.sh, run by test/provision.sh.

  python3 -I test/lib/canary-gate-cases.py <repository root>

The gate's two awk programs, read from tools/canary.sh itself, on fixture input, so nothing is built and no section
runs:
- gate_sections: the test sections the changed paths reach. Every test/<section>.sh but core and soak reaches its own
  section, m0 and the v2_* sections among them. A file in a folder of test/ that is no section (test/lib/, test/cli/,
  ...) reaches only sections that have a test/<section>.sh, and soak is never gated: ./test.sh fails a section it
  has no file for, and soak runs on its own;
- the flaky retry: the sections whose checks failed in gate.out, read from test.sh's "== <section>" lines. A FAIL in
  m0 or a v2_* section names that section, not the one before it, which would pass alone and let a real failure
  through as flaky.
Prints one line per case, "name<TAB>want<TAB>got", which provision.sh hands to check. Exits 0 when every case got what
it wants, 1 when one did not, and 2 when the programs could not be read or run.
Standard library only; runs on macOS's /usr/bin/python3 (3.9).
"""

import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(sys.argv[1]).resolve()
CANARY = (ROOT / "tools" / "canary.sh").read_text(encoding="utf-8")
SECTIONS = sorted(p.stem for p in (ROOT / "test").glob("*.sh") if p.stem not in ("core", "soak"))


def program(pattern, what):
    m = re.search(pattern, CANARY, re.DOTALL)
    if not m:
        sys.exit(f"canary-gate-cases: cannot find {what} in tools/canary.sh")
    return m.group(1)


GATE = program(r"gate_sections\(\) \{\n  changed \| awk '(.*?)'\n\}", "gate_sections' awk program")
RETRY = program(r"failed=\$\(LC_ALL=C awk '(.*?)' \"\$HOME_DIR/gate\.out\"", "the flaky retry's awk program")


def awk(prog, text):
    try:
        out = subprocess.run(["awk", prog], input=text, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True,
                             universal_newlines=True, env=dict(os.environ, LC_ALL="C"), cwd=ROOT).stdout
    except (subprocess.CalledProcessError, OSError) as error:
        sys.exit(f"canary-gate-cases: awk failed: {error}")
    return out


def gate(*paths):
    """The sections gate_sections names, sorted, with +render apart as the gate reads it."""
    words = awk(GATE, "".join(p + "\n" for p in paths)).replace("+render", " +render").split()
    return " ".join(sorted(w for w in words if w != "+render")) + (" +render" if "+render" in words else "")


def retry(log):
    """The failed sections the retry names, as canary.sh joins them after sort -u."""
    return " ".join(sorted(set(awk(RETRY, log).split())))


bad = 0


def emit(name, want, got):
    global bad
    bad += want != got
    print(f"{name}\t{want}\t{got}")


# gate_sections
emit("gate: test/m0.sh reaches m0", "m0", gate("test/m0.sh"))
emit("gate: test/v2_act.sh reaches v2_act", "v2_act", gate("test/v2_act.sh"))
emit("gate: a file in test/v2_ring/ reaches v2_ring", "v2_ring", gate("test/v2_ring/fixture.c"))
emit("gate: test/provision.sh reaches provision", "provision", gate("test/provision.sh"))
emit("gate: tools/canary.sh reaches provision", "provision", gate("tools/canary.sh"))
emit("gate: MMRegistry reaches know and minmacs", "know minmacs", gate("Sources/Core/Know/MMRegistry.m"))
emit("gate: nothing changed reaches nothing", "", gate())
missed = [s for s in SECTIONS if gate(f"test/{s}.sh") != s]
emit("gate: every test/<section>.sh but core and soak reaches its own section", "", " ".join(missed))
emit("gate: test/soak.sh reaches nothing: soak never runs in a gate", "", gate("test/soak.sh"))
emit("gate: a file in test/soak/ reaches nothing", "", gate("test/soak/agent.c"))
emit("gate: test/lib/canary-gate-cases.py reaches provision, not lib", "provision", gate("test/lib/canary-gate-cases.py"))
emit("gate: test/lib/ci-plan-cases.py reaches harness, not lib", "harness", gate("test/lib/ci-plan-cases.py"))
emit("gate: a file in test/cli/ reaches review, not cli", "review", gate("test/cli/check.sh"))
emit("gate: a file in test/privacy/ reaches review", "review", gate("test/privacy/check.sh"))
emit("gate: a file in test/headless/ reaches act, migrate and shell", "act migrate shell", gate("test/headless/x.sh"))
emit("gate: a file in test/senses-resilience/ reaches senses", "senses", gate("test/senses-resilience/check.sh"))
# Every file in test/ that is no section file: what it reaches is a section ./test.sh has a file for, never soak.
nosection = sorted({w for f in (ROOT / "test").rglob("*") if f.is_file()
                    for w in gate(f.relative_to(ROOT).as_posix()).split() if w != "+render" and w not in SECTIONS})
emit("gate: a file anywhere in test/ reaches only sections with a test/<section>.sh, never soak", "", " ".join(nosection))

# the flaky retry
emit("retry: a FAIL in v2_act after core names v2_act", "v2_act",
     retry("== core\n  ok    core: built\n== v2_act\n  FAIL  v2_act: a check got 1, want 0\n"))
emit("retry: a FAIL in m0 after unsized names m0, not unsized", "m0",
     retry("== unsized\n  ok    unsized: fine\n== m0\n  FAIL  m0: a check got 1, want 0\n"))
emit("retry: a FAIL in act names act", "act", retry("== core\n  ok    core: built\n== act\n  FAIL  act: x\n"))
emit("retry: failures in two sections name both", "act v2_pulse",
     retry("== act\n  FAIL  act: x\n== v2_pulse\n  ok    v2_pulse: y\n  FAIL  v2_pulse: z\n"))
emit("retry: no FAIL names nothing", "", retry("== core\n  ok    core: built\n== v2_act\n  ok    v2_act: fine\n"))
unread = [s for s in SECTIONS if retry(f"== core\n  ok    core: built\n== {s}\n  FAIL  {s}: x\n") != s]
emit("retry: a FAIL in every section but core and soak names that section", "", " ".join(unread))

sys.exit(1 if bad else 0)
