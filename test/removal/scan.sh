#!/bin/bash
# Text only. Neither the fixtures nor any part of MinMacs is built or run.
# A green scan covers spellings and counts only. See "NOT COVERED" at the top
# of scan.py: rm -f in strings, git worktree remove/prune, macros, function
# pointers, dynamic selectors, joined NSTask/system commands, Swift, runtime.
set -euo pipefail
cd "$(dirname "$0")/../.."

scan() { python3 -I test/removal/scan.py "$@"; }
scan Sources test/removal/scan.tsv

# Give each control its own source root. An unrelated error must not count
# as a rejection, e.g. a missing file cannot prove that stale entries fail.
fx=$(mktemp -d test/removal/scan.XXXXXXXX)
trap 'rm -rf -- "$fx"' EXIT
mkdir -p "$fx/review/Core/Review" "$fx/actor/Actor" "$fx/empty" "$fx/unreadable" "$fx/stale" "$fx/extra" "$fx/moved" \
    "$fx/include/Actor" "$fx/swift/Shell" "$fx/zero" "$fx/stdio" "$fx/at" "$fx/lookalike/Docs"
: >"$fx/none.tsv"
reject() {
    local result
    if result=$(scan "$fx/$1" "$fx/$2.tsv" 2>&1); then
        echo "FAIL: accepted $1 ($result)" >&2
        exit 1
    fi
    if [[ "$result" != "$3" ]]; then
        echo "FAIL: $1 failed for the wrong reason ($result)" >&2
        exit 1
    fi
    echo "PASS: rejected $1 ($result)"
}

echo '// [manager removeItemAtPath:path error:nil];' >"$fx/review/Core/Review/Probe.m"
reject review none 'unexpected removal: Core/Review/Probe.m:1 <file> removeItemAtPath #1'

echo '// unlinkat(fd, name, 0);' >"$fx/actor/Actor/Probe.c"
reject actor none 'unexpected removal: Actor/Probe.c:1 <file> unlinkat #1'

reject empty none 'no source files scanned'

: >"$fx/unreadable/Probe.h"
chmod 000 "$fx/unreadable/Probe.h"
reject unreadable none "unreadable file: $fx/unreadable/Probe.h"

# One reviewed unlink keeps this tree above zero matches, so the stale
# removefile entry is what fails.
echo 'void probe(void) { /* unlink(x); */ }' >"$fx/stale/Probe.mm"
printf 'Probe.mm\tprobe\tunlink\t1\tFixture keeps one match.\nProbe.mm\tprobe\tremovefile\t1\tFixture expects one call.\n' >"$fx/stale.tsv"
reject stale stale 'stale allowance: Probe.mm probe removefile expected 1, saw 0'

printf 'Probe.mm\tprobe\tremovefile\t1\tFixture expects one call.\n' >"$fx/one.tsv"
echo 'void probe(void) { /* removefile(x); removefile(y); */ }' >"$fx/extra/Probe.mm"
reject extra one 'unexpected removal: Probe.mm:1 probe removefile #2'

echo 'void other(void) { /* removefile(x); */ }' >"$fx/moved/Probe.mm"
reject moved one 'unexpected removal: Probe.mm:1 other removefile #1'

# Unknown file types fail before their contents are read.
echo '// unlinkat(fd, name, 0);' >"$fx/include/Actor/Probe.inc"
reject include none 'unknown source type: Actor/Probe.inc'

echo 'unlinkat(fd, name, 0)' >"$fx/swift/Shell/Probe.swift"
reject swift none 'unknown source type: Shell/Probe.swift'

# Zero matches fail on their own, even with an empty allowlist.
echo 'void probe(void) {}' >"$fx/zero/Probe.c"
reject zero none 'no removal matches in 1 source files'

echo 'void probe(void) { remove(path); }' >"$fx/stdio/Probe.c"
reject stdio none 'unexpected removal: Probe.c:1 probe remove #1'

echo 'void probe(void) { removefileat(fd, path, state, 0); }' >"$fx/at/Probe.c"
reject at none 'unexpected removal: Probe.c:1 probe removefileat #1'

# Look-alike names and the skipped README and .gitkeep stay out of the count.
echo 'void probe(void) { [a removeObject:x]; [a removeAllObjects]; [self remove:x]; my_remove(b); xremove(c); unlinked(d); removed (e); unlink(f); }' >"$fx/lookalike/Probe.m"
echo 'remove(path); unlinkat(fd, name, 0);' >"$fx/lookalike/Docs/README.md"
: >"$fx/lookalike/Docs/.gitkeep"
printf 'Probe.m\tprobe\tunlink\t1\tFixture allows the one real call.\n' >"$fx/lookalike.tsv"
if ! result=$(scan "$fx/lookalike" "$fx/lookalike.tsv" 2>&1) \
        || [[ "$result" != 'reviewed 1 matches in 1 of 1 source files' ]]; then
    echo "FAIL: lookalike ($result)" >&2
    exit 1
fi
echo "PASS: accepted lookalike ($result)"
