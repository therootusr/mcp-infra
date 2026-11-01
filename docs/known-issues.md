# Known issues

Issues in the versions this repo pins, and how they are handled. This is a
living document: review it on every version bump, and delete an entry once a
pinned version fixes it. The current pins are in each `mcps/<name>/Dockerfile`;
the decisions behind the setup are in [`adr/`](adr/).

## Gerrit

### MCP sessions are never freed

- **Affects:** `mcp` 1.29.0, from upstream's `uv.lock` (CVE-2026-59951).
- **Symptom:** the server opens a session for every request without an
  `Mcp-Session-Id` and never frees it. It does so before its Host/Origin
  check, so readiness probes and rejected (421/403) requests count too:
  anything that can reach the port can grow its memory.
- **Workaround:** `scripts/mcps.sh up gerrit`, then restart Cursor CLI
  sessions (see [Clients](#clients)).
- **Remove when:** Gerrit runs stateless (ADR-0005 revisit triggers). `mcp`
  ≥ 1.30 alone only bounds the growth: its 30-minute idle timeout makes idle
  clients re-initialize, which the Cursor CLI doesn't.

### Advisories in locked dependencies, accepted as unreachable

- **Affects:** starlette 1.0.0 (fixed in 1.3.1) and python-multipart 0.0.29
  (fixed in 0.0.31), from upstream's `uv.lock`.
- **Why accepted:** none is reachable on this HTTP path. Neither upstream nor
  the SDK reads `request.url` or uses `HTTPEndpoint` or `StaticFiles`, and
  form parsing happens only in the SDK's OAuth routes, which aren't mounted.
- **Remove when:** upstream's lock reaches the fixed versions. Until then,
  re-check reachability on every bump.

## mcp-atlassian (Jira, Confluence)

### Socket leak and stalls in long-running HTTP mode

- **Affects:** 0.23.1; open upstream when it was pinned.
- **Symptom:** a socket leak (#1682), and slow calls that stall other
  clients (#1643).
- **Workaround:** `scripts/mcps.sh up jira` (or `confluence`).
- **Remove when:** a pinned release fixes them.

### Confluence Server/DC answers HTTP 500 for page history

- **Affects:** 0.22+ (page fetch) and 0.23+ (search), which expand page
  history.
- **Symptom:** Confluence Server/DC answers HTTP 500 for some pages'
  history, failing the whole call.
- **Workaround:** `mcps/confluence/Dockerfile` patches both requests at
  build time to skip history, so results lack created/updated/author, as in
  0.21. The patch fails the build if upstream changes those lines.
- **Remove when:** upstream tolerates the 500; then drop the patch.

## Clients

### Cursor CLI doesn't reconnect after a Gerrit restart

- **Affects:** the Cursor CLI (`cursor-agent`), with servers that keep
  sessions (Gerrit).
- **Symptom:** after the server restarts, the CLI doesn't re-initialize its
  lost session. The Cursor IDE, Claude Code and Codex reconnect on their own.
- **Workaround:** restart `cursor-agent` sessions after restarting Gerrit.
- **Remove when:** the CLI re-initializes, or Gerrit runs stateless.
