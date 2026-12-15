# Design: mcp-infra

## Scope

mcp-infra is a single source of truth for running generic third-party MCP
(Model Context Protocol) servers on a developer's machine so any AI agent
(Claude Code, Cursor, Codex, ...) can consume them with minimal config drift.
Each MCP server runs in its own hardened, rootless Podman container, with
secrets scoped per container. Each container is long-lived, serves MCP
Streamable HTTP on 127.0.0.1, and is shared by every agent (ADR-0005).

Out of scope: organization-internal MCP servers (those have their own repo).

Target environment: headless Linux VM, single user. macOS adaptation is
documented but not implemented.

### Upstream MCP package landscape

The generic-MCP ecosystem is uneven. Today this repo uses:

- **Atlassian Jira + Confluence**: community package `sooperset/mcp-atlassian`
  (PyPI). Atlassian's first-party offering (Rovo MCP) is **cloud-hosted-remote
  only**; there is no self-hostable Atlassian-official MCP for Server/Data
  Center. The community package supports both Cloud and Server/DC. The
  Confluence image patches it at build time so search and page fetch don't
  request page history, which some Server/DC pages answer with HTTP 500
  (`mcps/confluence/Dockerfile`).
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
| Manifest | `manifests/mcps.yaml` | Single source of truth: per-MCP image, transport, host port, env keys (required + optional), and an optional master-key prefix for instances that share an image; also the URLs of hosted MCPs this repo only lists |
| Master env | `env/.env.master` (gitignored) | All MCP credentials in one place; never read directly by containers. Also the local server names for agent configs (`MCP_NAMES_<NAME>`) |
| Env example | `env/env.master.example` (visible) | Template documenting required + optional keys |
| Env renderer | `scripts/render-envs.py` | Reads master + manifest; errors on missing required keys; writes per-MCP env files into `generated/env/` |
| Image builder | `scripts/build-images.sh` | Builds base images first, then each distinct MCP image once (from its manifest `image.dockerfile`) with `podman build`, tagging under `localhost/mcp-infra/` |
| MCP lifecycle | `scripts/mcps.sh` | `up` / `down` / `status` / `fg`: runs each MCP container (detached, or attached for `fg`) with the hardening flags, published on `127.0.0.1:<port>` |
| Logging library | `scripts/lib/logging.sh` | `f_log_info` / `f_log_warn` / `f_log_error` / `f_log_fatal` for bash scripts in scripts/ |
| Base images | `images/base-python/Dockerfile` (Python only today; `base-node` later) | Hardening defaults, non-root user, minimal toolchain |
| MCP images | `mcps/<name>/Dockerfile` | Thin wrappers on a base; install the MCP package, set entrypoint |
| Gerrit entrypoint shim | `mcps/gerrit/entrypoint.py` | Renders `/tmp/gerrit_config.json` from env vars then `execv`'s the upstream server in HTTP mode |
| Agent config renderer | `scripts/render-snippets.sh`, `manifests/agents.cue` | Writes each agent's MCP config into `generated/agents/` from the manifest; the CUE file holds the rules and the output shapes (see "Agent configs") |
| ADRs | `docs/adr/000N-*.md` | Decisions of architectural weight |

## Request flow (shared Streamable HTTP)

```
scripts/mcps.sh up
   |
   |  podman run -d --replace --rm --read-only ... \
   |    --env-file generated/env/.env.<mcp> \
   |    --publish 127.0.0.1:<port>:8000 <the MCP's image.tag>
   v
one long-lived rootless container per MCP: the MCP server listens on
port 8000 inside it and reads credentials from env vars (--env-file)

AI agents (Claude Code, Cursor, Codex, ...), any number at once
   |
   |  generated agent config: http://127.0.0.1:<port>/mcp
   |  MCP JSON-RPC in HTTP POSTs; responses as JSON or an SSE stream
   v
127.0.0.1:<port> on the host -> rootless Podman port forwarding -> :8000
   |
   v
MCP server checks Host and Origin (421 / 403 on a mismatch), runs the
tool, calling the upstream API (Jira / Confluence / Gerrit)
   |
   v
Response flows back in the same HTTP exchange

scripts/mcps.sh down -> SIGTERM -> server exits -> container removed (--rm)
```

No daemon beyond the containers, no compose, nothing published beyond the
host's loopback. Ports come from `manifests/mcps.yaml` (jira 8101,
confluence 8102, gerrit 8103). See `docs/adr/0005-transport-streamable-http.md`
for why this transport was chosen and what was rejected;
`docs/adr/0001-transport.md` records the per-session stdio pattern, still
available for an upstream without native Streamable HTTP.

## Agent configs

