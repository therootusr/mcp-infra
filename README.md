# mcp-infra

Hardened, isolated rootless Podman containers for generic third-party MCP
(Model Context Protocol) servers, configured once and reusable across AI
agents (Claude Code, Cursor, Codex, ...).

In scope: Jira, Confluence, Gerrit.
Out of scope: organization-internal MCP servers — those live in a separate
repo.

The manifest also lists hosted MCP servers that this repo doesn't run, so
each agent's MCP config is generated from one checked-in file.

For the full architecture, threat model, and ADRs see [`docs/design.md`](docs/design.md).

## Prerequisites

- Rootless Podman ≥ 6.0, first on `PATH` (scripts call `podman` by name).
- `python3` with PyYAML, and `curl`.
- [CUE](https://cuelang.org/docs/introduction/installation/) (`cue`), for
  `scripts/render-snippets.sh` only. Tested with v0.18.0, e.g.
  `go install cuelang.org/go/cmd/cue@v0.18.0`.
- Build images and run `scripts/mcps.sh` as the same user, not via `sudo`:
  rootless image stores are per-user.
- Headless VM: `sudo loginctl enable-linger "$USER"` keeps Podman's runtime
  directory, and with it the MCP containers, across SSH logouts. Without it
  the containers may stop when your last SSH session ends.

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

# 4. Start the servers: 1 container per MCP if possible, shared by all agents.
scripts/mcps.sh up
scripts/mcps.sh status

# 5. Render the agent configs into generated/agents/, then wire your AI
#    agents. See "Wire each agent" below.
scripts/render-snippets.sh
```

## Wire each agent

`scripts/render-snippets.sh` writes one MCP config per agent into
`generated/agents/` (git-ignored). Each lists every server in
`manifests/mcps.yaml`: the ones this repo runs as
`http://127.0.0.1:<port>/mcp`, and the hosted ones by their URL. Re-run it
after editing the manifest or the `MCP_NAMES_` keys in `env/.env.master`
(see "Hosted MCPs and per-site names").

Put the generated file where the agent reads its MCP config, then restart
the agent (or its MCP session) so the change is picked up.

| Agent | Generated file | Goes to |
| --- | --- | --- |
| Claude Code | `generated/agents/claude-code/.mcp.json` | `<project>/.mcp.json` (project-scoped, auto-loaded from the cwd) |
| Cursor | `generated/agents/cursor/mcp.json` | `~/.cursor/mcp.json` (user-scoped) **or** `<project>/.cursor/mcp.json` (project-scoped) |
| Codex | `generated/agents/codex/config.toml` | the `[mcp_servers.*]` tables of `~/.codex/config.toml` (user-scoped) |

The two JSON files are complete configs. If the agent's config holds
nothing but these servers, make it a symlink: a re-render rewrites the
generated file in place, so there is nothing to copy afterwards.

```sh
ln -s "$PWD/generated/agents/claude-code/.mcp.json" <project>/.mcp.json
```

Otherwise copy the entries over after each render. Codex keeps its other
settings in the same file, so its tables are always copied; leave out the
bare `[mcp_servers]` line if that file already has one.

Verify the MCPs are registered:
- **Claude Code**: run `/mcp` inside the session.
- **Cursor**: Settings → MCP.
- **Codex**: listed at startup; also check `codex mcp list` if your version supports it.

## Operating the servers

```sh
scripts/mcps.sh status            # state and URL of each MCP
scripts/mcps.sh up [names...]     # start; restarts any that are running
scripts/mcps.sh down [names...]   # stop
scripts/mcps.sh fg <name>         # run one in the foreground (Troubleshooting)
```

- **Restart after re-rendering env files or rebuilding images**
  (`scripts/mcps.sh up`): a running container keeps the env file and image it
  started with.
- **Restart to clear long-running issues** such as leaks and stalls
  (`scripts/mcps.sh up <name>`). The current ones are listed in
  [`docs/known-issues.md`](docs/known-issues.md).
- **After restarting Gerrit, restart Cursor CLI (`cursor-agent`) sessions**:
  they don't reconnect on their own (see
  [`docs/known-issues.md`](docs/known-issues.md)). The Cursor IDE, Claude
  Code and Codex do.
- **Remote-SSH port forwarding**: if you reach this VM through Cursor or
  VS Code Remote-SSH, check the Ports panel. Auto-forwarding the servers'
  81xx ports (from `manifests/mcps.yaml`) would expose them to every process
  on your laptop. Stop any such forwarding and turn it off in your settings
  for the whole range, so ports added later are covered too:

  ```json
  "remote.portsAttributes": {
    "8100-8199": { "onAutoForward": "ignore" }
  }
  ```

