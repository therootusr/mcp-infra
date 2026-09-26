# mcp-infra

Hardened, isolated rootless Podman containers for generic third-party MCP
(Model Context Protocol) servers, configured once and reusable across AI
agents (Claude Code, Cursor, Codex, ...).

In scope: Jira, Confluence, Gerrit.
Out of scope: organization-internal MCP servers — those live in a separate
repo.

For the full architecture, threat model, and ADRs see [`docs/design.md`](docs/design.md).

## Prerequisites

- Rootless Podman ≥ 6.0, first on `PATH` (the snippets call `podman` by name).
- `python3` with PyYAML.
- Build images and run agents as the same user, not via `sudo`: rootless
  image stores are per-user.
- Headless VM: `sudo loginctl enable-linger "$USER"` keeps Podman's runtime
  directory across SSH logouts.

## Quickstart

```sh
# 1. Build images (base-python first, then per-MCP images, all under
#    localhost/mcp-infra/).
scripts/build-images.sh

# 2. Provision credentials.
cp env/env.master.example env/.env.master
chmod 600 env/.env.master
$EDITOR env/.env.master   # fill in real values

# 3. Render per-MCP env files (scopes each MCP to only the keys declared
#    in manifests/mcps.yaml; errors loudly on missing required keys).
scripts/render-envs.py

# 4. Wire your AI agent. See "Wire each agent" below.
```

## Wire each agent

Copy the snippet from `agent-snippets/<agent>/` to the agent's MCP config,
then restart the agent (or its MCP session) so the change is picked up.

| Agent | Copy from | Copy to | Substitutions |
| --- | --- | --- | --- |
| Claude Code | `agent-snippets/claude-code/.mcp.json` | `<project>/.mcp.json` (project-scoped, auto-loaded from the cwd) | `${HOME}` is expanded by Claude Code — works as-is |
| Cursor | `agent-snippets/cursor/mcp.json` | `~/.cursor/mcp.json` (user-scoped) **or** `<project>/.cursor/mcp.json` (project-scoped) | Replace `{{REPO_ROOT}}` with the absolute path to this repo |
| Codex | `agent-snippets/codex/config.toml` | append to `~/.codex/config.toml` (user-scoped) | Replace `{{REPO_ROOT}}` with the absolute path to this repo |

Verify the MCPs are registered:
- **Claude Code**: run `/mcp` inside the session.
- **Cursor**: Settings → MCP.
- **Codex**: listed at startup; also check `codex mcp list` if your version supports it.

## Directory layout

```
mcp-infra/
├── manifests/mcps.yaml         # source of truth: per-MCP image/transport/env_keys
├── images/base-python/         # hardened Python base image
├── mcps/{jira,confluence,gerrit}/  # per-MCP thin Dockerfiles (+ gerrit entrypoint shim)
├── env/env.master.example      # credential template (.env.master is gitignored)
├── generated/                  # gitignored renderer output
├── agent-snippets/{claude-code,cursor,codex}/  # per-agent MCP config examples
├── scripts/
│   ├── build-images.sh
│   ├── render-envs.py
│   └── lib/logging.sh          # shared bash logging helper
└── docs/
    ├── design.md
    └── adr/                    # decisions of architectural weight
```

## Image namespace

All built images live under `localhost/mcp-infra/`:
- `localhost/mcp-infra/base-python:latest`
- `localhost/mcp-infra/jira:0.21.1` (also tagged `:latest`)
- `localhost/mcp-infra/confluence:0.21.1` (also tagged `:latest`)
- `localhost/mcp-infra/gerrit:8263768` (also tagged `:latest`)

Podman keeps local builds under `localhost/`. The `mcp-infra/` part avoids
collisions with other "mcp-*" image stacks (e.g., an org-internal
mcp-central) running on the same host.

## Hardening

Every MCP container runs rootless with: `--read-only`,
`--read-only-tmpfs=false`, `--tmpfs /tmp:rw,noexec,nosuid,nodev`,
`--cap-drop ALL`, `--security-opt no-new-privileges`, `--log-driver=none`,
`--http-proxy=false`, `--pull=never`, `--sig-proxy=false`, `--rm`, a non-root
user (uid 10001), and a single scoped `--env-file`. See `docs/design.md` for
the threat model and why each flag is there.

## Adding a new MCP

1. Add `mcps/<name>/Dockerfile` (`FROM localhost/mcp-infra/base-<runtime>:latest`,
   version-pinned package).
2. Add the MCP under `mcps.<name>` in `manifests/mcps.yaml` with
   `image.tag: localhost/mcp-infra/<name>:<version>` and
   `env_keys: {required, optional}`.
3. Add the needed keys to `env/env.master.example`.
4. Append a snippet to each `agent-snippets/<agent>/` file — copy an existing
   entry so the flag list stays identical.
5. Rebuild: `scripts/build-images.sh <name>`.

## Future work

- Per-MCP egress allowlisting.
- `scripts/render-snippets` to auto-generate agent configs from the manifest.
- Persistent HTTP transport (migration path in `docs/adr/0001-transport.md`).
- Renovate / Dependabot for base-image and package-version bumps.
