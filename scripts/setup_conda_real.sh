#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ENV_NAME="${APEXNAV_ENV_NAME:-apexnav-real}"
CUDA_FLAVOR="${APEXNAV_TORCH_CUDA:-cu124}"
ENV_FILE="${REPO_ROOT}/apexnav_real_environment.yaml"

source "${HOME}/anaconda3/etc/profile.d/conda.sh"

if ! conda env list | awk 'NR>2 {print $1}' | grep -Fxq "${ENV_NAME}"; then
  conda env create -n "${ENV_NAME}" -f "${ENV_FILE}"
else
  conda env update -n "${ENV_NAME}" -f "${ENV_FILE}"
fi

conda install -n "${ENV_NAME}" -y -c conda-forge ompl armadillo osqp-eigen

conda activate "${ENV_NAME}"
source /opt/ros/noetic/setup.bash

export PYTHONPATH="/opt/ros/noetic/lib/python3/dist-packages:${PYTHONPATH:-}"
export LD_LIBRARY_PATH="/opt/ros/noetic/lib:${LD_LIBRARY_PATH:-}"
export HF_ENDPOINT="${HF_ENDPOINT:-https://hf-mirror.com}"

python -m pip install --upgrade pip setuptools wheel

python -m pip install catkin_pkg "empy==3.3.4"

python -m pip install \
  torch==2.5.0 \
  torchvision==0.20.0 \
  torchaudio==2.5.0 \
  --index-url "https://download.pytorch.org/whl/${CUDA_FLAVOR}"

python -m pip install salesforce-lavis==1.0.2
python -m pip install -e "${REPO_ROOT}"

echo
echo "Conda environment '${ENV_NAME}' is ready."
echo "Next steps:"
echo "  1. source ${REPO_ROOT}/scripts/activate_apexnav_real.sh"
echo "  2. ${REPO_ROOT}/scripts/build_catkin_real.sh"
