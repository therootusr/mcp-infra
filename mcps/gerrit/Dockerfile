# To bump: take the latest commit from
# https://gerrit.googlesource.com/gerrit-mcp-server/+log, then update
# GERRIT_MCP_COMMIT and this note.
# Last bumped: 2026-10-24 to e22d6ddd... (branch master).
FROM localhost/mcp-infra/base-python:latest

ARG GERRIT_MCP_COMMIT=e22d6dddd9e8a9fc8f889d4ca5ca709c43abe877
ARG GERRIT_MCP_REPO=https://gerrit.googlesource.com/gerrit-mcp-server

# curl stays installed: upstream shells out to it for every Gerrit API call.
# requirements.txt hash-pins uv but puts each --hash on its own line, which pip
# rejects; join them. `uv sync --locked` installs exactly upstream's uv.lock,
# without the dev extras that build-gerrit.sh adds.
# server.log is a hardcoded path that upstream appends every curl command and
# response body to, unrotated; point it at /dev/null.
USER root
RUN apt-get update \
 && apt-get install --no-install-recommends -y git curl \
 && git clone "${GERRIT_MCP_REPO}" /opt/gerrit-mcp-server \
 && cd /opt/gerrit-mcp-server \
 && git checkout "${GERRIT_MCP_COMMIT}" \
 && python3 -c 'import re; print(re.sub(r"\s*\\?\n\s+(?=--hash)", " ", open("requirements.txt").read()))' > /tmp/uv-requirements.txt \
 && pip install --require-hashes -r /tmp/uv-requirements.txt \
 && uv sync --locked --no-cache \
 && pip uninstall -y uv \
 && apt-get purge -y git \
 && apt-get autoremove -y \
 && rm -rf /var/lib/apt/lists/* /tmp/uv-requirements.txt /opt/gerrit-mcp-server/.git /opt/gerrit-mcp-server/build \
 && chown -R mcp:mcp /opt/gerrit-mcp-server \
 && ln -sfn /dev/null /opt/gerrit-mcp-server/server.log

COPY --chown=mcp:mcp --chmod=0755 entrypoint.py /opt/gerrit-mcp-server/entrypoint.py

USER mcp
WORKDIR /opt/gerrit-mcp-server
ENTRYPOINT ["python3", "/opt/gerrit-mcp-server/entrypoint.py"]
