#!/bin/bash
set -Eeuo pipefail
exec > >(tee -a /tmp/cinexis-startup.log) 2>&1
export PYTHONUNBUFFERED=1

# Error trap
trap 'rc=$?; echo "STARTUP ERROR: line $LINENO status $rc command: $BASH_COMMAND" >&2' ERR
trap 'rc=$?; echo "STARTUP EXIT: status $rc" >&2' EXIT
echo "Startup diagnostics: Python version"
python3 --version
echo "Checking handler dependencies"
python3 -c 'import requests, runpod, safetensors; print("Handler dependencies OK", flush=True)'

echo "🚀 Starting T2V entrypoint script..."

MODEL_ROOT="/comfyui/models"
LORA_ROOT="/comfyui/models/loras"

# Preserve shared storage; change only container-local model links.
if [ -d /runpod-volume ]; then
  MODEL_ROOT="/runpod-volume/models"
elif [ -d /workspace ]; then
  MODEL_ROOT="/workspace/models"
fi
mkdir -p "$MODEL_ROOT"
if [ "$MODEL_ROOT" != "/comfyui/models" ]; then
  if [ -d /comfyui/models ] && [ ! -L /comfyui/models ]; then
    backup=$(mktemp -d /comfyui/models.local.XXXXXXXX)
    mv /comfyui/models "$backup/models"
  fi
  ln -sfnT "$MODEL_ROOT" /comfyui/models
fi
if [ ! -e "$MODEL_ROOT/loras" ] && [ ! -L "$MODEL_ROOT/loras" ]; then
  if [ "$MODEL_ROOT" != "/comfyui/models" ] && [ -d "$(dirname "$MODEL_ROOT")/loras" ]; then
    ln -sT "$(dirname "$MODEL_ROOT")/loras" "$MODEL_ROOT/loras" || [ -d "$MODEL_ROOT/loras" ]
  else
    mkdir -p "$MODEL_ROOT/loras"
  fi
fi
[ -d "$MODEL_ROOT/loras" ] || { echo "Invalid LoRA directory or link" >&2; exit 1; }
echo "Model root: $MODEL_ROOT"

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
  if model_valid "$dest"; then
    echo "Verified $(basename "$dest")"
    return 0
  fi
  echo "Repairing or downloading $(basename "$dest")"
  df -h "$(dirname "$MODEL_ROOT")" || true
  mkdir -p "$(dirname "$dest")"
  tmp=$(mktemp "${dest}.part.XXXXXXXX")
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


# Test image only: serialize I2V downloads and never remove existing T2V files.
(
  flock -x 9
  for noise in high low; do
    name="wan2.2_i2v_${noise}_noise_14B_fp8_scaled.safetensors"
    dest="$MODEL_ROOT/diffusion_models/$name"
    if ! model_valid "$dest"; then
      free=$(df -PB1 "$MODEL_ROOT" | awk 'NR==2 {print $4}')
      [ "$free" -ge 18000000000 ] || { echo "I2V: insufficient free storage (need 18 GB per missing model)" >&2; exit 1; }
      download_if_missing "$WAN_BASE/diffusion_models/$name" "$dest"
    fi
  done
) 9>"$MODEL_ROOT/.cinexis-i2v.lock"
echo "Model checks completed; starting ComfyUI"
mkdir -p /comfyui/input /comfyui/output
python3 -u /comfyui/main.py --listen 0.0.0.0 --port 8188 --disable-auto-launch &
COMFY_PID=$!
for ((i=0; i<300; i++)); do
  if ! kill -0 "$COMFY_PID" 2>/dev/null; then
    echo "ComfyUI exited during startup" >&2
    wait "$COMFY_PID" || { rc=$?; echo "ComfyUI exit status: $rc" >&2; exit "$rc"; }
    exit 1
  fi
  if curl -fsS --max-time 2 http://127.0.0.1:8188/system_stats >/dev/null 2>&1; then
    echo "ComfyUI ready; starting handler"
    python3 -u /app/handler.py
    exit 0
  fi
  sleep 1
done
echo "ComfyUI readiness timeout" >&2
exit 1
