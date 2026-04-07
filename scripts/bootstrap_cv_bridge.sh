#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
VISION_OPENCV_DIR="${APEXNAV_VISION_OPENCV_DIR:-${REPO_ROOT}/src/vision_opencv}"
VISION_OPENCV_BRANCH="${APEXNAV_VISION_OPENCV_BRANCH:-noetic}"
VISION_OPENCV_REPO="${APEXNAV_VISION_OPENCV_REPO:-https://github.com/ros-perception/vision_opencv.git}"

source "${SCRIPT_DIR}/activate_apexnav_real.sh"

if rospack find cv_bridge >/dev/null 2>&1; then
  echo "cv_bridge is already available through ROS_PACKAGE_PATH."
  exit 0
fi

if [[ -e "${VISION_OPENCV_DIR}" && ! -d "${VISION_OPENCV_DIR}/.git" ]]; then
  echo "Path exists but is not a git checkout: ${VISION_OPENCV_DIR}" >&2
  exit 1
fi

if [[ -d "${VISION_OPENCV_DIR}/.git" ]]; then
  git -C "${VISION_OPENCV_DIR}" fetch origin "${VISION_OPENCV_BRANCH}" --depth 1
  git -C "${VISION_OPENCV_DIR}" checkout "${VISION_OPENCV_BRANCH}"
  git -C "${VISION_OPENCV_DIR}" pull --ff-only origin "${VISION_OPENCV_BRANCH}"
else
  git clone \
    --branch "${VISION_OPENCV_BRANCH}" \
    --depth 1 \
    "${VISION_OPENCV_REPO}" \
    "${VISION_OPENCV_DIR}"
fi

echo
echo "vision_opencv is ready at ${VISION_OPENCV_DIR}."
echo "Next step: ${REPO_ROOT}/scripts/build_catkin_real.sh"
