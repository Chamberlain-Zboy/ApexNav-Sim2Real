#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

source "${SCRIPT_DIR}/activate_apexnav_real.sh"

if ! rosparam get /rosversion >/dev/null 2>&1; then
  echo "[error] Unable to connect to ROS Master." >&2
  echo "[hint] Please make sure GO2 roscore is running and this terminal exported ROS_MASTER_URI / ROS_IP." >&2
  exit 1
fi

GO2_CONTROL_ENABLED="${GO2_CONTROL_ENABLED:-true}"
GO2_BRIDGE_WS="${GO2_BRIDGE_WS:-/home/ubt2204/catkin_ws}"
GO2_CONTROL_LOG="${REPO_ROOT}/go2_control_bridge.log"
GO2_CONTROL_PID=""

cleanup() {
  if [[ -n "${GO2_CONTROL_PID}" ]] && kill -0 "${GO2_CONTROL_PID}" >/dev/null 2>&1; then
    kill "${GO2_CONTROL_PID}" >/dev/null 2>&1 || true
    wait "${GO2_CONTROL_PID}" >/dev/null 2>&1 || true
  fi
}

trap cleanup EXIT INT TERM

if [[ "${GO2_CONTROL_ENABLED}" == "true" ]]; then
  GO2_CONTROL_SETUP="${GO2_BRIDGE_WS}/devel/setup.bash"
  GO2_CONTROL_BIN="${GO2_BRIDGE_WS}/devel/lib/go2_bridge/go2_control_bridge"

  if [[ -f "${GO2_CONTROL_SETUP}" && -x "${GO2_CONTROL_BIN}" ]]; then
    (
      source "${GO2_CONTROL_SETUP}"
      exec rosrun go2_bridge go2_control_bridge \
        _iface:="${GO2_IFACE:-enp8s0}" \
        _cmd_vel_topic:="${CMD_VEL_TOPIC:-/cmd_vel}" \
        _control_hz:="${GO2_CONTROL_HZ:-50}" \
        _cmd_timeout:="${GO2_CMD_TIMEOUT:-0.6}" \
        _max_vx:="${GO2_MAX_VX:-0.2}" \
        _max_vy:="${GO2_MAX_VY:-0.1}" \
        _max_wz:="${GO2_MAX_WZ:-0.8}" \
        _min_turn_wz:="${GO2_MIN_TURN_WZ:-0.35}" \
        _startup_action:="${GO2_STARTUP_ACTION:-2}"
    ) >"${GO2_CONTROL_LOG}" 2>&1 &
    GO2_CONTROL_PID="$!"
    sleep 2

    if ! kill -0 "${GO2_CONTROL_PID}" >/dev/null 2>&1; then
      echo "[error] go2_control_bridge failed to start. See ${GO2_CONTROL_LOG}" >&2
      tail -n 80 "${GO2_CONTROL_LOG}" >&2 || true
      exit 1
    fi

    echo "[ok] go2_control_bridge started. Log: ${GO2_CONTROL_LOG}"
  else
    echo "[warn] Skip go2_control_bridge: ${GO2_CONTROL_BIN} not found." >&2
    echo "[warn] Platform bridge will still publish /apexnav/odom and /apexnav/sensor_pose." >&2
    echo "[warn] GO2 will not move until a /cmd_vel -> Unitree bridge is running." >&2
  fi
fi

exec python -u "${SCRIPT_DIR}/go2_fastlio_bridge.py" \
  _input_odom_topic:="${INPUT_ODOM_TOPIC:-/Odometry}" \
  _output_odom_topic:="${ODOM_TOPIC:-/apexnav/odom}" \
  _sensor_pose_topic:="${SENSOR_POSE_TOPIC:-/apexnav/sensor_pose}" \
  _world_frame:="${WORLD_FRAME:-world}" \
  _base_frame:="${BASE_FRAME:-base_link}" \
  _lio_frame:="${LIO_FRAME:-lio_link}" \
  _camera_link_frame:="${CAMERA_LINK_FRAME:-camera_link}" \
  _camera_optical_frame:="${CAMERA_OPTICAL_FRAME:-camera_color_optical_frame}" \
  _base_to_lio/x:="${BASE_TO_LIO_X:-0.0}" \
  _base_to_lio/y:="${BASE_TO_LIO_Y:-0.0}" \
  _base_to_lio/z:="${BASE_TO_LIO_Z:-0.0}" \
  _base_to_lio/roll:="${BASE_TO_LIO_ROLL:-0.0}" \
  _base_to_lio/pitch:="${BASE_TO_LIO_PITCH:-0.0}" \
  _base_to_lio/yaw:="${BASE_TO_LIO_YAW:-0.0}" \
  _base_to_camera/x:="${BASE_TO_CAMERA_X:-0.36}" \
  _base_to_camera/y:="${BASE_TO_CAMERA_Y:-0.0}" \
  _base_to_camera/z:="${BASE_TO_CAMERA_Z:-0.045}" \
  _base_to_camera/roll:="${BASE_TO_CAMERA_ROLL:-0.0}" \
  _base_to_camera/pitch:="${BASE_TO_CAMERA_PITCH:-0.0}" \
  _base_to_camera/yaw:="${BASE_TO_CAMERA_YAW:-0.0}" \
  _publish_base_tf:="${PUBLISH_BASE_TF:-true}" \
  _publish_static_frames:="${PUBLISH_STATIC_FRAMES:-true}" \
  _flatten_roll_pitch:="${FLATTEN_BASE_ROLL_PITCH:-false}"
