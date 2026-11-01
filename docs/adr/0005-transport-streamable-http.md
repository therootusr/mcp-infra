# ADR 0005: Transport — prefer shared Streamable HTTP servers on loopback

- **Status:** Accepted
- **Date:** 2026-10-24
- **Amends:** [ADR-0001](0001-transport.md) — Streamable HTTP is the preferred
  transport. Per-session stdio remains available, and ADR-0001's rejection of
  mixed transports no longer holds.
- **Amends:** [ADR-0004](0004-container-runtime-podman.md) — MCPs served over
  HTTP run detached, without `-i` and `--sig-proxy=false`; both flags still
  apply to stdio MCPs.

## Context

ADR-0001 ran every MCP over stdio, one `podman run -i` container per agent
session. With Claude Code, Cursor and Codex in use, that meant one container
per MCP for every open session; about 30 were running on this VM at the time
of this decision, some for two weeks. Most belonged to Claude Code's
pre-warmed spare processes (`claude bg-spare`), each of which starts every
configured stdio MCP and can live for weeks. ADR-0001 listed this as a
trigger to revisit.

What the MCP specification says (current revision 2026-07-28):

- Two standard transports: stdio and Streamable HTTP. The older HTTP+SSE
  transport is deprecated. stdio is not legacy; moving off it is about
  sharing one server between agents, not about compliance.
- 2026-07-28 makes the protocol stateless (no `initialize` handshake, no
  `Mcp-Session-Id`; capabilities via `server/discover`). Both upstreams are
  on the Python MCP SDK 1.x, which predates it; all three clients negotiate
  down to an older revision.
- Streamable HTTP servers MUST validate `Origin` (DNS rebinding), SHOULD bind
  to localhost when running locally, and SHOULD authenticate connections.
  Binding to 127.0.0.1 is not an authentication boundary: any local process
  can connect.

Both upstreams serve Streamable HTTP themselves: mcp-atlassian with
`--transport streamable-http`, gerrit-mcp-server when `main.py` runs without
`stdio`. No stdio-to-HTTP bridge is needed. The versions pinned at the time
were not safe to expose over HTTP, though:

- mcp-atlassian 0.21.1 had HTTP auth-bypass advisories, fixed in 0.22.0.
- gerrit-mcp-server at `8263768` used `mcp` 1.21.2, whose Host/Origin checks
  are off by default, and wrote the Gerrit password to `server.log`.

## Decision

Streamable HTTP is the preferred transport. An MCP whose upstream serves it
natively runs as one long-lived container shared by every agent, serving
Streamable HTTP on container port 8000 at `/mcp`, published on the host's
127.0.0.1 only at the port its `manifests/mcps.yaml` entry assigns. Agents
connect by URL (`agent-snippets/`). For an upstream without native
Streamable HTTP, the transport is chosen when it is added: stdio per session
(ADR-0001, with ADR-0004's flags) by default, or a bridge if evaluating one
then justifies it.

- **HTTP-safe versions only.** An MCP is exposed over HTTP only on versions
  with no known HTTP auth bypass and with its Host/Origin validation on.
  The current pins are in each Dockerfile (ADR-0003).
- **Lifecycle by hand.** `scripts/mcps.sh` runs `podman run --replace --rm`
  (detached, or attached to troubleshoot) with the ADR-0004 hardening flags,
  minus `-i` and `--sig-proxy=false`, plus `--publish 127.0.0.1:<port>:8000`.
  The servers bind 0.0.0.0 inside the container because rootless Podman
  delivers published-port traffic to the container's non-loopback address.
- **No client authentication.** Protection is loopback-only publishing plus
  each server's own Host/Origin validation, which rejects a non-loopback
  `Host` (421) or a foreign `Origin` (403). The images keep it on although
  the servers bind a non-loopback address; each image's Dockerfile or
  entrypoint says how.
- **Per-product scoping holds over HTTP.** A client can't pass credentials or
  instance URLs in request headers; each server uses only the credentials in
  its env file.
- **Stateless where the upstream offers it**, so a restart can't leave a
  client holding a dead session. Where it doesn't (Gerrit, at the time of
  this decision), the server keeps sessions; upstream code isn't patched to
  change that.
