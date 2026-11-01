#!/usr/bin/env python3
"""Entrypoint for the Gerrit MCP container.

gerrit-mcp-server reads its config from a JSON file, not env vars. Render one
into /tmp, the only writable path, from the scoped env file's GERRIT_* vars,
then exec the upstream server as Streamable HTTP on 0.0.0.0:8000 at /mcp.

0.0.0.0 because rootless Podman delivers published-port traffic to the
container's non-loopback address. It doesn't disable upstream's Host/Origin
checks (loopback names only): the mcp SDK derives them when the server object
is built with its default 127.0.0.1 host, and --host only changes the address
uvicorn binds.
"""
from __future__ import annotations

import json
import os
import sys

REPO_PATH = "/opt/gerrit-mcp-server"
VENV_PYTHON = f"{REPO_PATH}/.venv/bin/python"
MAIN_PY = f"{REPO_PATH}/gerrit_mcp_server/main.py"
CONFIG_PATH = "/tmp/gerrit_config.json"


def fatal(msg: str) -> None:
    print(f"FATAL: gerrit-mcp entrypoint: {msg}", file=sys.stderr)
    sys.exit(1)


def main() -> None:
    external_url = os.environ.get("GERRIT_EXTERNAL_URL", "").strip()
    if not external_url:
        fatal("GERRIT_EXTERNAL_URL is required but not set")

    name = os.environ.get("GERRIT_NAME", "").strip() or "default"
    internal_url = os.environ.get("GERRIT_INTERNAL_URL", "").strip()
    auth_type = os.environ.get("GERRIT_AUTH_TYPE", "").strip() or "http_basic"

    host: dict = {
        "name": name,
        "external_url": external_url,
        "authentication": {"type": auth_type},
    }
    if internal_url:
        host["internal_url"] = internal_url

    if auth_type == "http_basic":
        username = os.environ.get("GERRIT_USERNAME", "").strip()
        auth_token = os.environ.get("GERRIT_AUTH_TOKEN", "").strip()
        if not username or not auth_token:
            fatal("GERRIT_AUTH_TYPE=http_basic requires GERRIT_USERNAME and GERRIT_AUTH_TOKEN")
        host["authentication"]["username"] = username
        host["authentication"]["auth_token"] = auth_token
    elif auth_type == "git_cookies":
        gitcookies_path = os.environ.get("GERRIT_GITCOOKIES_PATH", "").strip()
        if not gitcookies_path:
            fatal("GERRIT_AUTH_TYPE=git_cookies requires GERRIT_GITCOOKIES_PATH")
        host["authentication"]["gitcookies_path"] = gitcookies_path
    elif auth_type == "gob_curl":
        pass  # gob_curl requires no additional fields per the upstream sample config
    else:
        fatal(
            f"unknown GERRIT_AUTH_TYPE={auth_type!r}; "
            "must be http_basic, git_cookies, or gob_curl"
        )

    config = {
        "default_gerrit_base_url": external_url,
        "gerrit_hosts": [host],
    }
    with open(CONFIG_PATH, "w") as f:
        json.dump(config, f, indent=2)

    os.environ["GERRIT_CONFIG_PATH"] = CONFIG_PATH
    os.environ["PYTHONPATH"] = REPO_PATH

    os.execv(VENV_PYTHON, [VENV_PYTHON, MAIN_PY, "--host", "0.0.0.0", "--port", "8000"])


if __name__ == "__main__":
    main()
