#!/usr/bin/env python3
"""Entrypoint for the Gerrit MCP container.

Renders /tmp/gerrit_config.json from env vars, then exec's Google's
gerrit-mcp-server in stdio mode. The upstream's main.py reads its config from
the path in GERRIT_CONFIG_PATH (or a default in the install directory); we
set GERRIT_CONFIG_PATH=/tmp/gerrit_config.json so the container's read-only
rootfs stays intact (/tmp is the only writable mount, via --tmpfs /tmp).

Upstream also appends to a hardcoded server.log at the install root and
exposes no env/CLI knob to relocate it. The Dockerfile pre-creates
/opt/gerrit-mcp-server/server.log as a symlink to /tmp/server.log so that
write lands on the tmpfs mount instead of failing on the read-only rootfs.

Env vars consumed:
  GERRIT_EXTERNAL_URL    (required) e.g. https://gerrit.example.org/
  GERRIT_NAME            (optional) display name for the host (default "default")
  GERRIT_INTERNAL_URL    (optional) alternate URL (e.g. behind a proxy)
  GERRIT_AUTH_TYPE       (optional) "http_basic" (default), "git_cookies", "gob_curl"
  GERRIT_USERNAME        (http_basic auth) account username
  GERRIT_AUTH_TOKEN      (http_basic auth) token from Gerrit HTTP Credentials
  GERRIT_GITCOOKIES_PATH (git_cookies auth) path inside the container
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

    os.execv(VENV_PYTHON, [VENV_PYTHON, MAIN_PY, "stdio"])


if __name__ == "__main__":
    main()
