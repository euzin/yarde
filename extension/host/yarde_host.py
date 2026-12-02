#!/usr/bin/python3
"""Chrome native-messaging host for the yarde extension (stdlib only, Python 3.9+).

Chrome starts this process when the extension's side panel opens and talks to it over stdin/stdout
(4-byte native-endian length + JSON). Only the extension id listed in the installed host manifest
may connect (`yarde extension install` writes it), so there is no listening socket at all.

Requests  {"id": n, "cmd": "watch"}      start pushing snapshots (see below)
          {"id": n, "cmd": "pause"}      stop pushing/collecting (panel hidden)
          {"id": n, "cmd": "status"}     one complete snapshot, collected concurrently
          {"id": n, "cmd": "up" | "down", "service": "<name>"}
          {"id": n, "cmd": "up-all" | "recover"}
Replies   {"id": n, "ok": bool, ...}
Events    {"event": "snapshot", "ok": bool, "partial": bool, "system": bool, "services": [...]}

The values cost very different amounts of time, so three collectors run independently and every
update is pushed as soon as it lands:
  state   `yarde status --json --no-health` + TCP port probes     (every 2 s)
  health  `yarde status --json`                                   (every 10 s)
  stats   `yarde stats --json`                                    (back to back)
A snapshot is "partial" until health and stats have both arrived once.

Deliberately narrow: start/stop only. No rm/reset/restart/exec. This host talks to the yarde CLI
only — it never calls the container runtime and never reads a service's files, so it cannot see
credentials; connection hints come from `status --json`, which carries the password-free CONNECT line.
"""
import json
import os
import re
import socket
import struct
import subprocess
import sys
import threading
import time
from pathlib import Path

YARDE = os.environ.get("YARDE_BIN") or str(Path(__file__).resolve().parents[2] / "bin" / "yarde")
# Chrome launches hosts with a minimal PATH; yarde needs python3, lsof, timeout.
os.environ["PATH"] = ":".join(["/usr/local/bin", "/opt/homebrew/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
                               os.environ.get("PATH", "")])

LOG_TAG = "[yarde]"
NAME = re.compile(r"^[a-z0-9][a-z0-9_-]*$")
ACTION_TIMEOUT = 900
STATE_EVERY, HEALTH_EVERY, STATS_GAP = 2, 10, 1

out_lock = threading.Lock()
busy = set()            # services (or "*") with an action in flight
busy_lock = threading.Lock()
cpu_prev = {}           # name -> (cpu_usec, monotonic seconds)
actions = []

data_lock = threading.Lock()
data = {"error": None, "system": None, "base": [], "health": None, "stats": None}
watching = threading.Event()    # set while the panel wants pushes
kicks = []                      # one Event per collector loop; set to make it run now
started = False


def send(obj):
    raw = json.dumps(obj, ensure_ascii=False).encode()
    with out_lock:
        sys.stdout.buffer.write(struct.pack("=I", len(raw)) + raw)
        sys.stdout.buffer.flush()


def read():
    head = sys.stdin.buffer.read(4)
    if len(head) < 4:
        return None
    size = struct.unpack("=I", head)[0]
    if size > 1 << 20:
        return None
    return json.loads(sys.stdin.buffer.read(size).decode())


def run(argv, timeout):
    return subprocess.run(argv, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)


def port_open(port):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=0.4):
            return True
    except OSError:
        return False


# ---------- collectors (each fills one part of `data`) ----------

def yarde_status(*flags):
    return json.loads(run([YARDE, "status", "--json"] + list(flags), 90).stdout)


def collect_state():
    try:
        raw = yarde_status("--no-health")
    except (OSError, ValueError, subprocess.TimeoutExpired) as e:
        with data_lock:
            data["error"] = "yarde status 실패: %s" % type(e).__name__
        return
    base = []
    for s in raw["services"]:
        running = s["state"] == "running"
        base.append({
            "name": s["name"], "state": s["state"], "health": s["health"],
            "image": s["image"].replace("docker.io/", "").replace("library/", ""),
            "ports": [{"host": p["host"], "open": running and port_open(p["host"])} for p in s["ports"]],
            "connect": s.get("connect") or [],
        })
    with data_lock:
        data["error"], data["system"], data["base"] = None, bool(raw["system"]["running"]), base


def collect_health():
    try:
        raw = yarde_status()
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return
    with data_lock:
        data["health"] = {s["name"]: s["health"] for s in raw["services"]}


def collect_stats():
    try:
        rows = json.loads(run([YARDE, "stats", "--json"], 30).stdout or "{}").get("stats") or []
    except (OSError, ValueError, AttributeError, subprocess.TimeoutExpired):
        rows = []
    now, out = time.monotonic(), {}
    for row in rows:
        name, usec = row.get("name"), row.get("cpu_usec")
        cpu = None
        prev = cpu_prev.get(name)
        if prev and usec is not None and usec >= prev[0] and now > prev[1]:
            cpu = round((usec - prev[0]) / (now - prev[1]) / 10000, 1)   # % of one core since last sample
        if usec is not None:
            cpu_prev[name] = (usec, now)
        out[name] = {"mem": row.get("mem"), "mem_limit": row.get("mem_limit"), "cpu": cpu, "procs": row.get("procs")}
    with data_lock:
        data["stats"] = out


