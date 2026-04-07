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

rosparam set /real_world_node/rgb_topic "${RGB_TOPIC:-/camera/color/image_raw}"
rosparam set /real_world_node/depth_topic "${DEPTH_TOPIC:-/camera/aligned_depth_to_color/image_raw}"
rosparam set /real_world_node/sensor_pose_topic "${SENSOR_POSE_TOPIC:-/apexnav/sensor_pose}"
rosparam set /real_world_node/odom_topic "${ODOM_TOPIC:-/apexnav/odom}"
rosparam set /real_world_node/sync_queue_size "${SYNC_QUEUE_SIZE:-3}"
rosparam set /real_world_node/sync_slop "${SYNC_SLOP:-0.12}"
rosparam set /real_world_node/detect_min_interval "${DETECT_MIN_INTERVAL:-0.0}"
rosparam set /real_world_node/value_min_interval "${VALUE_MIN_INTERVAL:-0.5}"
rosparam set /real_world_node/max_object_points "${MAX_OBJECT_POINTS:-6000}"
rosparam set /real_world_node/object_mask_stride "${OBJECT_MASK_STRIDE:-0}"
rosparam set /real_world_node/detector_confidence_threshold "${DETECTOR_CONFIDENCE_THRESHOLD:-0.5}"
rosparam set /real_world_node/log_detection_summary "${LOG_DETECTION_SUMMARY:-true}"

python -u "${REPO_ROOT}/real_world_test_example/real_world_test_habitat.py"
