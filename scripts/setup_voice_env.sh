#!/usr/bin/env bash
set -euo pipefail

# Sets up the isolated Python virtualenv (~/.local/share/parakeet-mlx) used by Block's
# local speech worker (scripts/parakeet_worker.py).
#
# Usage:
#   ./scripts/setup_voice_env.sh          # Fast Russian/CPU default (GigaAM v3 ONNX, ~35ms)
#   ./scripts/setup_voice_env.sh --all    # Full multi-model pack (GigaAM v3 + Qwen3-ASR + Whisper + Parakeet MLX)

VENV_DIR="$HOME/.local/share/parakeet-mlx"
INSTALL_ALL=false
if [[ "${1:-}" == "--all" ]]; then
  INSTALL_ALL=true
fi

PYTHON_BIN="${PYTHON_BIN:-python3}"
if ! command -v "$PYTHON_BIN" >/dev/null 2>&1; then
  echo "Error: python3 is required (Python 3.10+ recommended)." >&2
  exit 1
fi

echo "==> Creating isolated voice environment at: $VENV_DIR"
mkdir -p "$(dirname "$VENV_DIR")"
"$PYTHON_BIN" -m venv "$VENV_DIR"

PIP="$VENV_DIR/bin/pip"
"$PIP" install --upgrade pip wheel >/dev/null

echo "==> Installing default GigaAM v3 ONNX runtime (fast local CPU ASR)..."
"$PIP" install onnx-asr onnxruntime numpy huggingface_hub tqdm

if [[ "$INSTALL_ALL" == "true" ]]; then
  echo "==> Installing Apple Silicon MLX speech backends (Qwen3-ASR, Whisper, Parakeet)..."
  "$PIP" install mlx mlx-audio mlx-whisper parakeet-mlx
fi

echo "==> Done. Open Block -> Settings -> Models to download GigaAM v3 or any additional local model."
