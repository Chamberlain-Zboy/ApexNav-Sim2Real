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

CAMERA_INFO_TOPIC="${CAMERA_INFO_TOPIC:-/camera/aligned_depth_to_color/camera_info}"
AUTO_CAMERA_INTRINSICS="${AUTO_CAMERA_INTRINSICS:-true}"
ODOM_TOPIC="${ODOM_TOPIC:-/apexnav/odom}"
SENSOR_POSE_TOPIC="${SENSOR_POSE_TOPIC:-/apexnav/sensor_pose}"
DEPTH_TOPIC="${DEPTH_TOPIC:-/apexnav/perception/aligned_depth_to_color/image_raw}"
CMD_VEL_TOPIC="${CMD_VEL_TOPIC:-/cmd_vel}"
NEED_INIT="${NEED_INIT:-true}"
INIT_ROTATION_TURNS="${INIT_ROTATION_TURNS:-1.0}"
INIT_ROTATION_SPEED="${INIT_ROTATION_SPEED:-0.5235987756}"
INIT_ROTATION_LINEAR_SPEED="${INIT_ROTATION_LINEAR_SPEED:-0.06}"
TOPIC_READY_TIMEOUT="${TOPIC_READY_TIMEOUT:-5.0}"
FILTER_MIN_HEIGHT="${FILTER_MIN_HEIGHT:-0.05}"
FILTER_MAX_HEIGHT="${FILTER_MAX_HEIGHT:-1.50}"
FRONTIER_CLUSTER_MIN="${FRONTIER_CLUSTER_MIN:-2}"
FRONTIER_MIN_CONTAIN_UNKNOWN="${FRONTIER_MIN_CONTAIN_UNKNOWN:-8}"
USE_CAMERA_HEIGHT_FLOOR="${USE_CAMERA_HEIGHT_FLOOR:-true}"
CAMERA_HEIGHT_FROM_FLOOR="${CAMERA_HEIGHT_FROM_FLOOR:-0.32}"
FRONTIER_SUCCESS_DIST="${FRONTIER_SUCCESS_DIST:-0.25}"
FRONTIER_SEARCH_MAX_TIME="${FRONTIER_SEARCH_MAX_TIME:-0.12}"
FRONTIER_RELAXED_SUCCESS_DIST="${FRONTIER_RELAXED_SUCCESS_DIST:-0.35}"
FRONTIER_RELAXED_SEARCH_MAX_TIME="${FRONTIER_RELAXED_SEARCH_MAX_TIME:-0.25}"
FRONTIER_COST_SEARCH_MAX_TIME="${FRONTIER_COST_SEARCH_MAX_TIME:-0.05}"
FRONTIER_ALLOW_UNKNOWN="${FRONTIER_ALLOW_UNKNOWN:-true}"
OBJECT_MIN_OBSERVATION_NUM="${OBJECT_MIN_OBSERVATION_NUM:-1}"
MIN_OBJECT_CAMERA_PITCH="${MIN_OBJECT_CAMERA_PITCH:-0.0}"
OBJECT_REACH_DISTANCE="${OBJECT_REACH_DISTANCE:-0.20}"
OBJECT_SEARCH_DISTANCES="${OBJECT_SEARCH_DISTANCES:-[0.20,0.35,0.50]}"
MAX_CORRECTION_VEL="${MAX_CORRECTION_VEL:-0.70}"
MAX_CORRECTION_OMEGA="${MAX_CORRECTION_OMEGA:-1.80}"
CMD_SMOOTHING_ALPHA="${CMD_SMOOTHING_ALPHA:-0.35}"
TRACKING_TURN_SLOWDOWN_YAW="${TRACKING_TURN_SLOWDOWN_YAW:-0.35}"
TRACKING_TURN_LINEAR_SCALE="${TRACKING_TURN_LINEAR_SCALE:-0.45}"
TRACKING_TURN_MIN_OMEGA="${TRACKING_TURN_MIN_OMEGA:-0.35}"
TRACKING_TURN_MIN_LINEAR="${TRACKING_TURN_MIN_LINEAR:-0.05}"
WAIT_FOR_INIT_MOTION="${WAIT_FOR_INIT_MOTION:-true}"
REAL_RECORD_TRIGGER_ENABLED="${REAL_RECORD_TRIGGER_ENABLED:-true}"

record_session_id=""
record_session_notified="false"

cleanup_record_session() {
  if [[ "${record_session_notified}" == "true" ]]; then
    TARGET_LABEL="${TARGET_LABEL:-potted plant}" \
      "${SCRIPT_DIR}/notify_record_real.sh" stop "${record_session_id}" "$$" || true
  fi
}

