# ADR 0003: Image pinning — digest-pin every `FROM`, version-pin every package

- **Status:** Accepted
- **Date:** 2026-05-23
- **Amended:** 2026-09-24 by [ADR-0004](0004-container-runtime-podman.md) —
  base images are fully qualified (`docker.io/library/...`).

## Context

We want reproducible builds and supply-chain integrity for images that run
with credentials inside. Floating tags (`python:3.12-slim`, `mcp-atlassian`
without a version, `git clone main`) silently change underneath us. If a
mid-stream supply-chain compromise occurs upstream, the next rebuild will
incorporate it without us noticing.

## Decision

Three layers of pinning, applied consistently:

1. **Base image** — pinned by image digest (`@sha256:...`) in every `FROM`
   line, with the floating tag retained in a comment for human reference.
   Example:
   ```dockerfile
   # Last bumped: 2026-05-23 against docker.io/library/python:3.12-slim
   FROM docker.io/library/python:3.12-slim@sha256:090ba77e2958f6af52a5341f788b50b032dd4ca28377d2893dcf1ecbdfdfe203
   ```
2. **PyPI / npm packages** — pinned by exact version (`==X.Y.Z` or
   `@X.Y.Z`). Example:
   ```dockerfile
   RUN pip install --no-cache-dir mcp-atlassian==0.21.1
   ```
3. **Git-sourced packages** (no PyPI/npm release) — pinned by commit SHA via
   `git checkout`. Example:
   ```dockerfile
   ARG GERRIT_MCP_COMMIT=e476b3004c4523f7823299a38425ffa282e61a21
   RUN git clone "${REPO}" /opt/x && cd /opt/x && git checkout "${GERRIT_MCP_COMMIT}"
   ```

Every `Dockerfile` keeps a "Last bumped:" comment and brief bump
instructions.

## Consequences

Positive:

- Rebuilds are reproducible by anyone with the repo.
- Upstream supply-chain compromises don't auto-propagate. A bump is an
  explicit, reviewed change.
- Easy to roll back: revert the Dockerfile change.
- The digest is also a precise indicator for "did this base actually change"
  — easier than scanning tag movement.

Negative:

- Bumps are manual today. Stale digests / package versions accumulate.
  Future work: wire Renovate or Dependabot to open PRs for digest and
  package version bumps.
- The bump-instructions comment is content that humans maintain. If a
  rebuild process is automated later, the instructions should move to a
  central spot (`docs/operating.md` or similar).

## Alternatives considered

- **Floating tags everywhere.** Smaller diff churn, but defeats the purpose
  of having a reproducible repo for hardened containers.
- **Pin only base, float package versions.** Inconsistent — the threat model
  is the same for both layers. If we care enough to pin one, we care enough
  to pin both.
- **Pin everything to floating-tag `:latest` and rely on container scanning
  for safety.** Reactive instead of proactive; doesn't give us reproducible
  builds.
