# ADR 0001: Transport — on-demand stdio per agent session

- **Status:** Accepted
- **Date:** 2026-05-23
- **Amended:** 2026-09-24 by [ADR-0004](0004-container-runtime-podman.md) —
  rootless Podman replaces Docker; read `docker run` below as `podman run`.
- **Amended:** 2026-10-24 by [ADR-0005](0005-transport-streamable-http.md) —
  Streamable HTTP is now the preferred transport. This per-session stdio
  pattern remains available for upstreams without native Streamable HTTP,
  and the rejection of mixed transports below no longer holds.

## Context

MCP servers communicate over either stdio (a process talks JSON-RPC on its
stdin/stdout to a single client) or streamable HTTP (network, multiplexable).
Most community MCP packages ship with stdio support and some also offer HTTP.

This repo runs each MCP in a Docker container. The host-to-container
communication therefore has to choose between:

1. **On-demand stdio per agent session.** The AI agent invokes `docker run
   -i --rm <image>` per session. stdin/stdout of the docker process are the
   stdio of the MCP server.
2. **Persistent container with stdio↔HTTP bridge.** A long-lived container
   runs the stdio MCP server plus an in-container proxy (e.g., mcp-proxy)
   that translates stdio to HTTP on a localhost port. All agents share that
   container instance.
3. **Docker MCP Gateway / Toolkit.** Docker Inc.'s opinionated stack — a
   catalog of MCP images, a unified gateway endpoint, secret management.

Constraints we care about:

- Host is a headless Linux VM, single user (usually one active AI agent at
  a time).
- Strong preference to minimize third-party dependency surface in personal
  infrastructure.
- Each MCP container must remain hardened (read-only rootfs, no caps, non-
  root). This is transport-independent.

## Decision

Use **on-demand stdio per agent session**. Each AI agent's MCP config does
`docker run -i --rm --read-only --tmpfs /tmp --cap-drop ALL --security-opt
no-new-privileges --env-file ... <image>`. Containers come and go with
sessions.

## Consequences

Positive:

- No third-party dependency on a stdio↔HTTP bridge (e.g., mcp-proxy). The
  container only runs the MCP server itself plus its own dependencies.
- No `compose.yaml`, no port management, no inbound network exposure.
- The container lifecycle matches the agent session: every session gets a
  fresh, hardened container; there is no persistent state to taint between
  sessions or between agents.
- Trivially portable to non-Docker runtimes (`podman run` is near-identical).

Negative:

- Cold-start latency per session (~500ms-2s to `docker run`). Acceptable for
  interactive tool use.
- No shared warm state (cached auth, in-memory tool indexes) across agents
  or sessions. The MCPs we support today (Jira, Confluence, Gerrit) are
  effectively stateless toolservers, so the loss is minimal.
- Each agent's MCP config carries the same long `docker run` argument list.
  Mitigated by `agent-snippets/` and (later) `scripts/render-snippets`.

## Migration path to persistent HTTP

Triggers to revisit:

- Cold-start latency becomes noticeable (e.g., agents that batch many tool
  calls and want warm processes).
- We want a single monitoring/logging endpoint per MCP.
- An MCP we want to support is HTTP-only (no stdio implementation).
- Multiple agents simultaneously hitting the same MCP create concurrent
  `docker run` storms.

When triggered, the migration is bounded:

1. Add `mcp-proxy` (or equivalent stdio↔HTTP bridge) to the base image, or
   for upstreams that already support HTTP natively (Google's
   `gerrit-mcp-server` for example), invoke their HTTP server directly.
2. Add one Quadlet unit per MCP
   (`~/.config/containers/systemd/<mcp>.container`) publishing
   `127.0.0.1:<port>` only. No third-party compose tool.
3. Regenerate `agent-snippets/` to point at URLs instead of `podman run`
   commands.
4. Manage lifecycle with `systemctl --user start|stop <mcp>`.

What survives unchanged: every `Dockerfile`, the env-rendering script,
the manifest, the master env file. The user-visible delta on the agent
side is solely the snippet rewrite.

## HTTP-only-for-gerrit considered

Google's gerrit-mcp-server (the upstream the Gerrit container wraps)
supports HTTP natively in addition to stdio. That raised a question:
should the Gerrit container expose HTTP, since the upstream supports it
out of the box?

Rejected. Two transport patterns in one repo is complexity creep even when
it isn't new-infrastructure creep — reasoning about lifecycle, agent-config
shape, and failure modes per MCP becomes asymmetric. The marginal cost
saved (no entrypoint shim, since Google's HTTP path doesn't need our
env-to-config render dance) is the wrong way around: the shim is ~50 lines
and runs once at start, whereas persistent-lifecycle infrastructure is the
harder thing.

That said, the fact that gerrit-mcp-server natively supports HTTP makes a
future HTTP-everywhere migration easier — the Gerrit container is
half-ready.

## Alternatives considered

- **Persistent HTTP via mcp-proxy**: rejected. mcp-proxy is small but
  the value (sharing across agents) is not realized on a single-user VM, and
  it adds third-party dep surface we don't need yet.
- **Docker MCP Gateway / Toolkit**: rejected. Couples us to Docker Inc.'s
  catalog conventions and Docker Desktop-flavored features. Conflicts with
  our "we own the Dockerfile" goal.