if [[ "${AUTO_CAMERA_INTRINSICS}" == "true" ]]; then
  if ! eval "$("${SCRIPT_DIR}/resolve_camera_intrinsics.py" --topic "${CAMERA_INFO_TOPIC}" --timeout "${CAMERA_INFO_TIMEOUT:-5.0}")"; then
    echo "[error] Failed to auto-resolve camera intrinsics from ${CAMERA_INFO_TOPIC}." >&2
    echo "[hint] Make sure the aligned depth camera_info topic is publishing before starting terminal 3." >&2
    exit 1
  fi

  echo "[ok] Camera intrinsics loaded from ${CAMERA_INFO_TOPIC}" >&2
  echo "     fx=${CAMERA_FX}, fy=${CAMERA_FY}, cx=${CAMERA_CX}, cy=${CAMERA_CY}" >&2
fi

if [[ -z "${MAP_SKIP_PIXEL:-}" ]]; then
  camera_width="${CAMERA_WIDTH:-0}"
  if [[ "${camera_width}" =~ ^[0-9]+$ ]] && (( camera_width >= 1280 )); then
    MAP_SKIP_PIXEL=2
  else
    MAP_SKIP_PIXEL=1
  fi
fi

echo "[ok] Map depth sampling skip_pixel=${MAP_SKIP_PIXEL}" >&2
echo "[ok] Real-world map filters: min_height=${FILTER_MIN_HEIGHT}, max_height=${FILTER_MAX_HEIGHT}, frontier_cluster_min=${FRONTIER_CLUSTER_MIN}, frontier_min_unknown=${FRONTIER_MIN_CONTAIN_UNKNOWN}" >&2
echo "[ok] Floor estimate: use_camera_height_floor=${USE_CAMERA_HEIGHT_FLOOR}, camera_height_from_floor=${CAMERA_HEIGHT_FROM_FLOOR}" >&2
echo "[ok] Frontier search: success_dist=${FRONTIER_SUCCESS_DIST}, max_time=${FRONTIER_SEARCH_MAX_TIME}, relaxed_success_dist=${FRONTIER_RELAXED_SUCCESS_DIST}, relaxed_max_time=${FRONTIER_RELAXED_SEARCH_MAX_TIME}, cost_max_time=${FRONTIER_COST_SEARCH_MAX_TIME}, allow_unknown=${FRONTIER_ALLOW_UNKNOWN}" >&2
echo "[ok] Initial scan: need_init=${NEED_INIT}, init_rotation_turns=${INIT_ROTATION_TURNS}, init_rotation_speed=${INIT_ROTATION_SPEED}, init_rotation_linear_speed=${INIT_ROTATION_LINEAR_SPEED}, wait_for_init_motion=${WAIT_FOR_INIT_MOTION}" >&2
echo "[ok] Object mode: min_observation_num=${OBJECT_MIN_OBSERVATION_NUM}, min_object_camera_pitch=${MIN_OBJECT_CAMERA_PITCH}, reach_distance=${OBJECT_REACH_DISTANCE}, search_distances=${OBJECT_SEARCH_DISTANCES}" >&2
echo "[ok] Trajectory tracking: max_vel=${MAX_CORRECTION_VEL}, max_omega=${MAX_CORRECTION_OMEGA}, smoothing_alpha=${CMD_SMOOTHING_ALPHA}, turn_slowdown_yaw=${TRACKING_TURN_SLOWDOWN_YAW}, turn_linear_scale=${TRACKING_TURN_LINEAR_SCALE}, turn_min_omega=${TRACKING_TURN_MIN_OMEGA}, turn_min_linear=${TRACKING_TURN_MIN_LINEAR}" >&2

if ! "${SCRIPT_DIR}/wait_for_ros_message.py" --topic "${ODOM_TOPIC}" --timeout "${TOPIC_READY_TIMEOUT}" --label "odom"; then
  echo "[hint] Terminal 2 (run_go2_platform_bridge_real.sh) is likely not running, crashed, or not connected to /Odometry." >&2
  exit 1
fi

if ! "${SCRIPT_DIR}/wait_for_ros_message.py" --topic "${SENSOR_POSE_TOPIC}" --timeout "${TOPIC_READY_TIMEOUT}" --label "sensor pose"; then
  echo "[hint] /apexnav/sensor_pose depends on camera TF resolution in run_go2_platform_bridge_real.sh." >&2
  echo "[hint] Check whether TF camera_link -> camera_color_optical_frame exists on the GO2 side." >&2
  exit 1
fi

