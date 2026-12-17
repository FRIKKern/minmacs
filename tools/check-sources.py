"""Check the app's explicit Objective-C source list without running the build."""
import difflib
import re
import sys
from pathlib import Path

build = Path("build.sh").read_text(encoding="utf-8")
lists = re.findall(r"^SOURCES='\n(.*?)^'$", build, re.MULTILINE | re.DOTALL)
if len(lists) != 1:
    sys.exit("build.sh: expected one SOURCES list")
listed = lists[0].splitlines()
sources = sorted(str(p) for p in Path("Sources").rglob("*.m") if p.is_file())
for path in sources:
    if any(c.isspace() for c in path):
        sys.exit(f"build.sh: whitespace in source path {path!r}")
if listed != sources:
    for line in difflib.unified_diff(listed, sources, "build.sh SOURCES", "Sources/**/*.m", lineterm=""):
        print(line, file=sys.stderr)
    sys.exit("build.sh: list every Objective-C source exactly once in sorted order")
print(f"build.sh: {len(sources)} Objective-C sources match SOURCES")
