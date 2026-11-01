FROM localhost/mcp-infra/base-python:latest

# fastmcp and mcp provide the HTTP transport and the Host/Origin guard below,
# so they are pinned with the package. ../confluence/Dockerfile must match.
USER root
RUN pip install --no-cache-dir mcp-atlassian==0.23.1 fastmcp==3.4.11 mcp==1.30.0
USER mcp

# TOOLSETS=all pins the toolset default; a container still registers only the
#   tools of the product it has credentials for.
# ALLOW_GLOBAL_CRED_FALLBACK: requests use the env-file credentials; since
#   0.22.0, tool calls otherwise fail because a request brings none of its own.
# IGNORE_HEADER_AUTH: credentials and URLs sent in request headers are ignored,
#   so a client can't make the other product's tools appear.
# FASTMCP_HTTP_HOST_ORIGIN_PROTECTION: "true", not "auto": auto skips the check
#   when the server binds a non-loopback address, which it must here.
ENV TOOLSETS=all \
    ALLOW_GLOBAL_CRED_FALLBACK=true \
    IGNORE_HEADER_AUTH=true \
    FASTMCP_HTTP_HOST_ORIGIN_PROTECTION=true \
    FASTMCP_CHECK_FOR_UPDATES=off

# --host 0.0.0.0: rootless Podman delivers published-port traffic to the
# container's non-loopback address. --stateless: no sessions for a restart to
# strand.
ENTRYPOINT ["mcp-atlassian"]
CMD ["--transport", "streamable-http", "--host", "0.0.0.0", "--port", "8000", "--path", "/mcp", "--stateless"]
