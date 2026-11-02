#!/usr/bin/env bash
# Build base images and per-MCP images under the localhost/mcp-infra/ namespace.
#
# Usage:
#   scripts/build-images.sh             # build all bases + all MCPs from the manifest
#   scripts/build-images.sh jira gerrit # build only the named MCPs (plus required bases)
#
# MCPs that share an image (instances of one MCP, e.g. jira-2) build it once.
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

# One "<tag> <dockerfile>" line per distinct image of the named MCPs (default:
# all of them). Every manifest entry is checked, named or not: a tag built
# from two Dockerfiles is only visible across entries.
function f_manifest_images() {
  python3 -c "
import os, sys, yaml
mcps = (yaml.safe_load(open('manifests/mcps.yaml')) or {}).get('mcps') or {}
known = ' '.join(mcps)
for name in sys.argv[1:]:
    if name not in mcps:
        sys.exit(f'unknown MCP {name!r} (manifest has: {known})')
tags, dockerfiles = {}, {}
for name, mcp in mcps.items():
    where = f'manifests/mcps.yaml: mcps.{name}.image'
    image = (mcp or {}).get('image') or {}
    tag, dockerfile = image.get('tag'), image.get('dockerfile')
    if not (isinstance(tag, str) and isinstance(dockerfile, str)):
        sys.exit(f'{where} must set tag and dockerfile')
    if not os.path.isfile(dockerfile):
        sys.exit(f'{where}.dockerfile: {dockerfile} does not exist')
    if dockerfiles.setdefault(tag, dockerfile) != dockerfile:
        sys.exit(f'manifests/mcps.yaml: {tag} is built from two Dockerfiles')
    tags[name] = tag
for tag in dict.fromkeys(tags[name] for name in sys.argv[1:] or mcps):
    print(tag, dockerfiles[tag])
" "$@"
}

function f_build_base() {
  local -r name="$1"
  local -r tag="${IMAGE_NS}/${name}:latest"
  f_log_info "building base image: ${tag}"
  podman build --tag "${tag}" "images/${name}"
}

function f_build_image() {
  local -r version_tag="$1"
  local -r dockerfile="$2"
  local -r latest_tag="${version_tag%:*}:latest"
  f_log_info "building MCP image: ${version_tag} (also tagged ${latest_tag})"
  # MCP images only build FROM the local bases built above, so never pull.
  # Keep it one token: a bare --pull means "always" in podman build.
  podman build \
    --pull=never \
    --file "${dockerfile}" \
    --tag "${version_tag}" \
    --tag "${latest_tag}" \
    "$(dirname "${dockerfile}")"
}

function f_main() {
  # Resolved before any build, so a bad name or manifest fails fast.
  local images
  images="$(f_manifest_images "$@")"

  local b
  for b in "${BASES[@]}"; do
    f_build_base "${b}"
  done

  local tag dockerfile
  while read -r tag dockerfile; do
    [[ -n "${tag}" ]] || continue
    f_build_image "${tag}" "${dockerfile}"
  done <<< "${images}"

  f_log_info "done. images under ${IMAGE_NS}/:"
  podman images \
    --filter "reference=${IMAGE_NS}/*" \
    --format 'table {{.Repository}}:{{.Tag}}\t{{.Size}}'
}

f_main "$@"
