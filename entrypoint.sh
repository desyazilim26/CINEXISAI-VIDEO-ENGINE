#!/bin/bash
set -Eeuo pipefail
exec > >(tee -a /tmp/cinexis-startup.log) 2>&1
export PYTHONUNBUFFERED=1

# Error trap
trap 'rc=$?; echo "STARTUP ERROR: line $LINENO status $rc" >&2' ERR

echo "🚀 Starting T2V entrypoint script..."

MODEL_ROOT="/comfyui/models"
LORA_ROOT="/comfyui/models/loras"

# Wire shared storage safely (prefer volume when present)
if [ -d /runpod-volume ]; then
  mkdir -p /runpod-volume/models /runpod-volume/loras
  MODEL_ROOT="/runpod-volume/models"
  LORA_ROOT="/runpod-volume/loras"

  # Point ComfyUI to the volume-backed models so loaders see the files
  if [ -e /comfyui/models ] && [ ! -L /comfyui/models ]; then
    mv /comfyui/models "/comfyui/models.local.$(date +%s)"
  fi
  ln -sfnT "$MODEL_ROOT" /comfyui/models

  if [ -e /comfyui/models/loras ] && [ ! -L /comfyui/models/loras ]; then
    mv /comfyui/models/loras "/comfyui/models/loras.local.$(date +%s)"
  fi
  ln -sfnT "$LORA_ROOT" /comfyui/models/loras

elif [ -d /workspace ]; then
  # Some RunPod templates mount the volume at /workspace; normalize to expected path
  mkdir -p /workspace/models /workspace/loras
  MODEL_ROOT="/workspace/models"
  LORA_ROOT="/workspace/loras"
  ln -sfnT /workspace /runpod-volume

  if [ -e /comfyui/models ] && [ ! -L /comfyui/models ]; then
    mv /comfyui/models "/comfyui/models.local.$(date +%s)"
  fi
  ln -sfnT "$MODEL_ROOT" /comfyui/models

  if [ -e /comfyui/models/loras ] && [ ! -L /comfyui/models/loras ]; then
    mv /comfyui/models/loras "/comfyui/models/loras.local.$(date +%s)"
  fi
  ln -sfnT "$LORA_ROOT" /comfyui/models/loras
else
  mkdir -p "$MODEL_ROOT" "$LORA_ROOT"
fi

model_valid() {
  [ -s "$1" ] || return 1
  python3 - "$1" <<'PY'
import sys
from safetensors import safe_open
try:
    with safe_open(sys.argv[1], framework="pt", device="cpu") as f:
        if not f.keys():
            raise ValueError("empty model")
except Exception as e:
    print(f"Invalid model {sys.argv[1]}: {e}", file=sys.stderr)
    sys.exit(1)
PY
}

download_if_missing() {
  local url="$1"
  local dest="$2"
  local tmp
  mkdir -p "$(dirname "$dest")"
  tmp=$(mktemp "${dest}.part.XXXXXXXX")
  if model_valid "$dest"; then
    echo "Verified $(basename "$dest")"
    rm -f -- "$tmp"
    return 0
  fi
  echo "Repairing or downloading $(basename "$dest")"
  df -h "$(dirname "$MODEL_ROOT")" || true
  mkdir -p "$(dirname "$dest")"
  curl -L --fail --retry 8 --retry-delay 5 --retry-connrefused --output "$tmp" "$url" || { rm -f -- "$tmp"; return 1; }
  model_valid "$tmp" || { rm -f -- "$tmp"; return 1; }
  mv -f -- "$tmp" "$dest"
}

  WAN_BASE="https://huggingface.co/Comfy-Org/Wan_2.2_ComfyUI_Repackaged/resolve/main/split_files"
  WAN_BASE_21="https://huggingface.co/Comfy-Org/Wan_2.1_ComfyUI_repackaged/resolve/main/split_files"

  download_if_missing \
    "${WAN_BASE}/diffusion_models/wan2.2_t2v_high_noise_14B_fp8_scaled.safetensors" \
    "${MODEL_ROOT}/diffusion_models/wan2.2_t2v_high_noise_14B_fp8_scaled.safetensors"
  download_if_missing \
    "${WAN_BASE}/diffusion_models/wan2.2_t2v_low_noise_14B_fp8_scaled.safetensors" \
    "${MODEL_ROOT}/diffusion_models/wan2.2_t2v_low_noise_14B_fp8_scaled.safetensors"
  download_if_missing \
    "${WAN_BASE_21}/vae/wan_2.1_vae.safetensors" \
    "${MODEL_ROOT}/vae/wan_2.1_vae.safetensors"
  download_if_missing \
    "${WAN_BASE_21}/text_encoders/umt5_xxl_fp16.safetensors" \
    "${MODEL_ROOT}/text_encoders/umt5_xxl_fp16.safetensors"
  download_if_missing \
    "${WAN_BASE_21}/clip_vision/clip_vision_h.safetensors" \
    "${MODEL_ROOT}/clip_vision/clip_vision_h.safetensors"


echo "Model checks completed; starting ComfyUI"
mkdir -p /comfyui/input /comfyui/output
python3 -u /comfyui/main.py --listen 0.0.0.0 --port 8188 --disable-auto-launch &
COMFY_PID=$!
for ((i=0; i<300; i++)); do
  if ! kill -0 "$COMFY_PID" 2>/dev/null; then
    echo "ComfyUI exited during startup" >&2
    exit 1
  fi
  if curl -fsS --max-time 2 http://127.0.0.1:8188/system_stats >/dev/null 2>&1; then
    echo "ComfyUI ready; starting handler"
    exec python3 -u /app/handler.py
  fi
  sleep 1
done
echo "ComfyUI readiness timeout" >&2
exit 1
