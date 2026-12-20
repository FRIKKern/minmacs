"""Count removal spellings, including in comments and strings, like test/act.sh.

NOT COVERED. A green scan only says that the spellings below occur where
scan.tsv says, as often as it says. The scan does not see:
- Unflagged `rm x` or `rm -- x`, or split arguments such as
  `execlp("rm","rm","-rf",…)` and `@[@"/usr/bin/env", @"rm", @"-rf", p]`.
- Git commands with options or prefixes such as `git -C x worktree remove`,
  `then git worktree remove`, `exec git worktree remove` or
  `/opt/homebrew/bin/git worktree remove`.
- Computed arguments such as `@[@"worktree", flag ? @"remove" : @"prune", wt]`.
- Other shell removals or commands assembled from variables and fragments.
- Removal through macros, function pointers (`unlink` without a parenthesis)
  or dynamic selectors (NSSelectorFromString, performSelector:).
- NSTask, Process, posix_spawn or system() with commands built from joined strings.
- Swift. A .swift file under Sources fails the scan as an unknown type; none
  exist today.
- Runtime safety. It checks spellings and counts, never what a call does.
"""
import os
import re
import stat
import sys
from collections import Counter
from pathlib import Path

# Include headers, the C actor, Objective-C++ and shell scripts. Other files
# under Sources fail unless explicitly skipped below (README prose and empty
# .gitkeep placeholders).
SUFFIXES = {".c", ".h", ".m", ".mm", ".sh"}
SKIPPED_SUFFIXES = {".md"}
SKIPPED_NAMES = {".gitkeep"}
# `remove(` is C stdio. The word boundary and the parenthesis keep selectors such
# as removeObject: and identifiers such as my_remove( out.
OPERATION = re.compile(r"removeItemAt\w*"
                       r"|(?:unlinkat|unlink|rmdir|removefileat|removefile|\bremove)(?=\s*\()"
                       r"|emptyTrash"
                       # Prefer the full flag cluster. Keep the original literal as a
                       # fallback even after a C escape such as \n or \t.
                       r"|(?<![\w.-])rm[ \t]+-(?P<flags>[diIPvWx]*[fRr][dfiIPRrvWx]*)(?![\w-])"
                       r"|rm -rf"
                       # A task can set its executable and arguments separately.
                       r'|(?<=")/bin/rm(?=")'
                       # Require a shell or string boundary to skip Git mentions in prose.
                       r"|(?:^|(?<=[\"';&|({]))[ \t]*(?:/usr/bin/)?git[ \t]+worktree[ \t]+"
                       r"(?P<command>remove|prune)(?=$|[\s\"';&|)])"
                       # Adjacent C or Objective-C arguments, including the actor's paired
                       # conditionals: o ? "worktree" : "rev-parse", o ? "remove" : "--verify".
                       r'|"worktree"\s*(?:,|:\s*"[^"\n]*"\s*,\s*\w+\s*\?)'
                       r'\s*@?"(?P<verb>remove|prune)"',
                       re.M)
# MinMacs definitions and closing braces start in column one. Keep the full
# Objective-C selector so two methods starting with runReserved: stay separate.
SCOPE = re.compile(r"^}|^([-+])\s*\([^)]+\)([^;{}]+)\{"
                   r"|^[a-zA-Z_][\w \t*<>]*?[\s*](\w+)\s*\([^;{}]*\)\s*\{", re.M)


def operation(hit):
    if hit["flags"]:
        return "rm -" + hit["flags"]
    if hit["command"]:
        return "git worktree " + hit["command"]
    if hit["verb"]:
        return "git worktree " + hit["verb"] + " (argv)"
    return hit.group()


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
        for name in sorted(files):
            path = Path(folder) / name
            if path.suffix in SUFFIXES:
                yield str(path.relative_to(root)), read(path)
            elif path.suffix not in SKIPPED_SUFFIXES and name not in SKIPPED_NAMES:
                sys.exit(f"unknown source type: {path.relative_to(root)}")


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
            op = operation(hit)
            key = path, function, op
            counts[key] += 1
            if counts[key] > expected.get(key, 0):
                line = text.count("\n", 0, hit.start()) + 1
                sys.exit(f"unexpected removal: {path}:{line} {function} {op} #{counts[key]}")
    if not files:
        sys.exit("no source files scanned")
    # Sources has removal calls. Seeing none means the pattern or the tree broke,
    # whatever the allowlist says.
    if not counts:
        sys.exit(f"no removal matches in {files} source files")
    for key, count in expected.items():
        if counts[key] != count:
            sys.exit(f"stale allowance: {' '.join(key)} expected {count}, saw {counts[key]}")
    print(f"reviewed {sum(counts.values())} matches in {len({k[0] for k in counts})} of {files} source files")


if __name__ == "__main__":
    try:
        scan(Path(sys.argv[1]), allowlist(Path(sys.argv[2])))
    except (OSError, UnicodeError) as error:
        sys.exit(f"unreadable input: {error}")
