"""Check both slices and walk dyld's shared cache on the test host."""
import re
import subprocess
import sys


def dependencies(output):
    # Newer dyld_info can combine attributes, e.g. "upward delay-init weak-link".
    return re.findall(r"^[ \t]+((?:[\w-]+[ \t]+)*)(/\S+)$", output, re.M)


binary = sys.argv[1]
system = "/usr/lib/libSystem.B.dylib"
forbidden = re.compile(r"AppKit|UserNotifications|sqlite", re.I)
for arch in ("arm64", "x86_64"):
    direct = subprocess.check_output(["otool", "-arch", arch, "-L", binary], text=True)
    linked = subprocess.check_output(["dyld_info", "-arch", arch, "-linked_dylibs", binary], text=True)
    assert "[" + arch + "]" in linked
    assert not forbidden.search(direct), direct
    assert re.findall(r"^\s+(\S+)", direct, re.M) == [system], direct
    assert dependencies(linked) == [("", system)], linked
for flag in ("--root", "--clock", "--git", "--slow-probe", "--test-cdhash-file", "--quarantine-root"):
    assert flag.encode() not in open(binary, "rb").read()
    assert subprocess.run([binary, flag, "invalid"], timeout=3).returncode == 64

seen = set()
batch = {system}
while batch:
    output = subprocess.check_output(["dyld_info", "-linked_dylibs", *sorted(batch)], text=True)
    seen.update(batch)
    # Only system images may have lazy or upward links outside the eager closure.
    paths = {path for attrs, path in dependencies(output)
             if attrs.strip() in ("", "re-export", "weak-link")}
    batch = paths - seen
assert "/usr/lib/libSystem.B.dylib" in seen and len(seen) > 10
bad = sorted(p for p in seen if forbidden.search(p))
assert not bad, f"unexpected linked images: {bad}"
print("  checked", len(seen), "Mach-O images")
