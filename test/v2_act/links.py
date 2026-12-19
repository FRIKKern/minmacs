"""Check the universal release slices and this Mac's eager shared-cache closure."""
from pathlib import Path
import re
import subprocess as sp
import sys

root = Path(sys.argv[1])
actor = root / "minmacs-act"
archive = root / "libminmacs-act.a"
system = "/usr/lib/libSystem.B.dylib"
sqlite = "/usr/lib/libsqlite3.dylib"
runtime = {system, "/usr/lib/libobjc.A.dylib"}
allowed = runtime | {"/System/Library/Frameworks/%s.framework/Versions/%s/%s" % (name, version, name)
                     for name, version in (("CoreFoundation", "A"), ("Foundation", "C"),
                                           ("LocalAuthentication", "A"), ("Security", "A"))}


def run(*args):
    return sp.check_output(args, text=True, timeout=30)


def linked_images(*paths):
    return run("dyld_info", "-linked_dylibs", *paths)


def links(output):
    return re.findall(r"^[ \t]+((?:[\w-]+[ \t]+)*)(/\S+)$", output, re.M)


def closure(batch, linked):
    seen = set()
    while batch:
        output = linked(*sorted(batch))
        seen.update(batch)
        batch = {p for attrs, p in links(output) if attrs.strip() in ("", "re-export", "weak-link")} - seen
    return seen


def forbidden(images, *, apple_frameworks=False):
    # Apple's frameworks can pull in the shared-cache SQLite image. Only that
    # exact transitive path is exempt. Direct links, the runtime closure and
    # SQLite symbols in either actor slice or its archive remain forbidden.
    return sorted(p for p in images if re.search("AppKit|UserNotifications|sqlite", p, re.I)
                  and not (apple_frameworks and p == sqlite))


# Exercise the recursive guard even when this host has a clean shared cache.
graph = {"/actor": "  /bridge", "/bridge": "  weak-link "+sqlite, sqlite: "  /bridge"}
assert forbidden(closure({"/actor"}, graph.__getitem__)) == [sqlite]
assert forbidden({sqlite, "/other/libsqlite3.dylib"}, apple_frameworks=True) == ["/other/libsqlite3.dylib"]

batch = set()
for arch in ("arm64", "x86_64"):
    for binary, identifier in ((root / "MinMacs.app", "no.guerrilla.minmacs"),
                               (root / "minmacs-probe", "no.guerrilla.minmacs.probe"),
                               (actor, "no.guerrilla.minmacs.act"), (root / "minmacsd", "no.guerrilla.minmacs.daemon")):
        info = sp.check_output(["codesign", "-dvv", "--arch", arch, binary], stderr=sp.STDOUT, text=True)
        assert "runtime" in info and "Identifier="+identifier in info.splitlines(), info
    for binary in (actor, root / "minmacsd", root / "minmacs-probe"):
        sp.run(["codesign", "--verify", binary], check=True)
        assert "runtime" in sp.check_output(["codesign", "-dvv", "--arch", arch, binary],
                                             stderr=sp.STDOUT, text=True)
        direct = set(re.findall(r"^\s+(\S+)", run("otool", "-arch", arch, "-L", binary), re.M))
        dyld = run("dyld_info", "-arch", arch, "-linked_dylibs", binary)
        assert "["+arch+"]" in dyld and direct == {p for _, p in links(dyld)}, dyld
        assert system in direct and direct <= (allowed if binary == actor else {system}), direct
        batch.update(direct)
    linkmap = (root / f"minmacs-act-{arch}.map").read_text()
    assert "MMRunAction" in linkmap and not re.search("MMGraph|MMHistoryWeekWrite|MMReview|MMStore|sqlite3_", linkmap)
    for path in (actor, archive):
        symbols = run("nm", "-arch", arch, path)
        assert symbols and not re.search("MMGraph|MMReview|MMStore|sqlite3_| _kill$", symbols, re.M), path
        if path == archive:
            assert "OBJC_" not in symbols

base = closure(batch & runtime, linked_images)
frameworks = closure(batch - runtime, linked_images)
bad = forbidden(base) + forbidden(frameworks, apple_frameworks=True)
seen = base | frameworks
assert len(base) > 10 and not bad, bad
for flag in ("--root", "--clock", "--test-cdhash-file", "--quarantine-root", "--test-la-decision", "--studio-stop", "--fault"):
    assert flag.encode() not in actor.read_bytes(), flag
    assert sp.run([actor, flag, "invalid"], timeout=3).returncode == 64
    for verb in ("serve", "migrate"):
        assert sp.run([actor, verb, flag, "invalid"], timeout=3).returncode == 64
print("  actor: both slices, archive, signing, release flags and", len(seen), "eager images")
