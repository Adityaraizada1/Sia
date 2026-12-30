#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODELS_DIR="$DIR/models"
mkdir -p "$MODELS_DIR"

PYTHON_BIN="/opt/homebrew/bin/python3.12"
if [ ! -x "$PYTHON_BIN" ]; then
  PYTHON_BIN="$(command -v python3.12 || command -v python3.11 || command -v python3)"
fi

UV_BIN="${HOME}/.local/bin/uv"
if [ ! -x "$UV_BIN" ]; then
  UV_BIN="$(command -v uv || true)"
fi

echo "Setting up Kokoro-82M TTS + NVIDIA Parakeet MLX STT environment with $PYTHON_BIN..."
if [ -n "$UV_BIN" ] && [ -x "$UV_BIN" ]; then
  "$UV_BIN" venv --python "$PYTHON_BIN" "$DIR/.venv" --allow-existing
  "$UV_BIN" pip install --python "$DIR/.venv/bin/python" kokoro-onnx soundfile numpy parakeet-mlx
else
  "$PYTHON_BIN" -m venv "$DIR/.venv"
  "$DIR/.venv/bin/pip" install --upgrade pip
  "$DIR/.venv/bin/pip" install kokoro-onnx soundfile numpy parakeet-mlx
fi

MODEL_FILE="$MODELS_DIR/kokoro-v1.0.onnx"
VOICES_FILE="$MODELS_DIR/voices-v1.0.bin"

if [ ! -f "$MODEL_FILE" ]; then
  echo "Downloading Kokoro-82M quantized ONNX model..."
  curl -fL "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/kokoro-v1.0.int8.onnx" -o "$MODEL_FILE"
fi

if [ ! -f "$VOICES_FILE" ]; then
  echo "Downloading Kokoro-82M voices pack..."
  curl -fL "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/voices-v1.0.bin" -o "$VOICES_FILE"
fi

echo "Kokoro-82M TTS + NVIDIA Parakeet MLX STT engine is ready!"
