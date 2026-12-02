#!/usr/bin/env python3
"""Creates service definitions for `yarde add` and `yarde new` (stdlib only).

  scaffold.py add <template-dir> <dest-dir> <name> [--port H:C]... [--used "p p"]
  scaffold.py new <dest-dir> <name> --image I [--port H:C]... [options]   (see bin/yarde usage)

The destination must not exist. Secrets are generated here, written only to <dest>/service.env
(mode 0600) and never printed. bin/yarde runs `lint` on the result and moves it aside if it fails.

env.template tokens:  {{random:N}}  N random letters/digits      {{uuid22}}  base64url UUID (22 chars)
"""
import argparse
import base64
import os
import re
import secrets
import shutil
import socket
import string
import sys
import uuid

ALNUM = string.ascii_letters + string.digits
NAME = re.compile(r"^[a-z0-9][a-z0-9_-]*$")
IMAGE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._/:@-]*$")
ENV_KEY = re.compile(r"^[A-Za-z_][A-Za-z0-9_.]*$")
ROLE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
PATH = re.compile(r"^/[A-Za-z0-9._/-]+$")
SECRET_MARK = "# yarde:secret"
SECRET_KEY = re.compile(r"PASS|PWD|SECRET|TOKEN|AUTH|CREDENTIAL|KEY|DSN", re.I)
SECRET_VALUE = re.compile(r"://[^/@\s:]*:[^/@\s]+@")
SECRET_MIN, SECRET_MAX = 16, 128


def die(msg):
    sys.stderr.write("[yarde] ERROR: %s\n" % msg)
    sys.exit(2)


def random_text(n):
    return "".join(secrets.choice(ALNUM) for _ in range(n))


def listening(port):
    if os.environ.get("YARDE_PORT_PROBE") == "0":   # tests: decide from declared ports only
        return False
    with socket.socket() as s:
        s.settimeout(0.3)
        return s.connect_ex(("127.0.0.1", port)) == 0


def parse_ports(specs, used):
    """["H:C" | "auto:C"] -> [(host, container)]; `auto` takes the first free host port >= C."""
    out, taken = [], set(used)
    for spec in specs:
        host, sep, cont = spec.partition(":")
        if not sep or not cont.isdigit() or not (host.isdigit() or host == "auto"):
            die("--port takes HOST:CONTAINER or auto:CONTAINER (got '%s')" % spec)
        cont = int(cont)
        if host == "auto":
            host = cont
            while host in taken or listening(host):
                host += 1
        host = int(host)
        if not (0 < host < 65536 and 0 < cont < 65536):
            die("port out of range in '%s'" % spec)
        taken.add(host)
        out.append((host, cont))
    return out


def render_env(text):
    out = []
    for line in text.splitlines():
        secret = "{{random:" in line
        line = re.sub(r"\{\{random:(\d+)\}\}", lambda m: random_text(int(m.group(1))), line)
        line = line.replace("{{uuid22}}", base64.urlsafe_b64encode(uuid.uuid4().bytes).decode().rstrip("="))
        if "{{" in line:
            die("unknown token in env.template: %s" % line.split("=")[0])
        if secret:
            out.append(SECRET_MARK)
        out.append(line)
    return "\n".join(out) + "\n"


def write_private(path, text):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(text)


def quote(key, value):
    """KEY='v' when possible, else KEY="v"; refuses what neither form can hold safely."""
    if "\n" in value or "\r" in value:
        die("%s must be a single line" % key)
    if "'" not in value:
        return "%s='%s'" % (key, value)
    if not re.search(r'["$`\\]', value):
        return '%s="%s"' % (key, value)
    die("%s cannot contain a single quote together with any of \" $ ` \\" % key)


def cmd_add(a):
    if not os.path.isfile(os.path.join(a.template, "service.conf")):
        die("template has no service.conf: %s" % a.template)
    if os.path.exists(a.dest):
        die("already exists: %s" % a.dest)
    shutil.copytree(a.template, a.dest)
    conf_path = os.path.join(a.dest, "service.conf")
    with open(conf_path, encoding="utf-8") as f:
        conf = f.read().replace("__NAME__", a.name)

    m = re.search(r'^PORTS="([^"]*)"$', conf, re.M)
    current = [tuple(int(x) for x in p.split(":")) for p in (m.group(1).split() if m else [])]
    used = {int(p) for p in a.used.split()}
    if a.port:
        for spec in a.port:
            cont = spec.rpartition(":")[2]
            hit = [i for i, (_, c) in enumerate(current) if str(c) == cont]
            if not hit:
                die("template has no container port %s (it has: %s)" % (cont, " ".join(str(c) for _, c in current)))
            # auto: may reuse this entry's own default, but not a port the template's other entries keep
            others = {h for i, (h, _) in enumerate(current) if i != hit[0]}
            host, cont = parse_ports([spec], used | others)[0]
            old = current[hit[0]][0]
            current[hit[0]] = (host, cont)
            # keep the connection hint pointing at the remapped host port
            conf = re.sub(r"^(CONNECT='.*)$",
                          lambda mm: re.sub(r"(?<![0-9])%d(?![0-9])" % old, str(host), mm.group(1)), conf, flags=re.M)
        conf = re.sub(r'^PORTS="[^"]*"$', 'PORTS="%s"' % " ".join("%d:%d" % p for p in current), conf, flags=re.M)
    with open(conf_path, "w", encoding="utf-8") as f:
        f.write(conf)

    tpl = os.path.join(a.dest, "env.template")
    if os.path.isfile(tpl):
        with open(tpl, encoding="utf-8") as f:
            write_private(os.path.join(a.dest, "service.env"), render_env(f.read()))
        os.remove(tpl)


