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

VIDEO_OUTPUT_DIR="${VIDEO_OUTPUT_DIR:-${REPO_ROOT}/videos/real}"
STATE_DIR="${APEXNAV_REAL_RECORD_STATE_DIR:-${VIDEO_OUTPUT_DIR}/.recorder}"
STATE_FILE="${STATE_DIR}/session.env"
PID_FILE="${STATE_DIR}/daemon.pid"
MAP_RVIZ_CONFIG="${MAP_RVIZ_CONFIG:-${REPO_ROOT}/src/planner/exploration_manager/config/ApexNav_Map_Record.rviz}"
MAP_RVIZ_LOG="${STATE_DIR}/map_rviz.log"
MAP_FFMPEG_LOG="${STATE_DIR}/map_ffmpeg.log"
DETECTED_IMAGE_LOG="${STATE_DIR}/detected_image.log"
DETECTED_IMAGE_TOPIC="${DETECTED_IMAGE_TOPIC:-/detector/detect_img}"
DETECTED_IMAGE_FPS="${DETECTED_IMAGE_FPS:-6}"
DETECTED_IMAGE_CODEC="${DETECTED_IMAGE_CODEC:-mp4v}"
MAP_CAPTURE_FPS="${MAP_CAPTURE_FPS:-10}"
MAP_CAPTURE_PRESET="${MAP_CAPTURE_PRESET:-veryfast}"
MAP_CAPTURE_GOP="${MAP_CAPTURE_GOP:-30}"
MAP_WINDOW_WAIT_SECONDS="${MAP_WINDOW_WAIT_SECONDS:-20}"
DISPLAY="${DISPLAY:-:0}"
XAUTHORITY="${XAUTHORITY:-${HOME}/.Xauthority}"

export DISPLAY
export XAUTHORITY

mkdir -p "${VIDEO_OUTPUT_DIR}" "${STATE_DIR}"

if [[ -f "${PID_FILE}" ]]; then
  existing_pid="$(<"${PID_FILE}")"
  if [[ -n "${existing_pid}" ]] && kill -0 "${existing_pid}" 2>/dev/null; then
    echo "Recorder is already running with PID ${existing_pid}." >&2
    exit 1
  fi
fi

echo "$$" > "${PID_FILE}"

map_rviz_pid=""
map_window_id=""
map_record_pid=""
detected_image_pid=""
active_session_id=""
active_owner_pid=""

log() {
  printf '[record_real] %s\n' "$*" >&2
}

cleanup_pid_file() {
  if [[ -f "${PID_FILE}" ]] && [[ "$(<"${PID_FILE}")" == "$$" ]]; then
    rm -f "${PID_FILE}"
  fi
}

stop_pid() {
  local pid="$1"
  local signal="${2:-TERM}"

  if [[ -z "${pid}" ]] || ! kill -0 "${pid}" 2>/dev/null; then
    return 0
  fi

  kill "-${signal}" "${pid}" 2>/dev/null || true

  for _ in {1..30}; do
    if ! kill -0 "${pid}" 2>/dev/null; then
      return 0
    fi
    sleep 0.2
  done

  kill -KILL "${pid}" 2>/dev/null || true
}

slugify() {
  local value="${1:-}"
  value="$(printf '%s' "${value}" | tr '[:upper:]' '[:lower:]')"
  value="$(printf '%s' "${value}" | sed -E 's/[^a-z0-9]+/_/g; s/^_+//; s/_+$//')"
  if [[ -z "${value}" ]]; then
    value="task"
  fi
  printf '%s\n' "${value}"
}

find_window_id_by_pid() {
  local pid="$1"
  local timeout_seconds="$2"
  local start_time=$SECONDS

  while (( SECONDS - start_time < timeout_seconds )); do
    while read -r window_id; do
      [[ "${window_id}" == 0x* ]] || continue

      local window_pid
      window_pid="$(xprop -id "${window_id}" _NET_WM_PID 2>/dev/null | awk -F' = ' '/_NET_WM_PID/ {print $2}')"
      if [[ "${window_pid}" == "${pid}" ]]; then
        printf '%s\n' "${window_id}"
        return 0
      fi
    done < <(xwininfo -root -tree 2>/dev/null | awk '$1 ~ /^0x[0-9a-f]+$/ {print $1}')

    sleep 1
  done

  return 1
}

ensure_display_access() {
  if ! xwininfo -root >/dev/null 2>&1; then
    log "Cannot access X11 display ${DISPLAY}. Export DISPLAY/XAUTHORITY in this terminal first."
    exit 1
  fi
}

