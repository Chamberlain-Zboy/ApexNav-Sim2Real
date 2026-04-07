#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEVEL_SETUP="${REPO_ROOT}/devel_real/setup.bash"

source "${SCRIPT_DIR}/activate_apexnav_real.sh"

if [[ ! -f "${DEVEL_SETUP}" ]]; then
  echo "Missing ${DEVEL_SETUP}." >&2
  echo "Run ${REPO_ROOT}/scripts/build_catkin_real.sh first." >&2
  exit 1
fi

source "${DEVEL_SETUP}"

roslaunch exploration_manager rviz_traj.launch
