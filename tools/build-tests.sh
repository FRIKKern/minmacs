#!/bin/sh
# tools/build-tests.sh: compiles every test binary the sections in test/ build from Sources, with each section's own
# flags and file list, and runs none of them. A few minutes, so a change can be checked before it is pushed: a file
# list that links a source without the file defining a symbol it calls (as c02a5c0d did) fails here, not first in CI.
#
#   tools/build-tests.sh             every section
#   tools/build-tests.sh log window  only these sections
#   tools/build-tests.sh -j 2 ...    2 compiles at a time (default 6), for a Mac that does other work meanwhile
#
# How: for each test/<key>.sh but core it takes each compile of Sources, `clang -fobjc-arc ...` or `$<x>_cc ...`
# with -o, also one that opens an `if`, and before it only the section's plain assignments: NAME=VALUE with nothing
# after it, a VALUE of one word or one quoted string, and no command substitution but `$(cd "$MINMACS_HOME" &&
# pwd -P)`, `$(uname -m)` and a `$(find Sources ... | LC_ALL=C sort)` with no other pipe or redirection and no
# -exec, -ok or -delete. A $<x>_cc is clang, and PATH, HOME, TMPDIR, IFS, DYLD_* and the like are never set. Lines
# inside a heredoc or a quoted string over several lines are not read. A compile with any other command
# substitution, a pipe, a `;` or a `&&` is refused, so no fixture runs.
# The actor fixtures also need their static C archive, built below.
# Fixture programs that link nothing of Sources are left out. Each compile
# writes its binary and its log into a temporary folder of this run, not where the section would. It fails on an
# error or on a warning, as the sections' "builds with no warnings" checks do. The compiles run -j at a time.
# Exit 0 when every one built, 1 when one failed (its log's lines are printed), 2 for a usage or setup error or a
# compile this script cannot read. Nothing outside the temporary folder is written, and it is removed at the end,
# also on INT or TERM, which stop the compiles of this run.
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
trap 'rm -rf "$BT"' EXIT
trap 'pkill -f "$BT" 2>/dev/null; rm -rf "$BT"; exit 130' INT TERM
mkdir -p "$BT/home" "$BT/jobs" "$BT/bin" "$BT/logs"

python3 -I - "$BT" "$@" <<'PY' || exit 2
import os, re, sys
bt, only = sys.argv[1], set(sys.argv[2:])
compile_re = re.compile(r'^\s*(if\s+)?(\$\{?[a-z_]+_cc\}?|clang\s+-fobjc-arc)\s')
assign_re = re.compile(r'^\s*(export\s+)?[A-Za-z_][A-Za-z0-9_]*=("(?:[^"\\`]|\\.)*"|\'[^\']*\'|[^\s"\'`;|&<>]*)\s*(#.*)?$')
allowed = re.compile(r'\$\((cd "\$MINMACS_HOME" && pwd -P|uname -m|find Sources[^()|<>;&`$]*\| LC_ALL=C sort)\)')
unsafe_name = re.compile(r'^\s*(export\s+)?(PATH|IFS|ENV|BASH_ENV|CDPATH|HOME|SHELL|TMPDIR|PS4|PROMPT_COMMAND|DYLD_\w*|LD_\w*)=')
heredoc = re.compile(r'<<-?\s*[\'"]?([A-Za-z_]+)[\'"]?')
def clean(s):
    for m in allowed.finditer(s):
        if re.search(r'\s-(exec|execdir|ok|okdir|delete)\b', m.group(0)):
            return None
    return allowed.sub("", s)
# The sections test.sh runs: ls test/*.sh, whose glob skips dotfiles, so an editor's lock .#git.sh (a link to nowhere)
# or an AppleDouble ._know.sh is no section here either.
keys = sorted(f[:-3] for f in os.listdir("test") if f.endswith(".sh") and not f.startswith(".") and f != "core.sh")
unknown = only - set(keys)
if unknown:
    sys.exit("build-tests: no section %s in test/" % ", ".join(sorted(unknown)))
