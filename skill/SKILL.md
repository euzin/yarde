---
name: yarde
description: Set up and manage local container-based dev infrastructure with the `yarde` CLI — databases (PostgreSQL, MySQL, ClickHouse, Neo4j, MongoDB…), caches and queues (Redis, Kafka…), search (OpenSearch…), object storage and cloud emulators (MinIO, LocalStack…), metrics (Prometheus…), or any other container image. Use when a project needs such a service locally, when the user asks to add, start, stop or inspect one, when connection details or ports are needed, when a service is down or unhealthy, or when asked what local infrastructure is running.
---

# yarde — local dev infrastructure, set up by conversation

`yarde` runs each service as a container, publishes its ports on `127.0.0.1` only, and keeps the
service definitions and generated credentials in `~/.yarde` (never in a project repository).
Use it instead of writing a per-project docker-compose file. If `yarde` is not on PATH, ask the user
where the checkout is and run `<checkout>/bin/yarde setup`.

## Workflow: "this project needs X"

1. `yarde status` — what exists and what is healthy. If the container system is down: `yarde init`.
2. The service already exists → `yarde up <svc>` and go to step 8.
3. `yarde catalog` — templates that ship with yarde.
   - Template exists → `yarde add <name> [--from <template>] [--port auto:<container port>]`.
     Use a name that says what it is for when a second instance is needed (`pg-reports --from postgres`).
4. No template → define it yourself with `yarde new`. Decide, from the image's documentation:
   - a **pinned** image tag (never `latest`),
   - the container port(s) — pass `--port auto:<port>` so yarde picks a free host port,
   - where the image keeps data → `--volume data:<path>` (see "Runtime facts" below),
   - settings → `--env KEY=VALUE`; passwords → `--secret KEY` (yarde generates the value; never invent or type one),
   - a health command that runs **inside the container** and needs no password argument → `--health '<cmd>'`,
   - how a developer connects from the host → `--connect '<hint>; <hint>'` (no passwords, `127.0.0.1`).

   ```
   yarde new search --image docker.io/opensearchproject/opensearch:<tag> --port auto:9200 \
       --volume data:/usr/share/opensearch/data --env discovery.type=single-node \
       --secret OPENSEARCH_INITIAL_ADMIN_PASSWORD --memory 2g \
       --health 'curl -sk -o /dev/null https://127.0.0.1:9200' --connect 'https://127.0.0.1:9200'
   ```
5. `yarde lint <svc>` — fix `~/.yarde/services/<svc>/service.conf` until there is no FAIL.
6. `yarde up --dry-run <svc>` — show the user the image and the ports before anything starts.
7. `yarde up <svc>`. If it does not become healthy: `yarde logs -n 80 <svc>`, adjust the definition,
   `yarde restart <svc>` (plain `up` reuses the existing container and ignores conf edits).
8. `yarde info <svc>` — endpoints, connect hints, the env file path and its key names (credential values are masked).
   Tell the user the endpoint and which env keys hold the credentials. Point the application at the env
   file (`yarde info --env-file <svc>`) or at environment variable names; do not copy values.
9. Record what the project uses: `yarde register <project> --services "a b" --dir <abs path> [--runtime …] [--notes …]`.
   Afterwards `yarde up-for <project>` starts everything that project needs.

## Rules

- Connect to **`127.0.0.1`**, never `localhost` (ports are not published on `::1`) and never `0.0.0.0`.
- **Never print, copy, paste or commit the contents of a `service.env` file.** Do not run `cat` on it and do not use
  `yarde info --show-secrets` (it is refused outside a terminal on purpose). Refer to the file path and key names.
- No passwords in `HEALTH_CMD` or `CONNECT`. A health command reads the container's own environment, in single quotes:
  `--health 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysqladmin ping -uroot'`.
- `yarde down` and `yarde rm` keep data. **`yarde reset <svc>` deletes the data volumes and `yarde remove <svc>` takes the
  definition away — run either only when the user explicitly asks for that service, and never add `--yes` yourself.**
- A host port that is already in use means something else (often another stack on this Mac) is running there.
  `yarde up` refuses to start; do not stop the other process — choose another port (`--port auto:<port>`) or ask the user.
- Only touch containers whose names start with `yarde-`. Other containers belong to other tools.
- `yarde security` is a read-only audit. Do not "fix" its findings by changing credentials or network settings without
  the user's approval. `BIND_ADDR` other than loopback is a FAIL by design.
- After a reboot nothing starts by itself: `yarde recover` (= `init` + `up all`).

## Runtime facts (Apple Container)

- A named volume is an ext4 filesystem whose root contains `lost+found` and is owned by root.
  - Images that refuse a non-empty data directory need the data directory **one level below** the mount
    (mount `/var/lib/mysql`, run with `--datadir=/var/lib/mysql/data`; mount the parent of the log dir for Kafka).
  - Images that run as a non-root user cannot write to the volume root. Either the image's entrypoint handles a root
    start (then `--run-as 0:0`), or the definition needs an entrypoint script that prepares the directory.
- Bind mounts must be directories, not single files. Put config files in a directory under the service directory and
  add `BIND_MOUNTS="$SERVICE_DIR/<dir>:<target>:ro"` to `service.conf` by hand (`yarde new` has no flag for it).
- `service.conf` lines are `KEY="value"`, `KEY='value'` or `KEY=<integer>`; inside double quotes only `$SERVICE_DIR/`
  is expanded. `yarde lint` explains anything it rejects.

## Diagnosing

`yarde doctor` (environment, port conflicts, changed definitions) · `yarde logs [-f] [-n N] <svc>` ·
`yarde exec <svc> [cmd]` · `yarde ports` (who holds which host port) · `yarde stats`.

The health command runs inside the container. If a service is healthy but the host gets no answer on its
published port, tell the user: the runtime's port forwarding for the yarde network is not passing data, and the
network has to be recreated (stop the yarde containers, remove the network in the runtime, `yarde init`, `yarde up all`).

## Chrome extension

`yarde extension install` registers the native-messaging host; the user then loads `<checkout>/extension` in
`chrome://extensions` (Developer mode → Load unpacked). The side panel shows state, health, memory/CPU, ports and
connect hints for every service — including ones added with `yarde new` — and can start or stop them.
