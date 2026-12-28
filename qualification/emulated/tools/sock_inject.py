import socket
import sys
import time

sock_path = sys.argv[1]
payload = bytes.fromhex(sys.argv[2])
deadline = time.time() + 10
last_err = None
while time.time() < deadline:
    try:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.settimeout(2)
        s.connect(sock_path)
        s.sendall(payload)
        s.close()
        print(f"injected {payload.hex()} -> {sock_path}")
        raise SystemExit(0)
    except OSError as e:
        last_err = e
        time.sleep(0.2)
print(f"inject failed: {last_err}", file=sys.stderr)
raise SystemExit(1)
