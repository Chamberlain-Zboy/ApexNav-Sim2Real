#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
BUILD_DIR="${APEXNAV_BUILD_DIR:-build_real}"
DEVEL_DIR="${APEXNAV_DEVEL_DIR:-devel_real}"
INSTALL_DIR="${APEXNAV_INSTALL_DIR:-install_real}"

source "${SCRIPT_DIR}/activate_apexnav_real.sh"

is_known_exploration_link_case() {
  local traj_server="${REPO_ROOT}/${DEVEL_DIR}/lib/trajectory_manager/traj_server"
  local link_file="${REPO_ROOT}/${BUILD_DIR}/planner/exploration_manager/CMakeFiles/exploration_node.dir/link.txt"

  [[ -x "${traj_server}" && -f "${link_file}" ]]
}

if ! python -c "import em" >/dev/null 2>&1; then
  echo "Missing Python package 'empy' in ${CONDA_PREFIX}." >&2
  echo "Run ${REPO_ROOT}/scripts/setup_conda_real.sh first." >&2
  exit 1
fi

if ! rospack find cv_bridge >/dev/null 2>&1; then
  echo "Could not find ROS package 'cv_bridge'." >&2
  echo "Run ${REPO_ROOT}/scripts/bootstrap_cv_bridge.sh first." >&2
  exit 1
fi

set +e
catkin_make \
  -C "${REPO_ROOT}" \
  --source "${REPO_ROOT}/src" \
  --build "${REPO_ROOT}/${BUILD_DIR}" \
  --force-cmake \
  --cmake-args \
    -DCATKIN_DEVEL_PREFIX="${REPO_ROOT}/${DEVEL_DIR}" \
    -DCMAKE_INSTALL_PREFIX="${REPO_ROOT}/${INSTALL_DIR}" \
    -DPYTHON_EXECUTABLE="${CONDA_PREFIX}/bin/python"
build_status=$?
set -e

if [[ ${build_status} -ne 0 ]]; then
  if is_known_exploration_link_case; then
    echo "catkin_make hit the known exploration_node/libcurl link issue, retrying the final link step..." >&2
    "${SCRIPT_DIR}/relink_exploration_node.sh"
  else
    exit "${build_status}"
  fi
fi
