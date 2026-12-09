import http.server
import json
import socket
import subprocess
import sys
import threading
from contextlib import ExitStack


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


def fill_backlog(listener, sockets):
    """Fills the listen queue and returns how the kernel turns away a further connect.

    "stall": the SYN is dropped, so the connect hangs (earlier macOS, such as GitHub's macos-15 runners).
    "reset": the SYN is answered with RST at once (macOS 27, Darwin 27.0). An unprivileged fixture cannot make a
    loopback connect hang there, so a check built on this proves the refused case on such a kernel.
    Either way at least one connect must have been queued first, so the queue is really full.
    """
    listener.listen(1)
    queued = 0
    for _ in range(4):
        client = sockets.enter_context(socket.socket(listener.family))
        client.settimeout(0.25)
        try:
            client.connect(listener.getsockname())
        except socket.timeout:
            if queued:
                return "stall"
            break
        except ConnectionResetError:
            if queued:
                return "reset"
            break
        else:
            queued += 1
    raise AssertionError("the full listen backlog neither stalled nor reset a connect")


def tcp_dual_stack_ready():
    with ExitStack() as sockets:
        ipv6 = sockets.enter_context(socket.socket(socket.AF_INET6))
        ipv6.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
        ipv6.bind(("::1", 0))
        port = ipv6.getsockname()[1]
        ipv4 = sockets.enter_context(socket.socket())
        ipv4.bind(("127.0.0.1", port))
        full = fill_backlog(ipv4, sockets)

        ipv6.listen(1)
        probe = ready(port, "--timeout", "0.2")
        reply = json.loads(probe.stdout)
        return full, probe.returncode == 0 and reply["ready"] and reply["http"] == 0


def skips_saturated_ipv6():
    with ExitStack() as sockets:
        ipv6 = sockets.enter_context(socket.socket(socket.AF_INET6))
        ipv6.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
        ipv6.bind(("::1", 0))
        port = ipv6.getsockname()[1]
        with socket.socket() as ipv4:
            ipv4.bind(("0.0.0.0", port))
        full = fill_backlog(ipv6, sockets)

        probe = subprocess.run(
            [sys.argv[1], "free", str(port), "--json"], capture_output=True, text=True, timeout=8,
        )
        reply = json.loads(probe.stdout)
        return full, reply["skipped"] == [] and (
            (probe.returncode == 0 and reply["port"] > port)
            or (probe.returncode == 1 and reply["port"] is None and reply["from"] == port)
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
dual_full, dual_tcp = tcp_dual_stack_ready()
saturated_full, saturated_ipv6 = skips_saturated_ipv6()
print(json.dumps({
    "ipv6": ipv6.returncode == 0 and reply["ready"] and reply["http"] == 204,
    "dual": dual.returncode == 0 and dual_reply["ready"] and dual_reply["http"] == 204,
    "timeout": stalled.returncode == 1 and not timed["ready"] and timed["seconds"] < 1.5,
    "dual_tcp": dual_tcp,
    "saturated_ipv6": saturated_ipv6,
    "full_backlog": sorted({dual_full, saturated_full}),
}))
