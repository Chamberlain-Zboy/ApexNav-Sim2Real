#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
BUILD_DIR="${APEXNAV_BUILD_DIR:-build_real}"
DEVEL_DIR="${APEXNAV_DEVEL_DIR:-devel_real}"
LINK_DIR="${REPO_ROOT}/${BUILD_DIR}/planner/exploration_manager"
LINK_FILE="${LINK_DIR}/CMakeFiles/exploration_node.dir/link.txt"
TARGET_BIN="${REPO_ROOT}/${DEVEL_DIR}/lib/exploration_manager/exploration_node"

source "${SCRIPT_DIR}/activate_apexnav_real.sh"

SYSTEM_CURL_LIB="/lib/x86_64-linux-gnu/libcurl.so.4"
if [[ ! -f "${SYSTEM_CURL_LIB}" ]]; then
  SYSTEM_CURL_LIB="/usr/lib/x86_64-linux-gnu/libcurl.so.4"
fi

if [[ ! -f "${LINK_FILE}" ]]; then
  echo "Missing link command: ${LINK_FILE}" >&2
  exit 1
fi

if [[ ! -f "${SYSTEM_CURL_LIB}" ]]; then
  echo "Could not find a system libcurl.so.4 for exploration_node relink." >&2
  exit 1
fi

link_cmd="$(tr '\n' ' ' < "${LINK_FILE}")"
link_cmd="${link_cmd// -lcurl / }"

(
  cd "${LINK_DIR}"
  eval "${link_cmd} ${SYSTEM_CURL_LIB}"
)

if [[ ! -x "${TARGET_BIN}" ]]; then
  echo "Relink completed but ${TARGET_BIN} is still missing." >&2
  exit 1
fi

echo "Relinked exploration_node with system libcurl: ${TARGET_BIN}"
