"""Count removal spellings, including in comments and strings, like test/act.sh."""
import os
import re
import stat
import sys
from collections import Counter
from pathlib import Path

# README prose is not source. Include headers, the C actor and future Objective-C++.
SUFFIXES = {".c", ".h", ".m", ".mm"}
OPERATION = re.compile(r"removeItemAt\w*|(?:unlinkat|unlink|rmdir|removefile)(?=\s*\()|emptyTrash|rm -rf")
# MinMacs definitions and closing braces start in column one. Keep the full
# Objective-C selector so two methods starting with runReserved: stay separate.
SCOPE = re.compile(r"^}|^([-+])\s*\([^)]+\)([^;{}]+)\{"
                   r"|^[a-zA-Z_][\w \t*<>]*?[\s*](\w+)\s*\([^;{}]*\)\s*\{", re.M)


def read(path):
    mode = path.lstat().st_mode
    if not stat.S_ISREG(mode) or not mode & 0o444:
        sys.exit(f"unreadable file: {path}")
    return path.read_text(encoding="utf-8")


def allowlist(path):
    expected = {}
    for number, line in enumerate(read(path).splitlines(), 1):
        if line.startswith("#"):
            continue
        fields = line.split("\t")
        key = tuple(fields[:3])
        if (len(fields) != 5 or not all(s.strip() for s in fields) or key in expected
                or not re.fullmatch(r"[1-9][0-9]*", fields[3])):
            sys.exit(f"invalid or duplicate allowance: {path}:{number}")
        expected[key] = int(fields[3])
    return expected


def sources(root):
    # os.walk silently skips unreadable directories without an error callback.
    def fail(error):
        raise error

    for folder, dirs, files in os.walk(root, onerror=fail):
        mode = Path(folder).lstat().st_mode
        if not stat.S_ISDIR(mode) or not mode & 0o444:
            sys.exit(f"unreadable directory: {folder}")
        for name in dirs:
            if (Path(folder) / name).is_symlink():
                sys.exit(f"linked source directory: {folder}/{name}")
        for name in files:
            path = Path(folder) / name
            if path.suffix in SUFFIXES:
                yield str(path.relative_to(root)), read(path)


def scan(root, expected):
    counts = Counter()
    files = 0
    for path, text in sources(root):
        files += 1
        scopes = SCOPE.finditer(text)
        scope = next(scopes, None)
        function = "<file>"
        for hit in OPERATION.finditer(text):
            while scope and scope.start() < hit.start():
                sign, method, name = scope.groups()
                function = name or "<file>"
                if sign:
                    labels = re.findall(r"\w+:", method)
                    function = sign + ("".join(labels) or method.strip())
                scope = next(scopes, None)
            key = path, function, hit.group()
            counts[key] += 1
            if counts[key] > expected.get(key, 0):
                line = text.count("\n", 0, hit.start()) + 1
                sys.exit(f"unexpected removal: {path}:{line} {function} {hit.group()} #{counts[key]}")
    if not files:
        sys.exit("no source files scanned")
    for key, count in expected.items():
        if counts[key] != count:
            sys.exit(f"stale allowance: {' '.join(key)} expected {count}, saw {counts[key]}")
    print(f"reviewed {sum(counts.values())} matches in {len({k[0] for k in counts})} of {files} source files")


if __name__ == "__main__":
    try:
        scan(Path(sys.argv[1]), allowlist(Path(sys.argv[2])))
    except (OSError, UnicodeError) as error:
        sys.exit(f"unreadable input: {error}")