- **Troubleshooting**: the containers keep no logs (`--log-driver=none`);
  `up` only reports that a server exited during startup. To see a server's
  output, `scripts/mcps.sh fg <name>` replaces it with a foreground run with
  the same flags. Ctrl-C stops it (for Gerrit, a traceback after "Finished
  server process" is harmless); `scripts/mcps.sh up <name>` puts it back in
  the background.

## Directory layout

```
mcp-infra/
├── manifests/mcps.yaml         # source of truth: per-MCP image/transport/port/env_keys, hosted MCP URLs
├── manifests/agents.cue        # rules and shapes of the generated agent configs
├── images/base-python/         # hardened Python base image
├── mcps/{jira,confluence,gerrit}/  # per-MCP thin Dockerfiles (+ gerrit entrypoint shim)
├── env/env.master.example      # credential template (.env.master is gitignored)
├── generated/                  # gitignored renderer output: env/ and agents/
├── scripts/
│   ├── build-images.sh
│   ├── render-envs.py
│   ├── render-snippets.sh      # per-agent MCP configs from the manifest
│   ├── mcps.sh                 # start / stop / status of the MCP containers
│   └── lib/logging.sh          # shared bash logging helper
└── docs/
    ├── design.md
    └── adr/                    # decisions of architectural weight
```

## Image namespace

All built images live under `localhost/mcp-infra/`:
- `localhost/mcp-infra/base-python:latest`
- `localhost/mcp-infra/jira:0.23.1`
- `localhost/mcp-infra/confluence:0.23.1`
- `localhost/mcp-infra/gerrit:e22d6dd`

Podman keeps local builds under `localhost/`. The `mcp-infra/` part avoids
collisions with other "mcp-*" image stacks (e.g., an org-internal
mcp-central) running on the same host.

## Hardening

`scripts/mcps.sh` runs every MCP container rootless with: `--read-only`,
`--read-only-tmpfs=false`, `--tmpfs /tmp:rw,noexec,nosuid,nodev`,
`--cap-drop ALL`, `--security-opt no-new-privileges`, `--log-driver=none`,
`--http-proxy=false`, `--pull=never`, `--rm`,
`--publish 127.0.0.1:<port>:8000`, a non-root user (uid 10001), and a single
scoped `--env-file`. See `docs/design.md` for the threat model and why each
flag is there.

The servers don't authenticate clients: any process on this VM can call
them with your credentials. They reject requests with a non-loopback `Host`
or a foreign `Origin`, so web pages can't reach them through DNS rebinding
(ADR-0005).

## Adding a new MCP

1. Add `mcps/<name>/Dockerfile` (`FROM localhost/mcp-infra/base-<runtime>:latest`,
   version-pinned package). When possible, it must serve MCP Streamable HTTP on
   `0.0.0.0:8000` at `/mcp` with the server's Host/Origin checks on.
2. Add the MCP under `mcps.<name>` in `manifests/mcps.yaml` with
   `image.tag: localhost/mcp-infra/<name>:<version>`,
   `image.dockerfile: mcps/<name>/Dockerfile`,
   `transport: streamable-http`, a free `port:` (next in the 81xx range) and
   `env_keys: {required, optional}`.
3. Add the needed keys to the git-ignored copy derived from
   `env/env.master.example`.
4. Build and start: `scripts/build-images.sh <name>`, then
   `scripts/mcps.sh up <name>`.
5. Re-render the agent configs (`scripts/render-snippets.sh`): the new
   server is added from the manifest as `http://127.0.0.1:<port>/mcp`.

## Adding another instance of an MCP

To run a second server of an existing MCP against another site, such as a
second Jira, add a manifest entry that reuses its image. The commented-out
`jira-2` entry in `manifests/mcps.yaml` is the worked example. This repo is
checked in, so keep instance names and prefixes free of org or site names.

1. Add `mcps.<name>` to `manifests/mcps.yaml` (or uncomment `jira-2`) with
   the original's `image` and `env_keys` by YAML alias
   (`image: *jira_image`, `env_keys: *jira_env_keys`), a free `port:` (next
   in the 81xx range) and a `master_key_prefix:` such as `JIRA2_`.
2. Add the prefixed keys (`JIRA2_JIRA_URL`, ...) to your `env/.env.master`.
   The container still receives the unprefixed names (`JIRA_URL`, ...).
3. Render and start: `scripts/render-envs.py`, then
   `scripts/mcps.sh up <name>`. No image build is needed.
4. Re-render the agent configs (`scripts/render-snippets.sh`). To list the
   instance under another name there, set `MCP_NAMES_<NAME>` first; see
   "Hosted MCPs and per-site names" below.

## Hosted MCPs and per-site names

Hosted servers such as Atlassian's (`https://mcp.atlassian.com/v2/mcp`) are
not run by this repo, but they are listed in it. Add one under `hosted:` in
`manifests/mcps.yaml` with its `url`, and `scripts/render-snippets.sh` puts
it in every agent config. An entry is a URL and nothing else, which fits
servers the agent signs in to by itself (OAuth) and ones without sign-in.

A server appears in the agent configs under its manifest name. To change
that on this machine, set `MCP_NAMES_<NAME>` in `env/.env.master` to a
comma-separated list of names. `<NAME>` is the manifest name in upper case
with `-` as `_`.

```sh
MCP_NAMES_JIRA_2=<name>                 # one name: lists jira-2 as <name>
MCP_NAMES_ATLASSIAN=<name-1>,<name-2>   # several: one entry each, same URL
```

With OAuth, Atlassian's consent screen grants one site, so plan on one name
per site. The manifest name is dropped unless the list includes it.

When two servers expose the same tools (a second Jira, or one hosted entry
per site), the agent tells them apart mainly by the server name in its
config, since their tool descriptions are identical. `env/.env.master`
isn't checked in, so the names set there can name the org or site; the
names in `manifests/mcps.yaml` can't. If the names alone don't make
it clear, add a line to a local instructions file (such as
`~/.claude/CLAUDE.md` or `~/.codex/AGENTS.md`) saying which server holds
which project keys.

## Future work

- A private Podman network for the MCP containers (their names must join
  the servers' Host allowlists).
- A token guard in front of the servers.
- systemd / Quadlet units (start on boot, restart on failure).
- MCP spec 2026-07-28, once the upstreams move to MCP SDK 2.x.
- Lock files for the Atlassian images' transitive Python dependencies.
- Per-MCP egress allowlisting.
- Renovate / Dependabot for base-image and package-version bumps.
