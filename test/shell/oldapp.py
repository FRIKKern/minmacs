# A fake MinMacs app of an older build on core.sock. It answers ping and reports unknown verbs without "unknownVerb".
# With --permissions-open it simulates opening the panel and ignores --dry-run, as the older app did.
#   oldapp.py <socket> <log> [--permissions-open]      each request it took goes to <log>, one JSON line each
import json
import os
import socket
import sys

os.setsid()
path, log = sys.argv[1], sys.argv[2]
permissions_open = sys.argv[3:] == ["--permissions-open"]
# It listens under another name first, so the socket shows at its path only once it takes connections.
tmp = path + ".new"
for p in (path, tmp):
    if os.path.exists(p):
        os.unlink(p)
srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
srv.bind(tmp)
os.chmod(tmp, 0o600)
srv.listen(8)
os.rename(tmp, path)
while True:
    c, _ = srv.accept()
    c.settimeout(5)
    d = b""
    try:
        while b"\n" not in d:
            b = c.recv(65536)
            if not b:
                break
            d += b
        req = json.loads(d.split(b"\n")[0] or b"{}")
    except (OSError, ValueError):
        c.close()
        continue
    with open(log, "a") as f:
        f.write(json.dumps(req) + "\n")
    if req.get("verb") == "ping":
        rep = {"ok": True, "pid": os.getpid(), "version": "1.9.0", "build": "41"}
    elif req.get("verb") == "cli":
        words = req.get("cli") or [""]
        if permissions_open and words[:2] == ["permissions", "open"]:
            out = json.dumps({"app": True, "opened": True}) if "--json" in words else "The permissions panel opens beside System Settings."
            rep = {"status": 0, "out": out + "\n", "err": "", "inApp": True}
        else:
            rep = {"status": 2, "out": "", "err": "minmacs: unknown verb '%s'. Try 'minmacs help'.\n" % words[0], "inApp": True}
    else:
        rep = {"error": "no verb %s in the running app" % req.get("verb")}
    try:
        c.sendall((json.dumps(rep) + "\n").encode())
    except OSError:
        pass
    c.close()
