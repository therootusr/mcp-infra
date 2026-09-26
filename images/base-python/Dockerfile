# Hardened Python base image for mcp-infra MCP containers.
#
# Pinned to the multi-arch index digest. To bump, inspect by image ID (by
# name, podman reports the per-arch digest):
#   podman image inspect --format '{{.Digest}}' \
#     "$(podman pull -q docker.io/library/python:3.12-slim)"
# then update the FROM line below and the "Last bumped" note.
#
# Last bumped: 2026-05-23 against docker.io/library/python:3.12-slim
# Rationale for digest pinning: see docs/adr/0003-image-pinning.md
FROM docker.io/library/python:3.12-slim@sha256:090ba77e2958f6af52a5341f788b50b032dd4ca28377d2893dcf1ecbdfdfe203

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

# Non-root runtime user. Numeric uid/gid avoids host-side ambiguity.
RUN groupadd --system --gid 10001 mcp \
 && useradd  --system --uid 10001 --gid 10001 \
             --home-dir /home/mcp --shell /sbin/nologin --create-home mcp \
 && pip install --upgrade pip

USER mcp
WORKDIR /home/mcp
