#!/bin/sh
# tools/build-tests.sh: compiles every test binary the sections in test/ build from Sources, with each section's own
# flags and file list, and runs none of them. A few minutes, so a change can be checked before it is pushed: a file
# list that links a source without the file defining a symbol it calls (as c02a5c0d did) fails here, not first in CI.
#
#   tools/build-tests.sh             every section
#   tools/build-tests.sh log window  only these sections
#   tools/build-tests.sh -j 2 ...    2 compiles at a time (default 6), for a Mac that does other work meanwhile
#
# How: for each test/<key>.sh but core it takes, up to each compile, the plain variable assignments (no redirection,
# pipe or command substitution but `$(cd "$MINMACS_HOME" && pwd -P)` and `$(find Sources ...)`), and each clang or
# $<x>_cc command with -o that names Sources. Nothing else of a section runs. Each compile writes its binary and its
# log into a temporary folder of this run, not where the section would. C fixtures, and compiles of files a section
# writes at run time, are left out. The compiles run -j at a time. Exit 0 when every one built, 1 when one failed (its log's last lines are
# printed), 2 for a usage or setup error. Nothing outside the temporary folder is written; it is removed at the end.
set -u
J=6
case "${1:-}" in
  (-j) J=${2:-}; shift 2 2>/dev/null || set -- ;;
  (-j*) J=${1#-j}; shift ;;
esac
case "$J" in (''|*[!0-9]*|0) echo "usage: tools/build-tests.sh [-j N] [section ...]" >&2; exit 2 ;; esac
cd "$(dirname "$0")/.." || exit 2
command -v python3 >/dev/null || { echo "build-tests: python3 is needed" >&2; exit 2; }
BT=$(mktemp -d "${TMPDIR:-/tmp}/mm-build-tests.XXXXXX") || exit 2
trap 'rm -rf "$BT"' EXIT INT TERM
mkdir -p "$BT/home" "$BT/jobs" "$BT/bin" "$BT/logs"

python3 -I - "$BT" "$@" <<'PY' || exit 2
import os, re, sys
bt, only = sys.argv[1], set(sys.argv[2:])
compile_re = re.compile(r'^\s*(\$\{?[a-z_]+_cc\}?|clang)\s')
assign_re = re.compile(r'^\s*(export\s+)?[A-Za-z_][A-Za-z0-9_]*=')
allowed = re.compile(r'\$\((cd "\$MINMACS_HOME" && pwd -P|find Sources[^)]*)\)')
keys = sorted(f[:-3] for f in os.listdir("test") if f.endswith(".sh") and f != "core.sh")
unknown = only - set(keys)
if unknown:
    sys.exit("build-tests: no section %s in test/" % ", ".join(sorted(unknown)))
jobs = 0
for key in keys:
    if only and key not in only:
        continue
    lines, cur = [], ""
    for l in open("test/%s.sh" % key).read().split("\n"):       # a line ending in \ goes on
        if l.endswith("\\"):
            cur += l[:-1] + " "
            continue
        lines.append(cur + l)
        cur = ""
    pre, n = [], 0
    for l in lines:
        s = l.strip()
        if compile_re.match(l) and re.search(r'\s-o\s', l) and "Sources" in l:
            n += 1
            name = "%s-%d" % (key, n)
            cmd = re.sub(r'(\s+\d?>>?\s*("[^"]*"|[^\s"]+))+(\s+2>&1)?\s*$', "", s)   # the section's own log: not here
            cmd = re.sub(r'\s-o\s+("[^"]*"|\S+)', ' -o "$BT/bin/%s"' % name, cmd, count=1)
            with open(os.path.join(bt, "jobs", name + ".sh"), "w") as out:
                out.write("cd %s || exit 2\nBT=%s; MINMACS_HOME=$BT/home; export MINMACS_HOME\n" % (repr(os.getcwd()), repr(bt)))
                out.write("\n".join(pre) + "\n" + cmd + "\n")
            jobs += 1
        elif assign_re.match(l) and not re.search(r'[`<>;|&]|\$\(', allowed.sub("", s)):
            pre.append(s)                                # a plain assignment: it runs nothing and writes nothing
if not jobs:
    sys.exit("build-tests: no compile found")
PY

ls "$BT/jobs" | sed 's/\.sh$//' | xargs -P "$J" -I{} sh -c '
  sh "$1/jobs/$2.sh" >"$1/logs/$2.log" 2>&1; r=$?
  if [ "$r" = 0 ]; then echo "ok    $2"
  elif grep -q "no such file or directory" "$1/logs/$2.log" && [ "$(grep -E "error: |Undefined symbols" "$1/logs/$2.log" | grep -vc "no such file or directory")" = 0 ]; then echo "skip  $2"
  else echo "FAIL  $2"; fi' _ "$BT" {} | sort >"$BT/result.txt"
cat "$BT/result.txt"
fails=$(grep -c '^FAIL' "$BT/result.txt")
for k in $(sed -n 's/^FAIL  //p' "$BT/result.txt"); do
  echo "== $k"; { grep -E 'error|Undefined|warning|referenced from|not found' "$BT/logs/$k.log" || tail -15 "$BT/logs/$k.log"; } | head -15
done
echo "$(grep -c '^ok' "$BT/result.txt") built, $fails failed, $(grep -c '^skip' "$BT/result.txt") left out"
[ "$fails" = 0 ]
