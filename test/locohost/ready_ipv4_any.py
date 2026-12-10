# A broken stand-in for `locohost ready <port> --json --timeout <s>`, for readiness.py's self-test only.
# It calls the port ready once IPv4 gives any answer but a refusal, a reset or a stall included, and only
# then tries IPv6. The IPv4-reset check must fail it.
import json
import socket
import sys

port, timeout = int(sys.argv[2]), float(sys.argv[sys.argv.index("--timeout") + 1])


def answers(family, host, ipv4_any):
    with socket.socket(family) as s:
        s.settimeout(timeout)
        try:
            s.connect((host, port))
            return True
        except ConnectionRefusedError:
            return False
        except OSError:
            return ipv4_any


up = answers(socket.AF_INET, "127.0.0.1", True) or answers(socket.AF_INET6, "::1", False)
print(json.dumps({"port": port, "ready": up, "http": 0}))
sys.exit(0 if up else 1)