if ! "${SCRIPT_DIR}/wait_for_ros_message.py" --topic "${DEPTH_TOPIC}" --timeout "${TOPIC_READY_TIMEOUT}" --label "depth image"; then
  echo "[hint] Planning now defaults to the local bridged depth topic (${DEPTH_TOPIC})." >&2
  echo "[hint] Make sure terminal 4 (run_real_perception.sh) is running before terminal 3." >&2
  echo "[hint] If you explicitly want the old direct raw depth, set DEPTH_TOPIC=/camera/aligned_depth_to_color/image_raw." >&2
  exit 1
fi

if [[ "${REAL_RECORD_TRIGGER_ENABLED}" == "true" ]]; then
  record_session_id="${REAL_RECORD_SESSION_ID:-$(date +%Y%m%d_%H%M%S)_$$}"
  if TARGET_LABEL="${TARGET_LABEL:-potted plant}" \
    "${SCRIPT_DIR}/notify_record_real.sh" start "${record_session_id}" "$$"; then
    record_session_notified="true"
    trap cleanup_record_session EXIT
    echo "[ok] Auto-record session armed: ${record_session_id}" >&2
  else
    echo "[warn] Failed to notify run_record_real.sh. Continue without auto-record." >&2
  fi
fi

roslaunch exploration_manager exploration_traj_real.launch \
  target_label:="${TARGET_LABEL:-potted plant}" \
  auto_start_vln:="${AUTO_START_VLN:-true}" \
  auto_start_delay:="${AUTO_START_DELAY:-1.0}" \
  wait_for_init_motion:="${WAIT_FOR_INIT_MOTION}" \
  map_skip_pixel:="${MAP_SKIP_PIXEL}" \
  filter_min_height:="${FILTER_MIN_HEIGHT}" \
  filter_max_height:="${FILTER_MAX_HEIGHT}" \
  use_camera_height_floor:="${USE_CAMERA_HEIGHT_FLOOR}" \
  camera_height_from_floor:="${CAMERA_HEIGHT_FROM_FLOOR}" \
  frontier_cluster_min:="${FRONTIER_CLUSTER_MIN}" \
  frontier_min_contain_unknown:="${FRONTIER_MIN_CONTAIN_UNKNOWN}" \
  frontier_success_dist:="${FRONTIER_SUCCESS_DIST}" \
  frontier_search_max_time:="${FRONTIER_SEARCH_MAX_TIME}" \
  frontier_relaxed_success_dist:="${FRONTIER_RELAXED_SUCCESS_DIST}" \
  frontier_relaxed_search_max_time:="${FRONTIER_RELAXED_SEARCH_MAX_TIME}" \
  frontier_cost_search_max_time:="${FRONTIER_COST_SEARCH_MAX_TIME}" \
  frontier_allow_unknown:="${FRONTIER_ALLOW_UNKNOWN}" \
  object_min_observation_num:="${OBJECT_MIN_OBSERVATION_NUM}" \
  min_object_camera_pitch:="${MIN_OBJECT_CAMERA_PITCH}" \
  object_reach_distance:="${OBJECT_REACH_DISTANCE}" \
  object_search_distances:="${OBJECT_SEARCH_DISTANCES}" \
  odom_topic:="${ODOM_TOPIC}" \
  sensor_pose_topic:="${SENSOR_POSE_TOPIC}" \
  depth_topic:="${DEPTH_TOPIC}" \
  cmd_vel_topic:="${CMD_VEL_TOPIC}" \
  need_init:="${NEED_INIT}" \
  init_rotation_turns:="${INIT_ROTATION_TURNS}" \
  init_rotation_speed:="${INIT_ROTATION_SPEED}" \
  init_rotation_linear_speed:="${INIT_ROTATION_LINEAR_SPEED}" \
  max_correction_vel:="${MAX_CORRECTION_VEL}" \
  max_correction_omega:="${MAX_CORRECTION_OMEGA}" \
  cmd_smoothing_alpha:="${CMD_SMOOTHING_ALPHA}" \
  tracking_turn_slowdown_yaw:="${TRACKING_TURN_SLOWDOWN_YAW}" \
  tracking_turn_linear_scale:="${TRACKING_TURN_LINEAR_SCALE}" \
  tracking_turn_min_omega:="${TRACKING_TURN_MIN_OMEGA}" \
  tracking_turn_min_linear:="${TRACKING_TURN_MIN_LINEAR}" \
  camera_fx:="${CAMERA_FX:-304.08868408203125}" \
  camera_fy:="${CAMERA_FY:-304.0729675292969}" \
  camera_cx:="${CAMERA_CX:-216.03964233398438}" \
  camera_cy:="${CAMERA_CY:-122.1353988647461}"