jobs = 0
for key in keys:
    if only and key not in only:
        continue
    lines, cur, end, quoted = [], "", None, False
    for l in open("test/%s.sh" % key).read().split("\n"):
        if end is not None:                              # a heredoc body: data, not commands
            if l.strip() == end:
                end = None
            continue
        if quoted:                                       # inside a python3 -c "..." over several lines: data
            if re.match(r'^\s*"', l) or re.search(r'"\)?\s*$', l):
                quoted = False
            continue
        if re.search(r'\s-c\s+"\s*$', l):
            quoted = True
            continue
        if l.endswith("\\"):
            cur += l[:-1] + " "
            continue
        lines.append(cur + l)
        cur = ""
        m = heredoc.search(l)
        if m:
            end = m.group(1)
    pre, n = [], 0
    for l in lines:
        s = l.strip()
        if compile_re.match(l) and re.search(r'\s-o\s', l) and re.search(r'Sources|_cc\b|_cc\}', l):
            n += 1
            name = "%s-%d" % (key, n)
            cmd = re.sub(r'^if\s+', "", s)
            cmd = re.sub(r';\s*then\b.*$', "", cmd)
            cmd = re.sub(r'(\s+\d?>>?\s*("[^"]*"|[^\s"]+))+(\s+2>&1)?\s*$', "", cmd)   # the section's own log: not here
            rest = clean(cmd)
            if rest is None or re.search(r'\$\(|`|[;|&<>]', rest):
                sys.exit("build-tests: test/%s.sh has a compile this script does not run: %s" % (key, s[:120]))
            cmd = re.sub(r'\s-o\s+("[^"]*"|\S+)', ' -o "$BT/bin/%s"' % name, cmd, count=1)
            with open(os.path.join(bt, "jobs", name + ".sh"), "w") as out:
                out.write("cd %s || exit 2\nBT=%s; MINMACS_HOME=$BT/home; export MINMACS_HOME\n" % (repr(os.getcwd()), repr(bt)))
                out.write("\n".join(pre) + "\n")
                if key == "v2_act":
                    out.write('va_lib="$BT/libminmacs-act-test.a"\n')
                out.write(cmd + "\n")
            jobs += 1
        else:
            rest = clean(s)                              # the allowed $(...) out first, then the shape is checked
            if rest is not None and assign_re.match(rest) and "$(" not in rest and not unsafe_name.match(s):
                if re.match(r'^\s*(export\s+)?[a-z0-9_]*_cc=', s) and not re.match(r'^\s*(export\s+)?[a-z0-9_]*_cc="clang ', s):
                    sys.exit("build-tests: a compiler variable that is not clang: %s" % s[:120])
                pre.append(s)                            # a plain assignment: it runs nothing and writes nothing
if not jobs:
    sys.exit("build-tests: no compile found")
PY

if [ -f "$BT/jobs/v2_act-1.sh" ]; then
  . tools/actor-lib.sh
  mkdir "$BT/actor" || exit 2
  build_actor_lib "$BT/actor" "$BT/libminmacs-act-test.a" -std=c11 -D_DARWIN_C_SOURCE -ISources \
    -Wall -Wextra -Werror -mmacosx-version-min=14.0 -O2 -DMM_TEST_MODE=1 >"$BT/actor.log" 2>&1 &&
    ! grep -q 'warning:' "$BT/actor.log" || { cat "$BT/actor.log" >&2; exit 1; }
fi

ls "$BT/jobs" | sed 's/\.sh$//' | xargs -P "$J" -I{} sh -c '
  sh "$1/jobs/$2.sh" >"$1/logs/$2.log" 2>&1; r=$?
  if [ "$r" = 0 ] && ! grep -q "warning:" "$1/logs/$2.log"; then echo "ok    $2"; else echo "FAIL  $2"; fi' _ "$BT" {} | sort >"$BT/result.txt"
cat "$BT/result.txt"
jobs=$(ls "$BT/jobs" | grep -c .); done=$(grep -c . "$BT/result.txt"); fails=$(grep -c '^FAIL' "$BT/result.txt")
for k in $(sed -n 's/^FAIL  //p' "$BT/result.txt"); do
  echo "== $k"; { grep -E 'error|Undefined|warning|referenced from|not found|No such file' "$BT/logs/$k.log" || tail -15 "$BT/logs/$k.log"; } | head -15
done
echo "$(grep -c '^ok' "$BT/result.txt") built, $fails failed, of $jobs"
[ "$done" = "$jobs" ] || { echo "build-tests: $((jobs - done)) compiles gave no result" >&2; exit 2; }
[ "$fails" = 0 ] || exit 1
