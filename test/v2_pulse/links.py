"""Check both slices and walk dyld's shared cache on the test host."""
import re
import subprocess
import sys

binary = sys.argv[1]
for arch in ("arm64", "x86_64"):
    direct = subprocess.check_output(["otool", "-arch", arch, "-L", binary], text=True)
    linked = subprocess.check_output(["dyld_info", "-arch", arch, "-linked_dylibs", binary], text=True)
    assert "[" + arch + "]" in linked
    expected = ["/usr/lib/libSystem.B.dylib"]
    assert re.findall(r"^\s+(\S+)", direct, re.M) == expected
    assert re.findall(r"^\s+(/\S+)$", linked, re.M) == expected
for flag in ("--root", "--clock", "--git", "--slow-probe", "--test-cdhash-file", "--quarantine-root"):
    assert flag.encode() not in open(binary, "rb").read()
    assert subprocess.run([binary, flag, "invalid"], timeout=3).returncode == 64

seen = set()
batch = {binary}
while batch:
    output = subprocess.check_output(["dyld_info", "-linked_dylibs", *sorted(batch)], text=True)
    seen.update(batch)
    paths = set(re.findall(r"^\s+(?:[\w-]+\s+)?(/\S+)$", output, re.M))
    batch = paths - seen
assert "/usr/lib/libSystem.B.dylib" in seen and len(seen) > 10
assert not re.search(r"AppKit|UserNotifications|sqlite", direct + "\n".join(seen), re.I)
print("  checked", len(seen), "Mach-O images")