- **Gerrit's dependencies stay as upstream locked them.** Advisories in them
  are triaged for reachability on this HTTP path in
  [`docs/known-issues.md`](../known-issues.md).

Verified on 2026-10-24 against all three servers: `initialize` 200, foreign
`Host` 421, foreign `Origin` 403; injected `X-Atlassian-*` and
`Authorization` headers change neither the Jira tool list nor where calls
go; two clients at once per server; Claude Code 2.1.310 connects to all
three; `scripts/mcps.sh down` stops all three in under a second.

## Consequences

Positive, for MCPs served over HTTP:

- One container per MCP no matter how many agents or sessions, and no cold
  start per session.
- An agent's config is a URL, with no `{{REPO_ROOT}}` substitution, and the
  `podman run` flags live only in `scripts/mcps.sh`.
- The servers exit on SIGTERM, so ADR-0004's `--sig-proxy=false` workaround
  isn't needed.

Negative (accepted):

- Any local process, including other users' processes on the VM, can call
  the tools with your credentials. The Host/Origin checks stop web pages,
  not local processes.
- State is shared across agents for a container's lifetime (caches,
  sessions); ADR-0001's fresh container per session is gone. A restart
  resets it.
- Long-lived servers surface leaks and stalls that per-session containers
  hid. The remedy is `scripts/mcps.sh up <name>`; the current ones are in
  [`docs/known-issues.md`](../known-issues.md).
- Restarting a server that keeps sessions drops them, and a client that
  doesn't re-initialize must then be restarted too (also in
  `docs/known-issues.md`).
- Whatever a server writes to `/tmp`, the only writable path, stays in
  memory for the container's lifetime, so unbounded writes must go elsewhere
  (Gerrit's `server.log` goes to `/dev/null`).
- Server output reaches neither agents (no shared stderr) nor a container
  log (`--log-driver=none`); `scripts/mcps.sh fg <name>` runs one in the
  foreground to troubleshoot.
- The containers need someone to start them, and without linger they may
  stop when the last SSH session ends.
- Cursor's Remote-SSH can auto-forward the loopback ports to the laptop,
  extending the "any local process" exposure to it.
- An MCP run over stdio brings back per-session containers, and agent
  configs that carry `podman run` with ADR-0004's flags, alongside the URLs.

## Alternatives considered

- **Stay on stdio for all MCPs.** Still standard and the most isolated (a
  fresh container per session), but one container per session per MCP is
  the problem this ADR solves.
- **stdio-to-HTTP bridges** (sparfenyuk/mcp-proxy, supergateway,
  punkpeye/mcp-proxy, TBXark/mcp-proxy, FastMCP's proxy, ToolHive,
  agentgateway). Unnecessary for an upstream that serves Streamable HTTP
  natively, and each adds dependency surface. The ones evaluated at the time
  had gaps for this use: no auth or Origin checks (mcp-proxy), a broad
  default bind, verbose logs and a Node base image (supergateway), recent
  advisories and bugs from re-encoding MCP traffic (ToolHive), or a scope
  far beyond the need (agentgateway). mcp-remote solves the reverse
  direction (stdio-only clients); all three agents speak HTTP.
- **Token guard.** A small reverse proxy checking a bearer token (and
  Host/Origin) in front of each server would also stop other local users'
  processes and add defense in depth against Host/Origin bugs. Deferred for
  simplicity.
- **Quadlet / systemd user units.** This VM's static rootless Podman install
  ships no Quadlet generator, and systemd only loads user generators from
  root-owned directories. Manual restarts are acceptable.
- **Unix domain sockets.** None of the three clients supports them.

## Revisit triggers

- The upstreams move to MCP SDK 2.x (spec 2026-07-28, stateless protocol), or
  Gerrit gets a stateless switch: run Gerrit stateless too.
- An MCP is needed whose upstream doesn't serve Streamable HTTP: choose stdio
  or evaluate a bridge for it.
- Moving the containers onto a private Podman network: their names must join
  the Host allowlists (`FASTMCP_HTTP_ALLOWED_HOSTS` for Atlassian; Gerrit's
  allowlist is loopback-only and needs an upstream change).
- Other people get accounts on the VM, or a port must be reachable from
  anywhere but loopback: add the token guard first.
- Wanting the servers to start on boot or restart on failure: Quadlet on a
  Podman install that ships its generator, or plain systemd user units.
