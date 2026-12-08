import http.server
import json
import socket
import subprocess
import sys
import threading


class IPv6HTTPServer(http.server.HTTPServer):
    address_family = socket.AF_INET6

    def server_bind(self):
        self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
        super().server_bind()


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(204)
        self.end_headers()

    def log_message(self, *args):
        pass


def ready(port, *args):
    return subprocess.run(
        [sys.argv[1], "ready", str(port), "--json", *args],
        capture_output=True, text=True, timeout=8,
    )


with IPv6HTTPServer(("::1", 0), Handler) as server, socket.socket() as blocked_ipv4:
    port = server.server_port
    blocked_ipv4.bind(("127.0.0.1", port))
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        ipv6 = ready(port, "--http", "--timeout", "2")
        blocked_ipv4.listen()
        dual = ready(port, "--http", "--timeout", "2")
    finally:
        server.shutdown()
        thread.join()

with socket.socket() as silent, socket.socket(socket.AF_INET6) as blocked_ipv6:
    silent.bind(("127.0.0.1", 0))
    port = silent.getsockname()[1]
    blocked_ipv6.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
    blocked_ipv6.bind(("::1", port))
    silent.listen()
    stalled = ready(port, "--http", "--timeout", "0.2")

reply = json.loads(ipv6.stdout)
dual_reply = json.loads(dual.stdout)
timed = json.loads(stalled.stdout)
print(json.dumps({
    "ipv6": ipv6.returncode == 0 and reply["ready"] and reply["http"] == 204,
    "dual": dual.returncode == 0 and dual_reply["ready"] and dual_reply["http"] == 204,
    "timeout": stalled.returncode == 1 and not timed["ready"] and timed["seconds"] < 1.5,
}))
