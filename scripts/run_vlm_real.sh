#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
LOG_DIR="${APEXNAV_LOG_DIR:-${REPO_ROOT}}"
STARTUP_TIMEOUT="${VLM_STARTUP_TIMEOUT:-240}"
POLL_INTERVAL="${VLM_POLL_INTERVAL:-2}"

names=(gdino blip2 sam yolo)
ports=(12181 12182 12183 12184)
commands=(
  "python -m vlm.detector.grounding_dino --port 12181"
  "python -m vlm.itm.blip2itm --port 12182"
  "python -m vlm.segmentor.sam --port 12183"
  "python -m vlm.detector.yolov7 --port 12184"
)
logs=(
  "${LOG_DIR}/gdino.log"
  "${LOG_DIR}/blip2.log"
  "${LOG_DIR}/sam.log"
  "${LOG_DIR}/yolo.log"
)

source "${SCRIPT_DIR}/activate_apexnav_real.sh"

mkdir -p "${LOG_DIR}"

print_logs() {
  local idx="$1"
  echo "[error] ${names[$idx]} failed to start. Recent log:" >&2
  if [[ -f "${logs[$idx]}" ]]; then
    tail -n 40 "${logs[$idx]}" >&2 || true
  else
    echo "  (log file not found: ${logs[$idx]})" >&2
  fi
}

cleanup_on_failure() {
  local pid
  for pid in "${pids[@]:-}"; do
    if [[ -n "${pid}" ]] && kill -0 "${pid}" >/dev/null 2>&1; then
      kill "${pid}" >/dev/null 2>&1 || true
    fi
  done
}

for p in "${ports[@]}"; do
  fuser -k "${p}/tcp" >/dev/null 2>&1 || true
done

for log_path in "${logs[@]}"; do
  : > "${log_path}"
done

declare -a pids=()
for i in "${!commands[@]}"; do
  bash -lc "${commands[$i]}" > "${logs[$i]}" 2>&1 &
  pids[$i]=$!
done

echo "Waiting for VLM services to start..."
echo "  First BLIP2 startup may download model files and take a few minutes."

deadline=$((SECONDS + STARTUP_TIMEOUT))
declare -a started=(0 0 0 0)

while (( SECONDS < deadline )); do
  ready_count=0

  for i in "${!ports[@]}"; do
    if ss -ltn "( sport = :${ports[$i]} )" | tail -n +2 | grep -q .; then
      started[$i]=1
      ready_count=$((ready_count + 1))
      continue
    fi

    if ! kill -0 "${pids[$i]}" >/dev/null 2>&1; then
      print_logs "${i}"
      cleanup_on_failure
      exit 1
    fi
  done

  if (( ready_count == ${#ports[@]} )); then
    break
  fi

  sleep "${POLL_INTERVAL}"
done

for i in "${!ports[@]}"; do
  if [[ "${started[$i]}" != "1" ]]; then
    echo "[error] Timed out waiting for ${names[$i]} on port ${ports[$i]}." >&2
    print_logs "${i}"
    cleanup_on_failure
    exit 1
  fi
done

ss -ltnp | egrep ":(12181|12182|12183|12184)\\b"

echo "Logs:"
echo "  ${LOG_DIR}/gdino.log"
echo "  ${LOG_DIR}/blip2.log"
echo "  ${LOG_DIR}/sam.log"
echo "  ${LOG_DIR}/yolo.log"
