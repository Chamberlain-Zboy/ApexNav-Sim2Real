#!/bin/bash
set -e

ports=(12181 12182 12183 12184)

echo "[1/3] Killing old listeners (if any)..."
for p in "${ports[@]}"; do
  fuser -k ${p}/tcp >/dev/null 2>&1 || true
done

echo "[2/3] Starting VLM services..."
export HF_ENDPOINT=https://hf-mirror.com
conda run -n apexnav python -m vlm.detector.grounding_dino --port 12181 > gdino.log 2>&1 &
conda run -n apexnav python -m vlm.itm.blip2itm        --port 12182 > blip2.log 2>&1 &
conda run -n apexnav python -m vlm.segmentor.sam       --port 12183 > sam.log   2>&1 &
conda run -n apexnav python -m vlm.detector.yolov7     --port 12184 > yolo.log  2>&1 &

sleep 25
echo "[3/3] Checking ports..."
ss -ltnp | egrep ":(12181|12182|12183|12184)\b" || true

echo "Logs: gdino.log blip2.log sam.log yolo.log"

# for p in 12181 12182 12183 12184; do sudo fuser -k ${p}/tcp; done