def cmd_new(a):
    if not NAME.match(a.name):
        die("service name must match [a-z0-9][a-z0-9_-]*")
    if not IMAGE.match(a.image):
        die("--image has characters outside [A-Za-z0-9._/:@-]")
    if os.path.exists(a.dest):
        die("already exists: %s" % a.dest)
    ports = parse_ports(a.port, {int(p) for p in a.used.split()})
    lines = ["# Created by `yarde new`. Edit, then: yarde lint %s && yarde restart %s" % (a.name, a.name),
             quote("IMAGE", a.image)]
    if ports:
        lines.append('PORTS="%s"' % " ".join("%d:%d" % p for p in ports))
    vols = []
    for v in a.volume:
        role, sep, path = v.partition(":")
        if not sep or not ROLE.match(role) or not PATH.match(path):
            die("--volume takes ROLE:/absolute/path with ROLE in [a-z0-9-] (got '%s')" % v)
        vols.append("yarde-%s-%s:%s" % (a.name, role, path))
    if vols:
        lines.append("# Keep the image's data directory one level BELOW a volume mount: the volume root holds lost+found.")
        lines.append('DATA_VOLUMES="%s"' % " ".join(vols))
    if a.memory:
        if not re.match(r"^[0-9]+[kKmMgG]?$", a.memory):
            die("--memory looks like 512m or 2g")
        lines.append(quote("MEMORY", a.memory))
    if a.cpus:
        if not a.cpus.isdigit():
            die("--cpus takes a whole number")
        lines.append(quote("CPUS", a.cpus))
    if a.run_as:
        if not re.match(r"^[0-9]+:[0-9]+$", a.run_as):
            die("--run-as takes UID:GID")
        lines.append(quote("RUN_AS", a.run_as))
    if a.args:
        lines.append(quote("ARGS", a.args))
    if a.depends_on:
        for d in a.depends_on.split():
            if not NAME.match(d):
                die("--depends-on takes service names")
        lines.append(quote("DEPENDS_ON", a.depends_on))
    if a.health:
        lines.append("# Runs inside the container. No passwords here: use the container's own env.")
        lines.append(quote("HEALTH_CMD", a.health))
        lines.append("HEALTH_TIMEOUT=%d" % a.health_timeout)
    connect = a.connect or "; ".join("127.0.0.1:%d" % h for h, _ in ports)
    if connect:
        lines.append("# How to connect from the host (shown by `yarde info` and the Chrome extension). No passwords here.")
        lines.append(quote("CONNECT", connect))

    env = []
    seen = set()
    for kv in a.env:
        k, sep, v = kv.partition("=")
        if not sep or not ENV_KEY.match(k) or "\n" in v or k in seen:
            die("--env takes KEY=VALUE, once per key (got '%s')" % kv.split("=")[0])
        seen.add(k)
        if SECRET_KEY.search(k) or SECRET_VALUE.search(v):
            # Typed on a command line, the value is already in the shell history and the process list.
            sys.stderr.write("[yarde] warn: --env %s looks like a credential and its value was given on the command "
                             "line; use --secret %s so yarde generates it\n" % (k, k))
            env.append(SECRET_MARK)
        env.append("%s=%s" % (k, v))
    for spec in a.secret:
        k, _, n = spec.partition(":")
        if not ENV_KEY.match(k) or (n and not n.isdigit()) or k in seen:
            die("--secret takes KEY or KEY:LENGTH, once per key (got '%s')" % spec)
        if n and not SECRET_MIN <= int(n) <= SECRET_MAX:
            die("--secret %s: LENGTH must be %d..%d" % (k, SECRET_MIN, SECRET_MAX))
        seen.add(k)
        env += [SECRET_MARK, "%s=%s" % (k, random_text(int(n) if n else 24))]

    os.makedirs(a.dest)
    with open(os.path.join(a.dest, "service.conf"), "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    if env:
        write_private(os.path.join(a.dest, "service.env"), "\n".join(env) + "\n")


def main():
    p = argparse.ArgumentParser(prog="yarde", add_help=False)
    sub = p.add_subparsers(dest="cmd")
    a = sub.add_parser("add", add_help=False)
    a.add_argument("template"); a.add_argument("dest"); a.add_argument("name")
    a.add_argument("--port", action="append", default=[])
    a.add_argument("--used", default="")
    n = sub.add_parser("new", add_help=False)
    n.add_argument("dest"); n.add_argument("name")
    n.add_argument("--image", required=True)
    for flag in ("--port", "--volume", "--env", "--secret"):
        n.add_argument(flag, action="append", default=[])
    for flag in ("--memory", "--cpus", "--run-as", "--args", "--depends-on", "--health", "--connect"):
        n.add_argument(flag, default="")
    n.add_argument("--health-timeout", type=int, default=60)
    n.add_argument("--used", default="")
    args = p.parse_args()
    if args.cmd == "add":
        cmd_add(args)
    elif args.cmd == "new":
        cmd_new(args)
    else:
        die("usage: scaffold.py add|new ...")


if __name__ == "__main__":
    main()
