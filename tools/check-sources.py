"""Check both explicit Objective-C source lists without running the build."""
import difflib
import re
import sys
from pathlib import Path

build = Path("build.sh").read_text(encoding="utf-8")
sources = sorted(str(p) for p in Path("Sources").rglob("*.m") if p.is_file())
for path in sources:
    if any(c.isspace() for c in path):
        sys.exit(f"build.sh: whitespace in source path {path!r}")
for name in ("SOURCES", "ACTOR_SOURCES"):
    lists = re.findall(rf"^{name}='\n(.*?)^'$", build, re.MULTILINE | re.DOTALL)
    if len(lists) != 1:
        sys.exit(f"build.sh: expected one {name} list")
    listed = lists[0].splitlines()
    # Only the week series constants are shared with the migration actor.
    expected = [p for p in sources if p == "Sources/Core/Graph/MMHistoryWeek.m"
                or p.startswith("Sources/Actor/") == (name == "ACTOR_SOURCES")]
    if listed != expected:
        for line in difflib.unified_diff(listed, expected, f"build.sh {name}", "Sources/**/*.m", lineterm=""):
            print(line, file=sys.stderr)
        sys.exit(f"build.sh: list every {name} Objective-C source exactly once in sorted order")
    print(f"build.sh: {len(expected)} Objective-C sources match {name}")