ensure_map_rviz() {
  if [[ -n "${map_rviz_pid}" ]] && kill -0 "${map_rviz_pid}" 2>/dev/null; then
    if [[ -n "${map_window_id}" ]] && xwininfo -id "${map_window_id}" >/dev/null 2>&1; then
      return 0
    fi
  fi

  stop_pid "${map_rviz_pid}" TERM
  map_rviz_pid=""
  map_window_id=""

  log "Launching dedicated RViz map window from ${MAP_RVIZ_CONFIG}"
  rosrun rviz rviz -d "${MAP_RVIZ_CONFIG}" __name:=apexnav_record_map_rviz >> "${MAP_RVIZ_LOG}" 2>&1 &
  map_rviz_pid=$!

  if ! map_window_id="$(find_window_id_by_pid "${map_rviz_pid}" "${MAP_WINDOW_WAIT_SECONDS}")"; then
    log "Failed to find the dedicated RViz window for PID ${map_rviz_pid}. Check ${MAP_RVIZ_LOG}"
    stop_pid "${map_rviz_pid}" TERM
    map_rviz_pid=""
    return 1
  fi

  log "Dedicated RViz map window is ready: ${map_window_id}"
}

stop_recording() {
  if [[ -n "${map_record_pid}" ]]; then
    log "Stopping map recording for session ${active_session_id}"
    stop_pid "${map_record_pid}" INT
    map_record_pid=""
  fi

  if [[ -n "${detected_image_pid}" ]]; then
    log "Stopping detected_image recording for session ${active_session_id}"
    stop_pid "${detected_image_pid}" INT
    detected_image_pid=""
  fi
}

start_recording() {
  local session_id="$1"
  local target_label="$2"
  local label_slug
  local map_output
  local detected_output

  ensure_map_rviz

  label_slug="$(slugify "${target_label}")"
  map_output="${VIDEO_OUTPUT_DIR}/${session_id}_${label_slug}_map.mp4"
  detected_output="${VIDEO_OUTPUT_DIR}/${session_id}_${label_slug}_detected_image.mp4"

  log "Starting detected_image recording -> ${detected_output}"
  python3 "${SCRIPT_DIR}/record_ros_image.py" \
    --topic "${DETECTED_IMAGE_TOPIC}" \
    --output "${detected_output}" \
    --fps "${DETECTED_IMAGE_FPS}" \
    --codec "${DETECTED_IMAGE_CODEC}" >> "${DETECTED_IMAGE_LOG}" 2>&1 &
  detected_image_pid=$!

  log "Starting RViz map recording -> ${map_output}"
  ffmpeg -hide_banner -loglevel warning -y \
    -f x11grab \
    -draw_mouse 0 \
    -framerate "${MAP_CAPTURE_FPS}" \
    -window_id "${map_window_id}" \
    -i "${DISPLAY}" \
    -c:v libx264 \
    -g "${MAP_CAPTURE_GOP}" \
    -preset "${MAP_CAPTURE_PRESET}" \
    -pix_fmt yuv420p \
    -movflags +frag_keyframe+empty_moov+default_base_moof \
    "${map_output}" >> "${MAP_FFMPEG_LOG}" 2>&1 &
  map_record_pid=$!

  active_session_id="${session_id}"
  log "Recording started for session ${session_id}"
}

shutdown() {
  stop_recording
  stop_pid "${map_rviz_pid}" TERM
  cleanup_pid_file
}

trap shutdown EXIT INT TERM

ensure_display_access

if [[ -f "${STATE_FILE}" ]]; then
  # shellcheck disable=SC1090
  source "${STATE_FILE}" || true
  if [[ -n "${owner_pid:-}" ]] && ! kill -0 "${owner_pid}" 2>/dev/null; then
    rm -f "${STATE_FILE}"
  fi
fi

ensure_map_rviz
log "Recorder is armed. Waiting for terminal 3 to trigger a session."

while true; do
  if [[ -f "${STATE_FILE}" ]]; then
    unset action session_id owner_pid target_label updated_at
    # shellcheck disable=SC1090
    source "${STATE_FILE}"

    if [[ "${action:-}" == "start" ]] && [[ -n "${session_id:-}" ]]; then
      if [[ "${active_session_id}" != "${session_id}" ]]; then
        stop_recording
        active_owner_pid="${owner_pid:-}"
        start_recording "${session_id}" "${target_label:-}"
      elif [[ -n "${active_owner_pid}" ]] && ! kill -0 "${active_owner_pid}" 2>/dev/null; then
        log "Session owner ${active_owner_pid} disappeared. Stopping recording."
        stop_recording
        active_session_id=""
        active_owner_pid=""
        rm -f "${STATE_FILE}"
      fi
    elif [[ "${action:-}" == "stop" ]] && [[ -n "${session_id:-}" ]] && [[ "${session_id}" == "${active_session_id}" ]]; then
      stop_recording
      active_session_id=""
      active_owner_pid=""
      rm -f "${STATE_FILE}"
      log "Session ${session_id} finished"
    fi
  else
    if [[ -n "${active_session_id}" ]] && [[ -n "${active_owner_pid}" ]] && ! kill -0 "${active_owner_pid}" 2>/dev/null; then
      log "Session owner ${active_owner_pid} exited without a stop signal. Cleaning up."
      stop_recording
      active_session_id=""
      active_owner_pid=""
    fi
  fi

  ensure_map_rviz || true
  sleep 1
done
