# Jira MCP image. Built FROM the hardened base-python.
# Uses sooperset/mcp-atlassian. At runtime the container is given only Jira
# credentials, so only Jira tools register (mcp-atlassian gates tool
# registration on which credentials are present).
FROM localhost/mcp-infra/base-python:latest

USER root
RUN pip install --no-cache-dir mcp-atlassian==0.21.1
USER mcp

# Preserve v0.21.x "all toolsets" default. In mcp-atlassian v0.22+, the
# unset default narrows to a 6-toolset core; setting this explicitly keeps
# behavior stable across version bumps. Per-container isolation is still
# enforced by which credentials we provide (no CONFLUENCE_* creds -> no
# Confluence tools register, regardless of this value).
ENV TOOLSETS=all

ENTRYPOINT ["mcp-atlassian"]
