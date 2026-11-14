#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
readonly REPO_ROOT
cd "${REPO_ROOT}"

# shellcheck source-path=SCRIPTDIR source=lib/logging.sh
source "${REPO_ROOT}/scripts/lib/logging.sh"

readonly CONTAINER_PREFIX="mcp-infra-"
readonly READY_TIMEOUT_S=30

declare -a MCPS=()
declare -A IMAGES=() PORTS=()

function f_usage() {
  local -r code="$1"
  cat 1>&2 <<EOF
usage: $(basename "$0") <command> [names...]

Runs each MCP in manifests/mcps.yaml as one long-lived container serving
Streamable HTTP at http://127.0.0.1:<port>/mcp, shared by every agent.

  up [names...]      start them (default: all), replacing any that run
  down [names...]    stop them
  status [names...]  show state and URL
  fg <name>          run one in the foreground with its output; Ctrl-C stops it
EOF
  exit "${code}"
}

function f_load_manifest() {
  local out name image port
  out="$(python3 -c "
import sys, yaml
m = yaml.safe_load(open('manifests/mcps.yaml')) or {}
ports = {}
for name, mcp in (m.get('mcps') or {}).items():
    port = (mcp or {}).get('port')
    if not isinstance(port, int):
        sys.exit(f'manifests/mcps.yaml: mcps.{name}.port must be an integer')
    other = ports.setdefault(port, name)
    if other != name:
        sys.exit(f'manifests/mcps.yaml: mcps.{other} and mcps.{name} both use port {port}')
    print(name, mcp['image']['tag'], port)
")"
  while read -r name image port; do
    [[ -n "${name}" ]] || continue
    MCPS+=("${name}")
    IMAGES["${name}"]="${image}"
    PORTS["${name}"]="${port}"
  done <<< "${out}"
}

function f_is_known() {
  local -r want="$1"
  local name
  for name in "${MCPS[@]}"; do
    [[ "${name}" == "${want}" ]] && return 0
  done
  return 1
}

function f_require_env_files() {
  local name
  for name in "$@"; do
    if [[ ! -f "generated/env/.env.${name}" ]]; then
      f_log_fatal 2 "generated/env/.env.${name} not found; run scripts/render-envs.py first"
    fi
  done
}

# Flags: docs/design.md. The servers don't authenticate clients, so the port
# must stay published on 127.0.0.1 only.
function f_podman_run() {
  local -r name="$1"; shift
  podman run --replace --rm \
    --name "${CONTAINER_PREFIX}${name}" \
    --pull=never \
    --log-driver=none \
    --read-only --read-only-tmpfs=false \
    --tmpfs /tmp:rw,noexec,nosuid,nodev \
    --cap-drop ALL \
    --security-opt no-new-privileges \
    --http-proxy=false \
    --env-file "${REPO_ROOT}/generated/env/.env.${name}" \
    --publish "127.0.0.1:${PORTS[${name}]}:8000" \
    "$@" \
    "${IMAGES[${name}]}"
}

# `podman run -d` returns before the server listens, and a server that exits
# during startup leaves no trace (--rm, --log-driver=none), so poll until it
# answers HTTP or its container is gone.
function f_wait_ready() {
  local -r name="$1"
  local -r container="${CONTAINER_PREFIX}${name}"
  local -r url="http://127.0.0.1:${PORTS[${name}]}/mcp"
  local -r deadline=$((SECONDS + READY_TIMEOUT_S))
  local code
  while ((SECONDS < deadline)); do
    if [[ "$(podman container inspect --format '{{.State.Running}}' "${container}" 2>/dev/null)" != "true" ]]; then
      f_log_fatal 1 "${container} exited during startup; run 'scripts/mcps.sh fg ${name}' to see why"
    fi
    code="$(curl --silent --noproxy '*' --max-time 2 --output /dev/null \
      --write-out '%{http_code}' "${url}" || true)"
    if [[ "${code}" =~ ^[1-5][0-9][0-9]$ ]]; then
      f_log_info "${name} is up: ${url}"
      return 0
    fi
    sleep 0.5
  done
  f_log_fatal 1 "${name} did not answer on ${url} within ${READY_TIMEOUT_S}s"
}

function f_up() {
  f_require_env_files "$@"
  local name
  for name in "$@"; do
    f_log_info "starting ${CONTAINER_PREFIX}${name}"
    f_podman_run "${name}" -d >/dev/null
  done
  for name in "$@"; do
    f_wait_ready "${name}"
  done
}

function f_fg() {
  [[ $# -eq 1 ]] || f_usage 2
  f_require_env_files "$1"
  f_podman_run "$1"
}

function f_down() {
  local -a containers=()
  local name
  for name in "$@"; do
    containers+=("${CONTAINER_PREFIX}${name}")
  done
  f_log_info "stopping ${containers[*]}"
  podman stop --ignore "${containers[@]}"
}

function f_status() {
  local name status
  printf '%-12s %-24s %s\n' MCP STATUS URL
  for name in "$@"; do
    status="$(podman ps --filter "name=^${CONTAINER_PREFIX}${name}\$" --format '{{.Status}}')"
    printf '%-12s %-24s %s\n' "${name}" "${status:-not running}" \
      "http://127.0.0.1:${PORTS[${name}]}/mcp"
  done
}

function f_main() {
  [[ $# -ge 1 ]] || f_usage 2
  local -r cmd="$1"; shift
  case "${cmd}" in
    up|down|status|fg) ;;
    -h|--help|help) f_usage 0 ;;
    *) f_usage 2 ;;
  esac

  f_load_manifest
  local -a names
  if [[ $# -eq 0 ]]; then
    names=("${MCPS[@]}")
  else
    names=("$@")
    local name
    for name in "${names[@]}"; do
      f_is_known "${name}" || f_log_fatal 2 "unknown MCP '${name}' (manifest has: ${MCPS[*]})"
    done
  fi

  case "${cmd}" in
    up)     f_up "${names[@]}" ;;
    down)   f_down "${names[@]}" ;;
    status) f_status "${names[@]}" ;;
    fg)     f_fg "$@" ;;
  esac
}

f_main "$@"
