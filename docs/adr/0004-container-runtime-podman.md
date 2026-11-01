# ADR 0004: Container runtime — rootless Podman

- **Status:** Accepted
- **Date:** 2026-09-24
- **Amends:** ADR-0001 (invocation), ADR-0002 (env-only guarantee), ADR-0003 (registry qualification)
- **Amended:** 2026-10-24 by [ADR-0005](0005-transport-streamable-http.md) —
  MCPs served over HTTP run detached from `scripts/mcps.sh`, which holds
  their `podman run` flags, without `-i` and `--sig-proxy=false`: they exit
  on SIGTERM, and agents don't receive their stderr. Both flags still apply
  to stdio MCPs.

## Context

mcp-infra is moving from Docker to rootless Podman (developed against 6.1.2)
for isolation: there is no root-owned daemon or root-equivalent socket, and
container uids map to unprivileged subordinate host uids, so an MCP process
that escapes its container is neither root nor the user.

The CLI is near-identical, but some Podman defaults would silently break
guarantees this repo documents: (a) `/tmp` is the only writable path, (b) the
scoped `--env-file` is the only env source, (c) nothing outlives the session.
Separately, Podman before 5.8.4 / 6.0 lets a malformed image `Env` entry pull
host variables into the container (CVE-2026-57231), breaking (b).

## Decision

Rootless Podman ≥ 6.0 only, with no Docker compatibility layer. Every
`podman run` overrides the defaults that matter:

| Podman 6.1.2 default | Effect | Fix |
| --- | --- | --- |
| `--read-only` also mounts writable tmpfs (exec allowed) on `/tmp`, `/var/tmp`, `/run` | breaks (a) | `--read-only-tmpfs=false` |
| `--tmpfs` defaults to `nosuid,nodev` (Docker adds `noexec`) | `/tmp` is executable | `--tmpfs /tmp:rw,noexec,nosuid,nodev` |
| `--http-proxy=true` copies the host's `*_proxy` variables in | breaks (b) | `--http-proxy=false` |
| journald (else k8s-file) receives the servers' stdout/stderr | tool results outlive `--rm`: breaks (c) | `--log-driver=none` |
| Local builds are stored as `localhost/...`; short names resolve via registries.conf | a missing image could come from a registry | `localhost/mcp-infra/...` in every reference (tags, `FROM`, manifest, snippets) + `--pull=never` |
| SIGTERM to `podman run` is forwarded to PID 1, which all three servers ignore (as under Docker) | a session ends only on stdin EOF or SIGKILL | `--sig-proxy=false` |

Upstream base images are fully qualified too (`docker.io/library/...`;
ADR-0003).

## Consequences

Positive:

- Beyond Docker parity: only locally built images can run, and an agent's
  SIGTERM ends the session.

Negative:

- Images must be rebuilt under Podman by the user who runs the agents
  (rootless image stores are per-user).
- The repo no longer works with Docker unmodified.
- No `podman logs` for MCP containers; agents keep the servers' stderr.

Accepted differences (no flag):

- No AppArmor profile on rootless containers (Docker applied
  `docker-default`); userns, seccomp, `--cap-drop ALL` and
  `no-new-privileges` remain.
- The host's `/etc/hosts` is copied in (hostnames only; `--hosts-file=none`
  if it ever matters).
- Lifecycle events (ID, image, exit code) go to the journal or Podman's
  events file.
- Podman's per-user state DB holds a container's env while it exists: the
  same trust domain as `env/.env.master`.

## Alternatives considered

- **`podman-docker` shim / `alias docker=podman`**: hides which runtime runs;
  a stale `docker` snippet would silently get Podman's looser defaults.
- **Runtime-agnostic snippets (`${CONTAINER_RUNTIME}`)**: the Podman-only
  flags would need a second snippet set; no current need for Docker.
- **Rootful Podman**: root-owned runtime state; no user-namespace isolation.
- **Rename `Dockerfile` → `Containerfile`**: churn without functional change.
- **`--log-driver=passthrough`** (agent pipes straight to the container):
  refuses to start if any of fds 0–2 is a terminal, and killing `podman run`
  no longer closes the container's stdin.
- **`--init`**: would make only Gerrit honor SIGTERM; `--sig-proxy=false`
  fixes all three.
- **Podman secrets** (no swarm needed, so ADR-0002's objection is gone):
  deferred. The default file driver stores values unencrypted on disk, no
  stronger than the rendered env files, and it would move the audit trail out
  of `manifests/mcps.yaml`. Revisit with a keychain-backed driver.
