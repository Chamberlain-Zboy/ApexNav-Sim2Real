#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEVEL_SETUP="${REPO_ROOT}/devel_real/setup.bash"
COLOR_BRIDGE_LOG="${REPO_ROOT}/real_perception_color_bridge.log"
DEPTH_BRIDGE_LOG="${REPO_ROOT}/real_perception_depth_bridge.log"

source "${SCRIPT_DIR}/activate_apexnav_real.sh"

if [[ ! -f "${DEVEL_SETUP}" ]]; then
  echo "Missing ${DEVEL_SETUP}." >&2
  echo "Run ${REPO_ROOT}/scripts/build_catkin_real.sh first." >&2
  exit 1
fi

source "${DEVEL_SETUP}"

PERCEPTION_USE_COMPRESSED_BRIDGE="${PERCEPTION_USE_COMPRESSED_BRIDGE:-true}"
RGB_SOURCE_TOPIC="${RGB_TOPIC:-/camera/color/image_raw}"
DEPTH_SOURCE_TOPIC="${DEPTH_TOPIC:-/camera/aligned_depth_to_color/image_raw}"
RGB_COMPRESSED_TOPIC="${RGB_COMPRESSED_TOPIC:-${RGB_SOURCE_TOPIC}/compressed}"
DEPTH_COMPRESSED_TOPIC="${DEPTH_COMPRESSED_TOPIC:-${DEPTH_SOURCE_TOPIC}/compressedDepth}"
PERCEPTION_RGB_TOPIC="${PERCEPTION_RGB_TOPIC:-/apexnav/perception/color/image_raw}"
PERCEPTION_DEPTH_TOPIC="${PERCEPTION_DEPTH_TOPIC:-/apexnav/perception/aligned_depth_to_color/image_raw}"
bridge_pids=()

cleanup_bridge() {
  local pid=""
  for pid in "${bridge_pids[@]:-}"; do
    if [[ -n "${pid}" ]] && kill -0 "${pid}" >/dev/null 2>&1; then
      kill "${pid}" >/dev/null 2>&1 || true
      wait "${pid}" >/dev/null 2>&1 || true
    fi
  done
}

start_image_transport_bridge() {
  local transport="$1"
  local input_topic="$2"
  local output_topic="$3"
  local log_path="$4"

  (
    source "${SCRIPT_DIR}/activate_apexnav_real.sh"
    exec python -u "${SCRIPT_DIR}/republish_compressed_image.py" \
      --transport "${transport}" \
      --input-topic "${input_topic}" \
      --output-topic "${output_topic}"
  ) >"${log_path}" 2>&1 &

  bridge_pids+=("$!")
}

trap cleanup_bridge EXIT

if ! rosparam get /rosversion >/dev/null 2>&1; then
  echo "[error] 无法连接 ROS Master，感知节点不会启动。" >&2
  echo "[hint] 请先确认 GO2 侧 roscore 已经启动。" >&2
  echo "[hint] 并且这个终端已经执行过下面的网络环境变量：" >&2
  echo "       export ROS_MASTER_URI=http://192.168.123.18:11311" >&2
  echo "       export ROS_IP=\$(hostname -I | awk '{print \$1}')" >&2
  echo "       unset ROS_HOSTNAME" >&2
  exit 1
fi

if ! python - <<'PY'
import sys
import traceback

try:
    import numpy as np
    import cv2
except Exception:
    print("[error] Python 依赖导入失败，real_world_test_habitat.py 无法启动。", file=sys.stderr)
    traceback.print_exc()
    print("[hint] 当前仓库要求 numpy==1.23.5、opencv-python==4.6.0.66。", file=sys.stderr)
    print("[hint] 如果你看到 ABI / multiarray 报错，说明 numpy 和 cv2 混装了。", file=sys.stderr)
    sys.exit(1)

print(f"[ok] Python 依赖检查通过: numpy={np.__version__}, cv2={cv2.__version__}")
PY
then
  exit 1
fi

if [[ "${PERCEPTION_USE_COMPRESSED_BRIDGE}" == "true" ]]; then
  start_image_transport_bridge compressed "${RGB_COMPRESSED_TOPIC}" "${PERCEPTION_RGB_TOPIC}" "${COLOR_BRIDGE_LOG}"
  start_image_transport_bridge compressedDepth "${DEPTH_COMPRESSED_TOPIC}" "${PERCEPTION_DEPTH_TOPIC}" "${DEPTH_BRIDGE_LOG}"

  if ! "${SCRIPT_DIR}/wait_for_ros_message.py" --topic "${PERCEPTION_RGB_TOPIC}" --timeout "${TOPIC_READY_TIMEOUT:-8.0}" --label "bridged rgb image"; then
    echo "[error] 本地 RGB 解压桥没有收到图像。" >&2
    echo "[hint] 原始 raw 图像链路当前不稳定，脚本正在尝试从 compressed 图像恢复。" >&2
    echo "[hint] 检查 ${COLOR_BRIDGE_LOG}，或者先确认 /camera/color/image_raw/compressed 是否正常。" >&2
    exit 1
  fi

  if ! "${SCRIPT_DIR}/wait_for_ros_message.py" --topic "${PERCEPTION_DEPTH_TOPIC}" --timeout "${TOPIC_READY_TIMEOUT:-8.0}" --label "bridged depth image"; then
    echo "[error] 本地 Depth 解压桥没有收到图像。" >&2
    echo "[hint] 检查 ${DEPTH_BRIDGE_LOG}，或者先确认 /camera/aligned_depth_to_color/image_raw/compressedDepth 是否正常。" >&2
    exit 1
  fi

  echo "[ok] Perception image bridge enabled:" >&2
  echo "     RGB   ${RGB_COMPRESSED_TOPIC} -> ${PERCEPTION_RGB_TOPIC}" >&2
  echo "     DEPTH ${DEPTH_COMPRESSED_TOPIC} -> ${PERCEPTION_DEPTH_TOPIC}" >&2
else
  PERCEPTION_RGB_TOPIC="${RGB_SOURCE_TOPIC}"
  PERCEPTION_DEPTH_TOPIC="${DEPTH_SOURCE_TOPIC}"
fi

rosparam set /real_world_node/rgb_topic "${PERCEPTION_RGB_TOPIC}"
rosparam set /real_world_node/depth_topic "${PERCEPTION_DEPTH_TOPIC}"
rosparam set /real_world_node/sensor_pose_topic "${SENSOR_POSE_TOPIC:-/apexnav/sensor_pose}"
rosparam set /real_world_node/odom_topic "${ODOM_TOPIC:-/apexnav/odom}"
rosparam set /real_world_node/sync_queue_size "${SYNC_QUEUE_SIZE:-10}"
rosparam set /real_world_node/sync_slop "${SYNC_SLOP:-0.20}"
rosparam set /real_world_node/detect_min_interval "${DETECT_MIN_INTERVAL:-0.0}"
rosparam set /real_world_node/value_min_interval "${VALUE_MIN_INTERVAL:-0.5}"
rosparam set /real_world_node/max_object_points "${MAX_OBJECT_POINTS:-6000}"
rosparam set /real_world_node/object_mask_stride "${OBJECT_MASK_STRIDE:-0}"
rosparam set /real_world_node/detector_confidence_threshold "${DETECTOR_CONFIDENCE_THRESHOLD:-0.5}"
rosparam set /real_world_node/log_detection_summary "${LOG_DETECTION_SUMMARY:-true}"

python -u "${REPO_ROOT}/real_world_test_example/real_world_test_habitat.py"
