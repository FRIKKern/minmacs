"""Verify the candidate and print its peer list for separate administrator review."""
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys

app = Path(sys.argv[1])
contents = app / "Contents"
base = "no.guerrilla.minmacs"
helpers = {"minmacsd": "daemon", "minmacs-act": "act", "minmacs-probe": "probe",
           "minmacs-chain": "chain", "minmacs-events": "events",
           "minmacs-input": "input", "minmacs-receipt": "receipt"}


def check(condition, message):
    if not condition:
        raise SystemExit(message)


def run(*args):
    return subprocess.check_output(args, stderr=subprocess.STDOUT, text=True, timeout=30)


run("codesign", "--verify", "--deep", "--strict", app)
folder = contents / "Helpers"
check(not folder.is_symlink() and {p.name for p in folder.iterdir()} == helpers.keys(),
      "Unexpected or missing release helpers")
registry = contents / "Resources/registry"
for row in ("producers.tsv", "clutter/node-modules.json", "clutter/cargo-target.json",
            "agents/claude-code.json", "agents/codex.json"):
    check((registry / row).is_file() and not (registry / row).is_symlink(), f"Missing registry row {row}")

peers = []
for name, role in [*helpers.items(), ("MinMacs", "")]:
    path = folder / name if role else contents / "MacOS/MinMacs"
    check(path.is_file() and not path.is_symlink(), f"Invalid executable {name}")
    check(set(run("lipo", "-archs", path).split()) == {"arm64", "x86_64"}, f"Missing slice in {name}")
    identifier = base + ("." + role if role else "")
    for arch in ("arm64", "x86_64"):
        target = path if role else app
        info = run("codesign", "-dvvv", "--arch", arch, target)
        cdhash = re.search(r"^CDHash=([0-9a-f]{40})$", info, re.M)
        check(cdhash and "Identifier="+identifier in info.splitlines()
              and re.search(r"flags=0x[0-9a-f]+\([^)]*\bruntime\b", info),
              f"Invalid identity or missing hardened runtime on {name} ({arch})")
        if role:
            rights = subprocess.check_output(["codesign", "-d", "--arch", arch, "--entitlements", "-",
                                              "--xml", target], stderr=subprocess.DEVNULL, timeout=30)
            check(not rights or plistlib.loads(rights) == {}, f"Unexpected entitlements on {name}")
        if role in ("daemon", "act", ""):
            peers.append(dict(identifier=identifier, arch=arch, cdhash=cdhash[1]))
print(json.dumps(peers, indent=2))
