# Gerrit MCP image. Built FROM the hardened mcp-infra/base-python.
# Uses Google's gerrit-mcp-server (gerrit.googlesource.com), pinned to a
# specific commit. The upstream expects a JSON config file; our entrypoint.py
# renders one to /tmp at container start so the env-file scoping pattern
# (ADR-0002) still applies.
#
# Apt packages:
#   git  -- build-time only, used to fetch the upstream at a pinned commit,
#           then purged before the image is finalized.
#   curl -- runtime. The upstream shells out to `curl` (via
#           asyncio.create_subprocess_exec) for every Gerrit API call; it
#           has no Python HTTP client fallback.
#
# To bump: visit https://gerrit.googlesource.com/gerrit-mcp-server/+log,
# capture the latest commit SHA, update GERRIT_MCP_COMMIT below and the
# "Last bumped" note.
#
# Last bumped: 2026-04-25 against commit 82637684...
FROM mcp-infra/base-python:latest

ARG GERRIT_MCP_COMMIT=82637684fde03080d9d959afc86703a307a05a81
ARG GERRIT_MCP_REPO=https://gerrit.googlesource.com/gerrit-mcp-server

USER root
RUN apt-get update \
 && apt-get install --no-install-recommends -y git curl \
 && git clone "${GERRIT_MCP_REPO}" /opt/gerrit-mcp-server \
 && cd /opt/gerrit-mcp-server \
 && git checkout "${GERRIT_MCP_COMMIT}" \
 && ./build-gerrit.sh \
 && apt-get purge -y git \
 && apt-get autoremove -y \
 && rm -rf /var/lib/apt/lists/* /opt/gerrit-mcp-server/.git /opt/gerrit-mcp-server/build \
 && chown -R mcp:mcp /opt/gerrit-mcp-server \
 && ln -sfn /tmp/server.log /opt/gerrit-mcp-server/server.log

COPY --chown=mcp:mcp --chmod=0755 entrypoint.py /opt/gerrit-mcp-server/entrypoint.py

USER mcp
WORKDIR /opt/gerrit-mcp-server
ENTRYPOINT ["python3", "/opt/gerrit-mcp-server/entrypoint.py"]
