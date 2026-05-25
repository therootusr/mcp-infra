# shellcheck shell=bash
#
# Shared bash logging helpers for mcp-infra scripts in scripts/.
# Source this file from every bash script:
#
#     readonly REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
#     source "${REPO_ROOT}/scripts/lib/logging.sh"
#
# Then use:
#     f_log_info  "doing thing"
#     f_log_warn  "thing was slow"
#     f_log_error "thing failed but continuing"
#     f_log_fatal 1 "thing failed; aborting"   # exits with code 1
#
# All log lines go to stderr. stdout stays clean for program output.

readonly LOG_TIMESTAMP_FORMAT="%Y-%m-%d %H:%M:%S"

function _log_msg() {
  local -r level="$1"; shift;
  echo "${level}: $(date +"${LOG_TIMESTAMP_FORMAT}"): $*"
}

function f_log_info()  { _log_msg 'INFO' "$@" 1>&2; }
function f_log_warn()  { _log_msg 'WARNING' "$@" 1>&2; }
function f_log_error() { _log_msg 'ERROR' "$@" 1>&2; }
function f_log_fatal() {
  local -r code="$1"; shift;
  _log_msg 'FATAL' "$@" 1>&2
  exit "$code"
}

readonly -f _log_msg f_log_info f_log_warn f_log_error f_log_fatal