def snapshot():
    """Merge whatever has been collected so far into the shape the panel renders."""
    with data_lock:
        error, system, base = data["error"], data["system"], list(data["base"])
        health, stats = data["health"], data["stats"]
    with busy_lock:
        in_flight = set(busy)
    if error or system is None:
        return {"ok": False, "error": error or "아직 수집 전"}
    services = []
    for b in base:
        running = b["state"] == "running"
        st = (stats or {}).get(b["name"]) if running else None
        st = st or {}
        s = {k: b[k] for k in ("name", "state", "image", "ports", "connect")}
        # The fast lane decides the state; a probe result only counts for a service it calls running.
        s["health"] = (health or {}).get(b["name"], b["health"]) if running else b["health"]
        if running and s["health"] == "-" and b["health"] != "-":
            s["health"] = "unknown"   # health lane saw it stopped a moment ago
        s.update(mem=st.get("mem"), mem_limit=st.get("mem_limit"), cpu=st.get("cpu"), procs=st.get("procs"),
                 busy=b["name"] in in_flight or "*" in in_flight)
        services.append(s)
    partial = bool(system) and (health is None or stats is None)
    return {"ok": True, "partial": partial, "system": bool(system), "services": services, "ts": int(time.time())}


last_pushed = [None]


def push():
    if not watching.is_set():
        return
    snap = snapshot()
    with data_lock:
        if data["system"] is None and not data["error"]:
            return   # nothing to show until the state collector has answered once
    sig = json.dumps({k: v for k, v in snap.items() if k != "ts"}, sort_keys=True)
    if sig == last_pushed[0]:
        return       # unchanged: the panel already shows this
    last_pushed[0] = sig
    try:
        send(dict(snap, event="snapshot"))
    except OSError:
        pass


def loop(collect, every, wake):
    while True:
        watching.wait()
        wake.clear()
        collect()
        push()
        wake.wait(every)   # returns early when an action finished or the panel became visible again


def kick_all():
    for wake in kicks:
        wake.set()


def start_watch():
    global started
    watching.set()
    if not started:
        started = True
        for collect, every in ((collect_state, STATE_EVERY), (collect_health, HEALTH_EVERY),
                               (collect_stats, STATS_GAP)):
            wake = threading.Event()
            kicks.append(wake)
            threading.Thread(target=loop, args=(collect, every, wake), daemon=True).start()
    else:
        last_pushed[0] = None   # the panel may have been reloaded; send the current picture again
        kick_all()
    return {"ok": True}


def status_once():
    threads = [threading.Thread(target=f) for f in (collect_state, collect_health, collect_stats)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    return snapshot()


# ---------- actions ----------

def known_services():
    """Names yarde itself reports; asked afresh when nothing has been collected yet."""
    with data_lock:
        names = [b["name"] for b in data["base"]]
    if not names:
        collect_state()
        with data_lock:
            names = [b["name"] for b in data["base"]]
    return names


def action(req):
    cmd, svc = req.get("cmd"), req.get("service")
    if cmd in ("up", "down"):
        if not isinstance(svc, str) or not NAME.match(svc) or svc not in known_services():
            return {"ok": False, "error": "알 수 없는 서비스"}
        argv, key = [YARDE, cmd, svc], svc
    elif cmd == "up-all":
        argv, key = [YARDE, "up", "all"], "*"
    elif cmd == "recover":
        argv, key = [YARDE, "recover"], "*"
    else:
        return {"ok": False, "error": "지원하지 않는 명령"}
    with busy_lock:
        if key in busy or "*" in busy or (key == "*" and busy):
            return {"ok": False, "error": "이미 진행 중인 작업이 있음"}
        busy.add(key)
    try:
        r = run(argv, ACTION_TIMEOUT)
        lines = [ln for ln in (r.stdout + r.stderr).splitlines() if ln.startswith(LOG_TAG)]
        return {"ok": r.returncode == 0, "output": lines[-6:],
                "error": None if r.returncode == 0 else (lines[-1] if lines else "exit %d" % r.returncode)}
    except subprocess.TimeoutExpired:
        return {"ok": False, "error": "시간 초과 (%ds)" % ACTION_TIMEOUT}
    except OSError as e:
        return {"ok": False, "error": type(e).__name__}
    finally:
        with busy_lock:
            busy.discard(key)
        with data_lock:
            if data["health"] is not None:   # the old probe result no longer describes this service
                for name in ([key] if key != "*" else list(data["health"])):
                    data["health"].pop(name, None)
        kick_all()


def handle(req):
    cmd = req.get("cmd")
    try:
        if cmd == "watch":
            res = start_watch()
        elif cmd == "pause":
            watching.clear()
            res = {"ok": True}
        elif cmd == "status":
            res = status_once()
        else:
            res = action(req)
    except Exception as e:   # never let one request take the host down
        res = {"ok": False, "error": "host 오류: %s" % type(e).__name__}
    res["id"], res["cmd"] = req.get("id"), cmd
    try:
        send(res)
    except OSError:
        pass   # panel closed while we were working


def main():
    while True:
        try:
            req = read()
        except (ValueError, OSError):
            break
        if not isinstance(req, dict):
            break
        actions[:] = [a for a in actions if a.is_alive()]   # the panel sends watch/pause for hours
        t = threading.Thread(target=handle, args=(req,))
        t.start()
        actions.append(t)
    # Panel closed: let in-flight requests finish (an up/down must not be abandoned half-way).
    watching.clear()
    for t in actions:
        t.join()
    os._exit(0)   # collectors are daemon threads; do not wait for a probe that is still running


if __name__ == "__main__":
    main()
