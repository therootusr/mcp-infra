# Design: mcp-infra

## Scope

mcp-infra is a single source of truth for running generic third-party MCP
(Model Context Protocol) servers on a developer's machine so any AI agent
(Claude Code, Cursor, Codex, ...) can consume them with minimal config drift.
Each MCP server runs in its own hardened, rootless Podman container, with
secrets scoped per container.

Out of scope: organization-internal MCP servers (those have their own repo).

Target environment: headless Linux VM, single user. macOS adaptation is
documented but not implemented.

### Upstream MCP package landscape

The generic-MCP ecosystem is uneven. Today this repo uses:

- **Atlassian Jira + Confluence**: community package `sooperset/mcp-atlassian`
  (PyPI). Atlassian's first-party offering (Rovo MCP) is **cloud-hosted-remote
  only**; there is no self-hostable Atlassian-official MCP for Server/Data
  Center. The community package supports both Cloud and Server/DC.
- **Gerrit**: Google's `gerrit-mcp-server` from gerrit.googlesource.com,
  pinned to a commit (no PyPI release). The project carries a "not officially
  supported Google product" disclaimer but is hosted under the canonical
  Gerrit project namespace. The upstream uses a JSON config file rather than
  env vars; mcp-infra renders the config from env vars at container start so
  the env-file scoping pattern still applies (see "Gerrit env-to-config
  shim" below).

## Components

| Component | Path | Purpose |
| --- | --- | --- |
| Manifest | `manifests/mcps.yaml` | Single source of truth: per-MCP image, transport, env keys (required + optional) |
| Master env | `env/.env.master` (gitignored) | All MCP credentials in one place; never read directly by containers |
| Env example | `env/env.master.example` (visible) | Template documenting required + optional keys |
| Env renderer | `scripts/render-envs.py` | Reads master + manifest; errors on missing required keys; writes per-MCP env files into `generated/env/` |
| Image builder | `scripts/build-images.sh` | Builds base images first, then each MCP image with `podman build`, tagging under `localhost/mcp-infra/` |
| Logging library | `scripts/lib/logging.sh` | `f_log_info` / `f_log_warn` / `f_log_error` / `f_log_fatal` for bash scripts in scripts/ |
| Base images | `images/base-python/Dockerfile` (Python only today; `base-node` later) | Hardening defaults, non-root user, minimal toolchain |
| MCP images | `mcps/<name>/Dockerfile` | Thin wrappers on a base; install the MCP package, set entrypoint |
| Gerrit entrypoint shim | `mcps/gerrit/entrypoint.py` | Renders `/tmp/gerrit_config.json` from env vars then `execv`'s the upstream stdio server |
| Agent snippets | `agent-snippets/<agent>/...` | Hand-written examples showing canonical `podman run -i` invocation |
| ADRs | `docs/adr/000N-*.md` | Decisions of architectural weight |

## Request flow (on-demand stdio)

```
AI agent (Claude Code, Cursor, ...)
   |
   |  reads agent-snippet config:
   |    command: podman
   |    args: ["run", "-i", "--rm", "--read-only", ...,
   |            "--env-file", ".../generated/env/.env.<mcp>",
   |            "localhost/mcp-infra/<mcp>:latest"]
   v
podman run spawns a fresh rootless container per agent session
   |
   |  container starts: ENTRYPOINT is the MCP server,
   |  reading JSON-RPC frames on stdin and writing on stdout.
   |  MCP server reads credentials from env vars supplied via --env-file.
   v
MCP server calls the upstream API (Jira / Confluence / Gerrit)
   |
   v
Response flows back: server -> stdout -> agent
   |
   v
Agent session ends -> server exits -> container removed via --rm
   -> no lingering state
```

No daemon, no persistent containers, no compose, no ports, no inbound
exposure. See `docs/adr/0001-transport.md` for why this transport was chosen
and what triggers a switch to persistent HTTP.

## Security

### Assets we protect

- API tokens for each integrated service (Jira, Confluence, Gerrit).
- The integrity of the MCP server process inside the container.
- The host filesystem: contained processes must not be able to escape to
  modify host state.

### Threat model

| Adversary | Vector | Mitigation |
| --- | --- | --- |
| Malicious or compromised MCP package | Code executes inside the container | Pinned versions; non-root user; dropped capabilities; read-only rootfs; no-new-privileges |
| Container escape via a runtime bug | Breaking out of the container's namespaces | Rootless: no root daemon or socket; uid 10001 maps to an unprivileged subordinate host uid, so an escaped process is neither root nor you (can't read your 0600 files, e.g. `env/.env.master`) |
| Sibling process on host attempting to read another MCP's env | Reading process env / files | Per-container env-file scoping; rendered files are mode 0600; one container only ever receives its own scoped file |
| Compromised base image (supply chain) | New release contains malicious code | Digest pinning (see `docs/adr/0003-image-pinning.md`); Podman ≥ 6.0 (CVE-2026-57231: a malformed image `Env` entry could pull in host env vars) |
| Registry-supplied image run with credentials | A missing local image resolved or pulled from a registry (e.g. a squatted `mcp-infra` namespace) | `localhost/mcp-infra/...` references + `--pull=never` |
| Tool output retained on the host | Runtime logs of container stdout/stderr (issues, pages, diffs) outliving `--rm` | `--log-driver=none` |
| Cross-session state pollution | Cache poisoning / persistent attacker foothold | `--rm` + read-only rootfs: each session is a fresh, ephemeral container |
| Compromised host kernel | Escape via shared kernel | **Out of scope.** Container isolation is not a security boundary against a compromised kernel. |

