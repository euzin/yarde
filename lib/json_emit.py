#!/usr/bin/env python3
"""Output formatter for the yarde CLI (stdlib only). bash passes TSV on stdin; this prints one JSON object.

  json_emit.py status <up|down>   rows: name \t state \t health \t ports \t image \t connect
  json_emit.py info               rows: P \t name \t dir \t runtime \t notes \t services
                                        S \t name \t image \t ports \t envfile \t connect
  json_emit.py security           rows: level \t check \t target \t message   (also used by lint)
  json_emit.py stats              rows: name \t mem \t mem_limit \t cpu_usec \t procs
  json_emit.py ports              rows: service \t host \t container \t state \t listener
  json_emit.py catalog            rows: name \t image \t ports
  json_emit.py env <file> [show]  (no stdin) prints "KEY=value" lines for humans

`status` never includes HEALTH_CMD or env. `info` and `env` mask the value of every credential-looking
key (and every key marked `# yarde:secret` in the env file) unless `show` is passed; the env file path
is the channel for real values.
"""
import json
import re
import sys

SECRET_KEY = re.compile(r"PASS|PWD|SECRET|TOKEN|AUTH|CREDENTIAL|KEY|DSN", re.I)
# A value can carry a password under any key name: scheme://user:password@host
SECRET_VALUE = re.compile(r"://[^/@\s:]*:[^/@\s]+@")
MASK = "********"


def ports(spec):
    out = []
    for p in spec.split():
        host, _, cont = p.partition(":")
        out.append({"host": int(host), "container": int(cont or host)})
    return out


def hints(spec):
    return [x.strip() for x in spec.split(";") if x.strip()]


def env_entries(path, show=False):
    """[(key, value-or-mask)] in file order."""
    out, marked = [], False
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if line.startswith("#"):
                    marked = marked or line.replace(" ", "") == "#yarde:secret"
                    continue
                if not line or "=" not in line:
                    continue
                k, _, v = line.partition("=")
                k = k.strip()
                secret = marked or bool(SECRET_KEY.search(k)) or bool(SECRET_VALUE.search(v))
                out.append((k, v.strip() if show or not secret else MASK))
                marked = False
    except OSError:
        pass
    return out


def rows():
    for line in sys.stdin:
        line = line.rstrip("\n")
        if line:
            yield line.split("\t")


def pad(r, n):
    return (r + [""] * n)[:n]


def status(system):
    services = []
    for r in rows():
        name, state, health, port_spec, image, connect = pad(r, 6)
        services.append({"name": name, "state": state, "health": health,
                         "ports": ports(port_spec), "image": image, "connect": hints(connect)})
    return {"system": {"running": system == "up"}, "services": services}


def security():
    findings = []
    for r in rows():
        level, check, target, message = pad(r, 4)
        findings.append({"level": level, "check": check,
                         "target": "" if target == "-" else target, "message": message})
    summary = {k: sum(1 for f in findings if f["level"] == k) for k in ("FAIL", "warn", "note", "ok")}
    return {"summary": {"fail": summary["FAIL"], "warn": summary["warn"],
                        "note": summary["note"], "ok": summary["ok"]},
            "findings": findings}


def info():
    project, services = None, []
    for r in rows():
        if r[0] == "P":
            r = pad(r, 6)
            project = {"name": r[1], "dir": r[2], "runtime": r[3], "notes": r[4],
                       "services": r[5].split()}
        else:
            _, name, image, port_spec, envfile, connect = pad(r, 6)
            services.append({
                "name": name, "image": image, "ports": ports(port_spec),
                "endpoints": ["127.0.0.1:%d" % p["host"] for p in ports(port_spec)],
                "connect": hints(connect),
                "env_file": envfile or None,
                "env": dict(env_entries(envfile)) if envfile else {},
            })
    return {"project": project, "services": services}


def num(v):
    return int(v) if v.strip().lstrip("-").isdigit() else None


def stats():
    out = []
    for r in rows():
        name, mem, limit, usec, procs = pad(r, 5)
        out.append({"name": name, "mem": num(mem), "mem_limit": num(limit),
                    "cpu_usec": num(usec), "procs": num(procs)})
    return {"stats": out}


def port_table():
    out = []
    for r in rows():
        svc, host, cont, state, listener = pad(r, 5)
        out.append({"service": svc, "host": int(host), "container": int(cont), "state": state,
                    "listener": None if listener in ("", "-") else listener})
    return {"ports": out}


def catalog():
    out = []
    for r in rows():
        name, image, port_spec = pad(r, 3)
        out.append({"name": name, "image": image, "ports": ports(port_spec)})
    return {"templates": out}


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "env":
        for k, v in env_entries(sys.argv[2], show=len(sys.argv) > 3 and sys.argv[3] == "show"):
            print("  %s=%s" % (k, v))
        sys.exit(0)
    if cmd == "status":
        obj = status(sys.argv[2] if len(sys.argv) > 2 else "down")
    elif cmd == "info":
        obj = info()
    elif cmd == "security":
        obj = security()
    elif cmd == "stats":
        obj = stats()
    elif cmd == "ports":
        obj = port_table()
    elif cmd == "catalog":
        obj = catalog()
    else:
        sys.exit("usage: json_emit.py status <up|down> | info | security | stats | ports | catalog | env <file> [show]")
    sys.stdout.write(json.dumps(obj, ensure_ascii=False, separators=(",", ":")) + "\n")
