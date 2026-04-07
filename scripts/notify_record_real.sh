#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

ACTION="${1:-}"
SESSION_ID="${2:-}"
OWNER_PID="${3:-$$}"

STATE_DIR="${APEXNAV_REAL_RECORD_STATE_DIR:-${REPO_ROOT}/videos/real/.recorder}"
STATE_FILE="${STATE_DIR}/session.env"

if [[ "${ACTION}" != "start" && "${ACTION}" != "stop" ]]; then
  echo "Usage: $0 <start|stop> <session_id> [owner_pid]" >&2
  exit 1
fi

if [[ -z "${SESSION_ID}" ]]; then
  echo "Missing session_id." >&2
  exit 1
fi

mkdir -p "${STATE_DIR}"

tmp_file="$(mktemp "${STATE_DIR}/session.env.tmp.XXXXXX")"

{
  printf 'action=%q\n' "${ACTION}"
  printf 'session_id=%q\n' "${SESSION_ID}"
  printf 'owner_pid=%q\n' "${OWNER_PID}"
  printf 'target_label=%q\n' "${TARGET_LABEL:-}"
  printf 'updated_at=%q\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')"
} > "${tmp_file}"

mv "${tmp_file}" "${STATE_FILE}"
