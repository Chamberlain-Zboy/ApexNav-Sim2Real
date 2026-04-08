#!/bin/bash
set -e

ports=(12181 12182 12183 12184)
LOG_DIR="${APEXNAV_VLM_LOG_DIR:-${APEXNAV_LOG_DIR:-}}"

if [[ -n "${LOG_DIR}" ]]; then
  mkdir -p "${LOG_DIR}"
  GDINO_LOG="${LOG_DIR}/gdino.log"
  BLIP2_LOG="${LOG_DIR}/blip2.log"
  SAM_LOG="${LOG_DIR}/sam.log"
  YOLO_LOG="${LOG_DIR}/yolo.log"
else
  GDINO_LOG="/dev/null"
  BLIP2_LOG="/dev/null"
  SAM_LOG="/dev/null"
  YOLO_LOG="/dev/null"
fi

echo "[1/3] Killing old listeners (if any)..."
for p in "${ports[@]}"; do
  fuser -k ${p}/tcp >/dev/null 2>&1 || true
done

echo "[2/3] Starting VLM services..."
export HF_ENDPOINT=https://hf-mirror.com
conda run -n apexnav python -m vlm.detector.grounding_dino --port 12181 > "${GDINO_LOG}" 2>&1 &
conda run -n apexnav python -m vlm.itm.blip2itm        --port 12182 > "${BLIP2_LOG}" 2>&1 &
conda run -n apexnav python -m vlm.segmentor.sam       --port 12183 > "${SAM_LOG}"   2>&1 &
conda run -n apexnav python -m vlm.detector.yolov7     --port 12184 > "${YOLO_LOG}"  2>&1 &

sleep 25
echo "[3/3] Checking ports..."
ss -ltnp | egrep ":(12181|12182|12183|12184)\b" || true

if [[ -n "${LOG_DIR}" ]]; then
  echo "Logs: ${GDINO_LOG} ${BLIP2_LOG} ${SAM_LOG} ${YOLO_LOG}"
else
  echo "Logs disabled. Set APEXNAV_VLM_LOG_DIR=/path to keep VLM log files."
fi

# for p in 12181 12182 12183 12184; do sudo fuser -k ${p}/tcp; done
