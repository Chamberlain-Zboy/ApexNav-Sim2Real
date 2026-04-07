#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ENV_NAME="${APEXNAV_ENV_NAME:-apexnav-real}"

prepend_path() {
  local var_name="$1"
  local value="$2"
  local current_value=""

  eval "current_value=\"\${${var_name}:-}\""
  if [[ -z "${current_value}" ]]; then
    export "${var_name}=${value}"
    return
  fi

  case ":${current_value}:" in
    *":${value}:"*) ;;
    *) export "${var_name}=${value}:${current_value}" ;;
  esac
}

source "${HOME}/anaconda3/etc/profile.d/conda.sh"
conda activate "${ENV_NAME}"

source /opt/ros/noetic/setup.bash

prepend_path PYTHONPATH "/opt/ros/noetic/lib/python3/dist-packages"
prepend_path PYTHONPATH "${REPO_ROOT}/GroundingDINO"
prepend_path LD_LIBRARY_PATH "/opt/ros/noetic/lib"
prepend_path LIBRARY_PATH "${CONDA_PREFIX}/lib"
prepend_path LIBRARY_PATH "/usr/lib/x86_64-linux-gnu"
prepend_path LIBRARY_PATH "/lib/x86_64-linux-gnu"
prepend_path ROS_PACKAGE_PATH "${REPO_ROOT}/src"
prepend_path CMAKE_PREFIX_PATH "${CONDA_PREFIX}"

export HF_ENDPOINT="${HF_ENDPOINT:-https://hf-mirror.com}"
export APEXNAV_REPO_ROOT="${REPO_ROOT}"

cd "${REPO_ROOT}"