```
manifests/mcps.yaml                     env/.env.master (gitignored)
  mcps.<name>.port                        MCP_NAMES_<NAME>=<name>[,<name>...]
  hosted.<name>.url                             |
       |                                        |  only these lines are read
       v                                        v
scripts/render-snippets.sh: cue export manifests/agents.cue + the manifest
       |  - a rule in agents.cue broken -> non-zero exit, nothing written
       v
generated/agents/<agent>/...  (gitignored; one MCP config per agent)
```

Each agent's config lists every server in the manifest: an MCP run here as
`http://127.0.0.1:<port>/mcp`, and a `hosted` one, which this repo only
lists, by its `url`. A hosted entry holds nothing but that URL, so it fits
servers the agent signs in to by itself or that need no sign-in.

The manifest is checked in, so its names stay free of org and site names.
The names an agent sees can still say which site a server is for:
`MCP_NAMES_<NAME>` in the master replaces a server's manifest name with one
or more local names. Several names give one entry each with the same URL,
which is how one hosted server is listed once per site.

`manifests/agents.cue` states the rules as constraints: the fields an entry
may have, the characters a name may use, and that no two servers end up
with one name. `cue` reports a broken rule by the path of the value that
breaks it, and the script then writes none of the files.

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
| Any local process, or another user on the VM | Connects to `127.0.0.1:<port>` and calls tools with your credentials | **Accepted** (no client token; ADR-0005). Ports are published on loopback only, so nothing off the VM can connect |
| Web page in a browser (DNS rebinding) | Makes the browser send requests to `127.0.0.1:<port>` | Each server validates `Host` and `Origin`: a non-loopback `Host` gets 421, a foreign `Origin` 403 |
| Port forwarded off the VM | Cursor / VS Code Remote-SSH auto-forwards the servers' 81xx ports to the laptop's localhost, where the laptop's processes can reach them | Publish on 127.0.0.1 only; turn off auto-forwarding for 8100–8199 (README) |
| A client sending its own Atlassian URL or credentials in request headers | Makes Confluence tools appear in the Jira container (or vice versa), breaking per-product scoping | `IGNORE_HEADER_AUTH=true` in the Atlassian images |
| State shared across agents | A poisoned cache or session in a long-lived container affects every agent until it restarts | Read-only rootfs (only `/tmp` is writable, in memory); `scripts/mcps.sh up <name>` replaces the container with a fresh one. **Accepted:** state lives as long as the container (ADR-0005) |
| Compromised host kernel | Escape via shared kernel | **Out of scope.** Container isolation is not a security boundary against a compromised kernel. |

### Hardening defaults

`scripts/mcps.sh` runs every MCP container with the following flags
(ADR-0004 explains the Podman-specific ones):

| Flag | Purpose |
| --- | --- |
| `--read-only` | Root filesystem cannot be written to at runtime |
| `--read-only-tmpfs=false` | No implicit writable mounts: `/run`, `/var/tmp`, `/dev` and `/dev/shm` stay read-only |
| `--tmpfs /tmp:rw,noexec,nosuid,nodev` | The only writable path (besides the container-private `/dev/mqueue`): in-memory, non-executable |
| `--cap-drop ALL` | Drops every Linux capability; MCPs need none |
| `--security-opt no-new-privileges` | setuid binaries cannot escalate |
| `--rm` | Container is removed when it stops; a restart starts from the image |
| `--log-driver=none` | No container log of the servers' output (which can include tool results) is kept |
| `--http-proxy=false` | Host proxy variables aren't copied in; the env file is the only env source |
| `--pull=never` + `localhost/mcp-infra/...` | Only locally built images run |
| `--publish 127.0.0.1:<port>:8000` | Reachable from the host's loopback only; the servers don't authenticate clients (ADR-0005) |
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
       |  - master_key_prefix P -> key K is read as PK and written as K
       |  - two entries reading the same master key -> non-zero exit, nothing written
       v
generated/env/.env.<mcp>  (gitignored, mode 0600, scoped to that MCP)
       |
       |  passed by scripts/mcps.sh via `podman run --env-file ...`
       v
