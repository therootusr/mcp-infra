#!/usr/bin/env bash
# Build base images and per-MCP images under the localhost/mcp-infra/ namespace.
#
# Usage:
#   scripts/build-images.sh             # build all bases + all MCPs from the manifest
#   scripts/build-images.sh jira gerrit # build only the named MCPs (plus required bases)
set -euo pipefail

readonly REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${REPO_ROOT}"

# shellcheck source=lib/logging.sh
source "${REPO_ROOT}/scripts/lib/logging.sh"

# Base images to build. Each MCP image FROMs one of these. As Node MCPs join,
# add base-node here.
readonly BASES=(base-python)

# localhost/ spelled out: no reference can resolve to a registry (ADR-0004).
readonly IMAGE_NS="localhost/mcp-infra"

function f_manifest_mcps() {
  python3 -c "
import yaml
m = yaml.safe_load(open('manifests/mcps.yaml')) or {}
for name in (m.get('mcps') or {}):
    print(name)
"
}

function f_manifest_image_tag() {
  local -r name="$1"
  python3 -c "
import yaml
m = yaml.safe_load(open('manifests/mcps.yaml')) or {}
print(m['mcps']['${name}']['image']['tag'])
"
}

function f_build_base() {
  local -r name="$1"
  local -r tag="${IMAGE_NS}/${name}:latest"
  f_log_info "building base image: ${tag}"
  podman build --tag "${tag}" "images/${name}"
}

function f_build_mcp() {
  local -r name="$1"
  local -r dir="mcps/${name}"
  if [[ ! -d "${dir}" ]]; then
    f_log_fatal 2 "${dir} does not exist"
  fi
  local -r version_tag="$(f_manifest_image_tag "${name}")"
  local -r latest_tag="${IMAGE_NS}/${name}:latest"
  f_log_info "building MCP image: ${version_tag} (also tagged ${latest_tag})"
  # MCP images only build FROM the local bases built above, so never pull.
  # Keep it one token: a bare --pull means "always" in podman build.
  podman build \
    --pull=never \
    --tag "${version_tag}" \
    --tag "${latest_tag}" \
    "${dir}"
}

function f_main() {
  local -a mcps
  if [[ $# -eq 0 ]]; then
    mapfile -t mcps < <(f_manifest_mcps)
  else
    mcps=("$@")
  fi

  local b
  for b in "${BASES[@]}"; do
    f_build_base "${b}"
  done

  local m
  for m in "${mcps[@]}"; do
    f_build_mcp "${m}"
  done

  f_log_info "done. images under ${IMAGE_NS}/:"
  podman images \
    --filter "reference=${IMAGE_NS}/*" \
    --format 'table {{.Repository}}:{{.Tag}}\t{{.Size}}'
}

f_main "$@"
