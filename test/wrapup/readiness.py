import json
import socket
import struct
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack


def listening(port, attempts=1):
    result = subprocess.run(
        [sys.argv[1], "listening", str(port), str(attempts)],
        stdout=subprocess.PIPE, text=True, timeout=5,
    )
    if result.returncode not in (0, 1):
        result.check_returncode()
    return result.returncode == 0, float(result.stdout)


def healthy_listener(behavior):
    with socket.socket() as listener, ThreadPoolExecutor(max_workers=1) as executor:
        listener.bind(("127.0.0.1", 0))
        listener.listen()
        listener.settimeout(5)
        probe = executor.submit(listening, listener.getsockname()[1])
        with listener.accept()[0] as peer:
            if behavior == "data":
                peer.sendall(b"ready")
            if behavior != "clean_close":
                return probe.result()[0]
        return probe.result()[0]


def late_ipv4_reset():
    with socket.socket() as ipv4, socket.socket(socket.AF_INET6) as ipv6, ThreadPoolExecutor(max_workers=1) as executor:
        ipv6.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
        ipv6.bind(("::1", 0))
        port = ipv6.getsockname()[1]
        ipv4.bind(("127.0.0.1", port))
        for listener in (ipv4, ipv6):
            listener.listen()
            listener.settimeout(5)
        probe = executor.submit(listening, port)
        with ipv4.accept()[0] as peer:
            peer.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
            time.sleep(0.040)
        with ipv6.accept()[0]:
            return probe.result()


def fill_backlog(listener, sockets):
    listener.listen(1)
    # Keep the queued connections open. macOS 27 resets extra connects, while older kernels stall.
    for queued in range(4):
        client = sockets.enter_context(socket.socket())
        client.settimeout(0.25)
        try:
            client.connect(listener.getsockname())
            # The connect can return just before the reset reaches the socket.
            client.settimeout(0.010)
            try:
                client.recv(1)
            except socket.timeout:
                continue
            raise AssertionError("a queued IPv4 connection closed without a reset")
        except (ConnectionResetError, socket.timeout) as error:
            if queued:
                return "reset" if isinstance(error, ConnectionResetError) else "stall"
            raise
    raise AssertionError("the full IPv4 backlog neither stalled nor reset a connect")


with ExitStack() as sockets:
    ipv4 = sockets.enter_context(socket.socket())
    with socket.socket(socket.AF_INET6) as ipv6:
        ipv6.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
        ipv6.bind(("::1", 0))
        port = ipv6.getsockname()[1]
        ipv4.bind(("127.0.0.1", port))
        backlog = fill_backlog(ipv4, sockets)
    # IPv6 is unused. Close its bound socket before probing so fallback is refused immediately.
    # Sample the reset race repeatedly in one process. On kernels that stall, a single probe suffices.
    full_ready, _ = listening(port, 128 if backlog == "reset" else 1)

dual_ready, dual_ms = late_ipv4_reset()
print(json.dumps({
    "backlog": backlog,
    "full_refused": not full_ready,
    "silent": healthy_listener("silent"),
    "clean_close": healthy_listener("clean_close"),
    "data": healthy_listener("data"),
    "dual_ready": dual_ready,
    "dual_ms": dual_ms,
}))
