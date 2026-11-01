FROM localhost/mcp-infra/base-python:latest

# Same as ../jira/Dockerfile plus the patch below; keep the two in sync.
USER root
RUN pip install --no-cache-dir mcp-atlassian==0.23.1 fastmcp==3.4.11 mcp==1.30.0

# Some Confluence Server/DC pages answer HTTP 500 when their history is
# expanded, failing a whole search (0.23+) or page fetch (0.22+). Drop history
# from both; results lose created/updated/author, as in 0.21. The counts fail
# the build if upstream changes these lines. Remove once upstream tolerates it.
RUN cd /usr/local/lib/python3.12/site-packages/mcp_atlassian/confluence \
    && grep -cF 'expand="content.history,content.version"' search.py | grep -qx 1 \
    && sed -i 's/expand="content\.history,content\.version"/expand="content.version"/' search.py \
    && sed -n '/def get_page_content(/,/^    def /p' pages.py | grep -cF 'children.attachment,history"' | grep -qx 2 \
    && sed -i '/def get_page_content(/,/^    def /s/children\.attachment,history"/children.attachment"/' pages.py
USER mcp

ENV TOOLSETS=all \
    ALLOW_GLOBAL_CRED_FALLBACK=true \
    IGNORE_HEADER_AUTH=true \
    FASTMCP_HTTP_HOST_ORIGIN_PROTECTION=true \
    FASTMCP_CHECK_FOR_UPDATES=off

ENTRYPOINT ["mcp-atlassian"]
CMD ["--transport", "streamable-http", "--host", "0.0.0.0", "--port", "8000", "--path", "/mcp", "--stateless"]
