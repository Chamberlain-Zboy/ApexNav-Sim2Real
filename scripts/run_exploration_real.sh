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

roslaunch exploration_manager exploration_traj_real.launch \
  target_label:="${TARGET_LABEL:-potted plant}" \
  auto_start_vln:="${AUTO_START_VLN:-true}" \
  auto_start_delay:="${AUTO_START_DELAY:-1.0}" \
  odom_topic:="${ODOM_TOPIC:-/apexnav/odom}" \
  sensor_pose_topic:="${SENSOR_POSE_TOPIC:-/apexnav/sensor_pose}" \
  depth_topic:="${DEPTH_TOPIC:-/camera/aligned_depth_to_color/image_raw}" \
  cmd_vel_topic:="${CMD_VEL_TOPIC:-/cmd_vel}" \
  camera_fx:="${CAMERA_FX:-304.08868408203125}" \
  camera_fy:="${CAMERA_FY:-304.0729675292969}" \
  camera_cx:="${CAMERA_CX:-216.03964233398438}" \
  camera_cy:="${CAMERA_CY:-122.1353988647461}"
