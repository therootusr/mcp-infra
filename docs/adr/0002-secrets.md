# ADR 0002: Secrets — central master file + manifest-declared scoping + strict-required renderer

- **Status:** Accepted
- **Date:** 2026-05-23
- **Amended:** 2026-09-24 by [ADR-0004](0004-container-runtime-podman.md) —
  under Podman, the env-file-only guarantee also needs `--http-proxy=false`
  and Podman ≥ 6.0.

## Context

Each MCP needs API credentials. Anti-goals:

- A single credential blob handed to every container — one compromised
  container reads all secrets.
- Many manually-maintained per-MCP env files — drift, duplication,
  hard to audit which container sees which secret.
- Committing secrets to git, even encrypted, on personal infrastructure
  where ergonomics matter more than tamper-evident audit logs.

We want one place to maintain credentials, an explicit machine-readable
declaration of which keys each MCP sees, and loud-failure for missing
required values rather than silent drift.

## Decision

Three artifacts cooperate:

1. **`env/.env.master`** (gitignored, mode 0600 strongly recommended). The
   single source of truth for all credentials across every MCP this repo
   manages. Edited by hand. Template is committed at
   `env/env.master.example` (visible).
2. **`manifests/mcps.yaml`** (committed). For each MCP, declares env keys
   split into `required:` and `optional:`. This is the audit trail — diffing
   this file shows which container's exposure surface changed.
3. **`scripts/render-envs.py`** (committed). Reads master + manifest, emits
   `generated/env/.env.<mcp>` per MCP. Behavior:
   - **Required keys** missing or empty in the master cause the renderer
     to exit non-zero with a message naming the MCP and the absent keys.
   - **Optional keys** missing or empty are silently skipped. They are
     copied into the rendered file only when set.

At container launch, `docker run --env-file generated/env/.env.<mcp>` is the
only mechanism by which credentials enter the container. The master file
never enters any container.

### Why optional vs required?

Several MCPs we support accept more than one authentication mode (e.g.,
Atlassian's USERNAME+API_TOKEN for Cloud vs. PERSONAL_TOKEN for Server/DC).
Marking every credential field "required" would force users to set values
they don't use; treating them all as optional and relying solely on
runtime errors would let typos in the only-actually-required key (the URL)
slip through silently.

The required set in the manifest captures only the truly load-bearing keys
(the URL / host endpoint, without which the MCP cannot even initialize a
client). Auth keys are optional and the upstream MCP errors at runtime when
the credential combination is insufficient.

## Consequences

Positive:

- A new MCP's credential exposure is declared in one place
  (`manifests/mcps.yaml`) and is reviewable in a diff.
- Forgetting to scope is impossible: the renderer is deterministic; you
  cannot accidentally hand a Confluence container a Gerrit token.
- The master file stays gitignored and never enters a container, so even
  if a container is compromised it cannot exfiltrate credentials it was
  never given.
- Adding/rotating a credential is one edit to the master plus a
  `scripts/render-envs.py` rerun.
- Missing required keys fail fast at render time, not at container start.

Negative:

- One render step between editing credentials and running. Mitigated by
  documenting it in the README quickstart and making the script noop-fast.
- Optional keys still rely on runtime validation by the upstream MCP. A
  typo in an optional key name (e.g., `JIRA_USENAME` instead of
  `JIRA_USERNAME`) is silently ignored by the renderer — the upstream would
  fail later with a less obvious error.

## Alternatives considered

- **Per-MCP `.env.<mcp>` files maintained directly, no master.** Less
  abstraction but more drift across files and no single audit point for
  "which container sees which secret".
- **All-required schema (no optional split).** Forces users to set values
  they don't use; UX worse.
- **All-optional schema (no strict mode).** Rejected: it lets typos in the
  URL field slip through silently.
- **SOPS / age-encrypted master in git.** Worthwhile when secrets need to
  sync across machines or be shared with teammates. Personal-use doesn't
  need it; the design doesn't preclude switching to a SOPS-decrypted master
  later (the renderer doesn't care where the master came from).
- **OS keychain integration.** Useful on macOS or for shared workstations.
  The renderer would be modified to pull from keychain instead of disk; the
  rest of the pipeline is unchanged.
- **Docker secrets.** Requires swarm mode; overkill for single-host
  personal infra.
