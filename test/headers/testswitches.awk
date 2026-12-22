# Issue #132: a switch named for a test, any "..._TEST...", "..._STAGE...", "..._FAKE..." or "..._FORCE..." string,
# is read only in a check's own build, inside #ifdef MM_TESTS or #if defined(MM_TESTS). Prints file:line:name for each
# such string outside that branch. "MM_TESTS" itself, the name of the build flag, is not a switch. The switches
# that are only for tests but whose names do not say so are listed by name in BEGIN, as the quoted string itself.
BEGIN { n_named = split("MINMACS_AWAY_SECONDS MM_WORKER_IDLE MINMACS_AUTOMATION_ANSWER", named, " ") }
FNR == 1 { depth = 0; tests = 0 }
/^[ \t]*#[ \t]*if/ {
    depth++
    on[depth] = $0 ~ /^[ \t]*#[ \t]*ifdef[ \t]+MM_TESTS([ \t]|$)/ || $0 ~ /^[ \t]*#[ \t]*if[ \t]+defined[ \t]*\([ \t]*MM_TESTS[ \t]*\)/
    if (on[depth]) tests++
    next
}
/^[ \t]*#[ \t]*(else|elif)/ { if (on[depth]) { tests--; on[depth] = 0 } next }
/^[ \t]*#[ \t]*endif/ { if (on[depth]) tests--; on[depth] = 0; if (depth > 0) depth--; next }
tests == 0 {
    line = $0
    while (match(line, /"[A-Z][A-Z0-9_]*(_(TEST|STAGE|FAKE|FORCE)[A-Z0-9_]*|(TEST|STAGE|FAKE|FORCE)_[A-Z0-9_]*)"/)) {
        name = substr(line, RSTART + 1, RLENGTH - 2)
        if (name != "MM_TESTS") print FILENAME ":" FNR ":" name
        line = substr(line, RSTART + RLENGTH)
    }
    for (i = 1; i <= n_named; i++) if (index($0, "\"" named[i] "\"")) print FILENAME ":" FNR ":" named[i]
}
