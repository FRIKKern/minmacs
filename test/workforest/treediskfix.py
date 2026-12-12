# Issue #352: N checkout-like trees for test/workforest/treediskbench.m. Usage: treediskfix.py <folder> <n> [sources] [modules]
# Each holds sources in nested folders, a node_modules cache and a .git folder.
import os, sys
root, n = sys.argv[1], int(sys.argv[2])
src, mods = int(sys.argv[3]) if len(sys.argv) > 3 else 600, int(sys.argv[4]) if len(sys.argv) > 4 else 2400
for t in range(n):
    w = os.path.join(root, "wt%03d" % t)
    for i in range(src):
        d = os.path.join(w, "src", "m%02d" % (i % 30), "s%d" % (i % 4))
        os.makedirs(d, exist_ok=True)
        open(os.path.join(d, "f%d.ts" % i), "w").write("export const x%d = %d;\n" % (i, i) * (1 + i % 7))
    for i in range(mods):
        d = os.path.join(w, "node_modules", "pkg%03d" % (i // 12), "lib")
        os.makedirs(d, exist_ok=True)
        open(os.path.join(d, "f%d.js" % i), "w").write("module.exports=%d;\n" % i * (1 + i % 11))
    g = os.path.join(w, ".git", "objects")
    os.makedirs(g, exist_ok=True)
    for i in range(50): open(os.path.join(g, "o%d" % i), "w").write("x" * (100 + i))
    open(os.path.join(w, ".git", "HEAD"), "w").write("ref: refs/heads/main\n")
    open(os.path.join(w, "README.md"), "w").write("# wt %d\n" % t)
print(root)