### Hardening defaults

Every MCP container is run with the following flags (ADR-0004 explains the
Podman-specific ones):

| Flag | Purpose |
| --- | --- |
| `--read-only` | Root filesystem cannot be written to at runtime |
| `--read-only-tmpfs=false` | No implicit writable mounts: `/run`, `/var/tmp`, `/dev` and `/dev/shm` stay read-only |
| `--tmpfs /tmp:rw,noexec,nosuid,nodev` | The only writable path (besides the container-private `/dev/mqueue`): in-memory, non-executable |
| `--cap-drop ALL` | Drops every Linux capability; MCPs need none |
| `--security-opt no-new-privileges` | setuid binaries cannot escalate |
| `--rm` | Container is removed on exit; no lingering state |
| `--log-driver=none` | Tool output reaches only the agent; no container log outlives `--rm` |
| `--http-proxy=false` | Host proxy variables aren't copied in; the env file is the only env source |
| `--pull=never` + `localhost/mcp-infra/...` | Only locally built images run |
| `--sig-proxy=false` | SIGTERM ends `podman run`, closing the server's stdin so it exits (all three servers ignore a forwarded SIGTERM) |
| Non-root `USER mcp` (uid 10001) | Process inside runs unprivileged |
| `--env-file .../generated/env/.env.<mcp>` | Only the scoped env file is mounted |

Write boolean flags as one token (`"--http-proxy=false"`): a separate
`"false"` is parsed as the image name.

Outbound network is currently unrestricted. Per-MCP egress allowlisting is
a planned future enhancement (the design does not block this — see "Future
work" below).

### Secrets flow

```
env/.env.master (gitignored, mode 0600 strongly recommended)
       |
       |  scripts/render-envs.py reads master + manifests/mcps.yaml
       |  - required keys missing/empty -> non-zero exit with the missing keys named
       |  - optional keys missing/empty -> silently skipped
       v
generated/env/.env.<mcp>  (gitignored, mode 0600, scoped to that MCP)
       |
       |  passed via `podman run --env-file ...`
       v
container env vars, visible only to the MCP server process inside
```

The master file never enters a container. The renderer enforces scoping by
construction: a container can only see the keys its manifest entry declares.
The manifest's `env_keys: {required, optional}` split is the audit trail —
diffing it is how you review changes to which container can see which secret.

## Gerrit env-to-config shim

Google's gerrit-mcp-server reads its configuration from a JSON file (path
controlled by `GERRIT_CONFIG_PATH` env var, default
`gerrit_mcp_server/gerrit_config.json` next to the install). To keep our
env-file scoping intact, the image ships an entrypoint shim
(`mcps/gerrit/entrypoint.py`) that:

1. Reads our `GERRIT_*` env vars (delivered by `--env-file`).
2. Renders `/tmp/gerrit_config.json` — `/tmp` is the writable tmpfs mount,
   so the container's `--read-only` rootfs is unaffected.
3. Sets `GERRIT_CONFIG_PATH=/tmp/gerrit_config.json` and `PYTHONPATH`.
4. `execv`'s the upstream's bundled venv python at `gerrit_mcp_server/main.py stdio`.

This adds about 50 lines of Python but lets the Gerrit container fit the same
operational pattern as Jira and Confluence (env vars in, stdio MCP out).

