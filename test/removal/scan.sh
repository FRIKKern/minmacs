#!/bin/bash
# Text only. Neither the fixtures nor any part of MinMacs is built or run.
set -euo pipefail
cd "$(dirname "$0")/../.."

scan() { python3 -I test/removal/scan.py "$@"; }
scan Sources test/removal/scan.tsv

# Give each control its own source root. An unrelated error must not count
# as a rejection, e.g. a missing file cannot prove that stale entries fail.
fx=$(mktemp -d test/removal/scan.XXXXXXXX)
trap 'rm -rf -- "$fx"' EXIT
mkdir -p "$fx/review/Core/Review" "$fx/actor/Actor" "$fx/empty" "$fx/unreadable" "$fx/stale" "$fx/extra" "$fx/moved"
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

echo 'void probe(void) {}' >"$fx/stale/Probe.mm"
printf 'Probe.mm\tprobe\tremovefile\t1\tFixture expects one call.\n' >"$fx/one.tsv"
reject stale one 'stale allowance: Probe.mm probe removefile expected 1, saw 0'

echo 'void probe(void) { /* removefile(x); removefile(y); */ }' >"$fx/extra/Probe.mm"
reject extra one 'unexpected removal: Probe.mm:1 probe removefile #2'

echo 'void other(void) { /* removefile(x); */ }' >"$fx/moved/Probe.mm"
reject moved one 'unexpected removal: Probe.mm:1 other removefile #1'
