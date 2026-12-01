"""Test client for the extension native host.

  nm_client.py <host.py> <arg>...      arg is a JSON request, or "sleep:SECONDS" to wait before the next one
  nm_client.py <launcher> <arg>... --exec   run the host file directly (as Chrome does) instead of with python

Prints one JSON object per line: replies sorted by request id first, then pushed events in arrival
order. Every line carries "_t", seconds since the host was started.
"""
import json
import struct
import subprocess
import sys
import threading
import time

host, args = sys.argv[1], [a for a in sys.argv[2:] if a != "--exec"]
argv = [host] if "--exec" in sys.argv else [sys.executable, host]
proc = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
t0 = time.monotonic()
messages = []


def reader():
    while True:
        head = proc.stdout.read(4)
        if len(head) < 4:
            return
        msg = json.loads(proc.stdout.read(struct.unpack("=I", head)[0]))
        msg["_t"] = round(time.monotonic() - t0, 2)
        messages.append(msg)


th = threading.Thread(target=reader)
th.start()
n = 0
for a in args:
    if a.startswith("sleep:"):
        time.sleep(float(a[6:]))
        continue
    n += 1
    body = json.dumps(dict(json.loads(a), id=n)).encode()
    proc.stdin.write(struct.pack("=I", len(body)) + body)
    proc.stdin.flush()
proc.stdin.close()
proc.wait(timeout=120)
th.join()
replies = sorted((m for m in messages if "event" not in m), key=lambda m: m["id"])
for m in replies + [m for m in messages if "event" in m]:
    print(json.dumps(m, ensure_ascii=False))