The upstream additionally appends to a hardcoded `server.log` at its install
root (`/opt/gerrit-mcp-server/server.log`) and exposes no knob to relocate
it. To keep the `--read-only` rootfs intact, the Gerrit Dockerfile
pre-creates that path as a symlink to `/tmp/server.log`, so the log lands on
the tmpfs mount and is discarded when the container exits — consistent with
the per-session ephemeral-container model (see ADR-0001).

The upstream also uses `curl` (a subprocess via
`asyncio.create_subprocess_exec`) as its HTTP client for every Gerrit API
call — there is no pure-Python path. The Gerrit Dockerfile therefore keeps
the `curl` apt package installed at runtime, in contrast to `git` (which is
build-time only, used to fetch the pinned upstream commit and then purged).
This is the one place the Gerrit image diverges from Jira/Confluence, whose
`mcp-atlassian` upstream uses an in-process Python HTTP client and needs no
extra system tools.

## Operating the stack

### First-time setup

```sh
# 0. Meet the README prerequisites.

# 1. Build images
scripts/build-images.sh

# 2. Provision credentials
cp env/env.master.example env/.env.master
chmod 600 env/.env.master
$EDITOR env/.env.master    # fill in real values

# 3. Render per-MCP env files
scripts/render-envs.py

# 4. Wire an agent — copy a snippet from agent-snippets/<agent>/ into the
#    agent's MCP config. The claude-code snippet uses ${HOME} expansion
#    and works as-is. For cursor and codex, substitute {{REPO_ROOT}} with
#    the absolute path to this repo.
```

### Adding a new MCP

1. Pick a runtime (Python or Node). If a base image for that runtime is
   missing, add `images/base-<runtime>/Dockerfile` (digest-pinned,
   fully-qualified `FROM`; ADR-0003) and update the `BASES` array in
   `scripts/build-images.sh`.
2. Add a per-MCP directory `mcps/<name>/Dockerfile`
   (`FROM localhost/mcp-infra/base-<runtime>:latest`). Pin the upstream
   package version (PyPI release, npm release, or git commit SHA).
3. Add a manifest entry under `mcps.<name>` declaring image
   (`tag: localhost/mcp-infra/<name>:<version>`), transport, and env_keys
   split into `required:` / `optional:`.
4. Add the keys to `env/env.master.example` with comments distinguishing
   required vs optional.
5. Add a snippet entry for each agent under `agent-snippets/<agent>/`, copied
   from an existing entry so the flag list stays identical.

### Rebuilding after upgrades

```sh
# Bump a base image: capture the floating tag's multi-arch index digest.
# Inspect by image ID -- by name, podman reports the per-arch digest.
podman image inspect --format '{{.Digest}}' \
  "$(podman pull -q docker.io/library/python:3.12-slim)"
# Update images/base-python/Dockerfile FROM line.

scripts/build-images.sh   # rebuilds bases first, then all MCPs
```

## macOS adaptation points

Items that would need to change to run this on macOS:

- **Container runtime**: `podman machine` (Podman Desktop drives it too); the
  remote `podman` client reads `--env-file` on the Mac, and the hardening
  flags apply unchanged inside the VM.
- **Networking**: macOS containers run inside a Linux VM. Outbound from
  containers to third-party APIs works fine. If a user later wants per-MCP
  egress allowlisting via host iptables/nftables, that won't translate to mac
  and a different mechanism (e.g., container network policies via the
  runtime) would be needed.
- **Secret store**: this design keeps the master env file on disk. macOS
  users may want to integrate Keychain. The renderer (`scripts/render-envs.py`)
  is the right place to swap in a different source. The container interface
  stays unchanged.
- **Filesystem perms**: macOS `chmod 600` works; `useradd --system --uid
  10001` runs inside the container regardless of host.
- **`/tmp` semantics**: `--tmpfs /tmp` uses container-local memory; identical
  behavior across hosts.

## Future work

- **Persistent HTTP transport**: add mcp-proxy to the base image (or use
  HTTP-native upstreams like Google's gerrit-mcp-server directly), add one
  Quadlet unit per MCP, swap agent snippets to URLs. Migration path detailed
  in `docs/adr/0001-transport.md`. Trigger: a use-case where warm-cache or
  single-monitoring-endpoint actually pays off.
- **Per-MCP egress allowlisting**: a Podman network with per-container
  outbound rules, scoped to the API host each MCP needs.
- **`scripts/render-snippets`**: auto-generate `agent-snippets/` content from
  `manifests/mcps.yaml` so adding a new MCP doesn't require copy-paste.
- **Renovate / Dependabot**: auto-bump digest-pinned base images and pinned
  MCP package versions.
- **macOS port**: see "macOS adaptation points" above; mostly mechanical.