container env vars, visible only to the MCP server process inside
```

The master file never enters a container. The renderer enforces scoping by
construction: a container can only see the keys its manifest entry declares.
The manifest's `env_keys: {required, optional}` split is the audit trail —
diffing it is how you review changes to which container can see which secret.
An aliased `env_keys` block (`*jira_env_keys`) applies to every entry that
uses it.

Instances of one image keep separate credentials in the one master file
through `master_key_prefix`: `jira-2` (prefix `JIRA2_`, the manifest's
commented-out example) reads `JIRA2_JIRA_URL` and its container receives
`JIRA_URL`, while `jira` (no prefix) reads `JIRA_URL` itself. Neither entry
can read the other's keys: the renderer exits when two entries read the same
master key, so an instance added without its own prefix can't quietly get the
original's credentials.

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
4. `execv`'s the upstream's bundled venv python at
   `gerrit_mcp_server/main.py --host 0.0.0.0 --port 8000`, which serves
   Streamable HTTP at `/mcp`.

This adds about 50 lines of Python but lets the Gerrit container fit the same
operational pattern as Jira and Confluence (env vars in, Streamable HTTP
out).

Binding 0.0.0.0 inside the container doesn't switch off the upstream's
Host/Origin checks: the `mcp` SDK derives them (loopback names only) when
the server object is constructed with its default 127.0.0.1 host, and
`--host` only changes the address uvicorn binds. Gerrit has no stateless
mode, so it keeps MCP sessions; [`known-issues.md`](known-issues.md) lists
the current issues with them.

The upstream additionally appends to a hardcoded `server.log` at its install
root (`/opt/gerrit-mcp-server/server.log`) and exposes no knob to relocate
it. It logs every curl command and every Gerrit response body (twice), with
no rotation. The Gerrit Dockerfile pre-creates that path as a symlink to
`/dev/null`: the write can't fail on the `--read-only` rootfs, and it can't
grow on the RAM-backed `/tmp` of a long-lived container either.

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

# 4. Start the servers (one container per MCP, shared by all agents)
scripts/mcps.sh up

# 5. Render the agent configs into generated/agents/, then wire an agent
#    (README, "Wire each agent").
scripts/render-snippets.sh
```

A running container keeps the env file and image it started with. After
re-rendering env files or rebuilding images, run `scripts/mcps.sh up` (or
`up <name>`) again; it replaces running containers.

### Adding a new MCP

1. Pick a runtime (Python or Node). If a base image for that runtime is
   missing, add `images/base-<runtime>/Dockerfile` (digest-pinned,
   fully-qualified `FROM`; ADR-0003) and update the `BASES` array in
   `scripts/build-images.sh`.
2. Add a per-MCP directory `mcps/<name>/Dockerfile`
   (`FROM localhost/mcp-infra/base-<runtime>:latest`). Pin the upstream
   package version (PyPI release, npm release, or git commit SHA). Prefer
   an upstream that serves MCP Streamable HTTP natively: the image serves
   it on `0.0.0.0:8000` at `/mcp`, with the server's Host/Origin validation
   on for loopback names, so a request with a foreign `Host` header is
   rejected. An upstream without it needs its transport chosen first
   (ADR-0005); `scripts/mcps.sh` runs only HTTP MCPs today, and these
   steps cover those.
3. Add a manifest entry under `mcps.<name>` declaring image
   (`tag: localhost/mcp-infra/<name>:<version>`,
   `dockerfile: mcps/<name>/Dockerfile`),
   `transport: streamable-http`, a free host `port:` (next in the 81xx
   range), and env_keys split into `required:` / `optional:`.
4. Add the keys to `env/env.master.example` with comments distinguishing
   required vs optional.
5. Build and start it: `scripts/build-images.sh <name>`, then
   `scripts/mcps.sh up <name>`.
6. Re-render the agent configs: `scripts/render-snippets.sh` adds the
   server from its manifest entry.

To run another instance of an existing MCP (e.g. a second Jira site), reuse
its image instead; see "Adding another instance of an MCP" in the README.

### Rebuilding after upgrades

```sh
# Bump a base image: capture the floating tag's multi-arch index digest.
# Inspect by image ID -- by name, podman reports the per-arch digest.
podman image inspect --format '{{.Digest}}' \
  "$(podman pull -q docker.io/library/python:3.12-slim)"
# Update images/base-python/Dockerfile FROM line.

scripts/build-images.sh   # rebuilds bases first, then all MCPs
scripts/mcps.sh up        # restart the servers on the new images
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

- **Private Podman network**: put the MCP containers on their own network,
  reachable from other containers on it as well as from localhost. Their
  container names must then join the Host allowlists:
  `FASTMCP_HTTP_ALLOWED_HOSTS` for Atlassian; Gerrit's allowlist is
  loopback-only and would need an upstream change.
- **Token guard**: a small reverse proxy checking a bearer token in front of
  each server, so other local users' processes can't call the tools
  (ADR-0005).
- **systemd / Quadlet**: start on boot and restart on failure, once Podman
  is installed with its Quadlet generator.
- **MCP 2026-07-28 (stateless protocol)**: waits on the upstreams moving to
  MCP SDK 2.x; would also end Gerrit's session caveats.
- **Lock files for transitive Python dependencies** of the Atlassian images
  (Gerrit already installs from upstream's `uv.lock`).
- **Per-MCP egress allowlisting**: a Podman network with per-container
  outbound rules, scoped to the API host each MCP needs.
- **Renovate / Dependabot**: auto-bump digest-pinned base images and pinned
  MCP package versions.
- **macOS port**: see "macOS adaptation points" above; mostly mechanical.
