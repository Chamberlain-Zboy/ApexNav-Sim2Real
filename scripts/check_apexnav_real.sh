#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
status=0

source "${SCRIPT_DIR}/activate_apexnav_real.sh"

check_file() {
  local path="$1"
  if [[ -f "${path}" ]]; then
    echo "[ok] ${path}"
  else
    echo "[missing] ${path}"
    status=1
  fi
}

check_cmd() {
  local cmd="$1"
  if command -v "${cmd}" >/dev/null 2>&1; then
    echo "[ok] command ${cmd}"
  else
    echo "[missing] command ${cmd}"
    status=1
  fi
}

check_cmd roslaunch
check_cmd catkin_make

check_file "${REPO_ROOT}/scripts/go2_fastlio_bridge.py"
check_file "${REPO_ROOT}/scripts/run_go2_platform_bridge_real.sh"
check_file "${REPO_ROOT}/scripts/resolve_camera_intrinsics.py"
check_file "${REPO_ROOT}/data/mobile_sam.pt"
check_file "${REPO_ROOT}/data/groundingdino_swint_ogc.pth"
check_file "${REPO_ROOT}/data/yolov7-e6e.pt"
check_file "${REPO_ROOT}/GroundingDINO/groundingdino/config/GroundingDINO_SwinT_OGC.py"

GO2_CONTROL_BIN="/home/ubt2204/catkin_ws/devel/lib/go2_bridge/go2_control_bridge"
if [[ -x "${GO2_CONTROL_BIN}" ]]; then
  echo "[ok] ${GO2_CONTROL_BIN}"
else
  echo "[warn] ${GO2_CONTROL_BIN} not found; GO2 can still do no-motion bringup with GO2_CONTROL_ENABLED=false"
fi

if rospack find cv_bridge >/dev/null 2>&1; then
  echo "[ok] ROS package cv_bridge"
else
  echo "[missing] ROS package cv_bridge"
  status=1
fi

python - <<'PY' || status=1
import importlib.util
import sys

mods = [
    "torch",
    "rospy",
    "rospkg",
    "catkin_pkg",
    "em",
    "hydra",
    "mobile_sam",
    "groundingdino",
    "supervision",
    "yapf",
]

failed = []
for mod in mods:
    if importlib.util.find_spec(mod) is None:
        failed.append(mod)

if failed:
    print("[missing] python modules:", ", ".join(failed))
    sys.exit(1)

import em
if not hasattr(em, "RAW_OPT"):
    print("[missing] python module em is not ROS-compatible (need empy 3.x)")
    sys.exit(1)

import numpy
print(f"[ok] numpy {numpy.__version__}")
if numpy.__version__ != "1.23.5":
    print("[missing] numpy version mismatch (expected 1.23.5)")
    sys.exit(1)

try:
    import importlib.metadata as md
    numpy_metadata_version = md.version("numpy")
    print(f"[ok] numpy metadata {numpy_metadata_version}")
    if numpy_metadata_version != "1.23.5":
        print("[missing] numpy metadata mismatch (expected 1.23.5)")
        sys.exit(1)
except Exception as exc:
    print(f"[missing] numpy metadata lookup failed: {exc}")
    sys.exit(1)

try:
    import cv2
    print(f"[ok] cv2 {cv2.__version__}")
except Exception as exc:
    print(f"[missing] cv2 import failed: {exc}")
    sys.exit(1)

try:
    import transformers
    print(f"[ok] transformers {transformers.__version__}")
except Exception as exc:
    print(f"[missing] transformers import failed: {exc}")
    sys.exit(1)

import torch
print(f"[ok] torch {torch.__version__}, cuda_available={torch.cuda.is_available()}")
PY

exit "${status}"
