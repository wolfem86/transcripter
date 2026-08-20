#!/usr/bin/env bash
set -euo pipefail

# Clones, builds, and sets up whisper.cpp + a starter model for Transcripter.
# Requires Xcode Command Line Tools (git, clang, cmake): xcode-select --install
#
# Usage: Scripts/install_whisper.sh [model]
#   model: tiny.en | base.en | small.en | medium.en | large-v3   (default: base.en)

MODEL="${1:-base.en}"
INSTALL_DIR="${WHISPER_CPP_DIR:-$HOME/whisper.cpp}"

if ! command -v git >/dev/null 2>&1; then
  echo "git is required. Install Xcode Command Line Tools first: xcode-select --install" >&2
  exit 1
fi
if ! command -v cmake >/dev/null 2>&1; then
  echo "cmake is required. Install it via Homebrew: brew install cmake" >&2
  exit 1
fi

if [ ! -d "$INSTALL_DIR" ]; then
  echo "==> Cloning whisper.cpp into $INSTALL_DIR"
  git clone https://github.com/ggerganov/whisper.cpp.git "$INSTALL_DIR"
else
  echo "==> Using existing whisper.cpp checkout at $INSTALL_DIR"
fi

cd "$INSTALL_DIR"

BINARY="$INSTALL_DIR/build/bin/whisper-cli"
[ -f "$BINARY" ] || BINARY="$INSTALL_DIR/build/bin/main"  # older checkouts name it "main"

if [ -f "$BINARY" ] && [ "${FORCE_REBUILD:-0}" != "1" ]; then
  echo "==> whisper.cpp already built at $BINARY (set FORCE_REBUILD=1 to rebuild from scratch)"
else
  echo "==> Building whisper.cpp (uses Metal acceleration automatically on Apple Silicon)"
  cmake -B build
  cmake --build build --config Release -j

  BINARY="$INSTALL_DIR/build/bin/whisper-cli"
  [ -f "$BINARY" ] || BINARY="$INSTALL_DIR/build/bin/main"
  if [ ! -f "$BINARY" ]; then
    echo "Could not find a built whisper CLI binary under $INSTALL_DIR/build/bin" >&2
    exit 1
  fi
fi

MODEL_PATH="$INSTALL_DIR/models/ggml-$MODEL.bin"
if [ -f "$MODEL_PATH" ]; then
  echo "==> Model already downloaded: $MODEL_PATH"
else
  echo "==> Downloading model: $MODEL"
  bash "$INSTALL_DIR/models/download-ggml-model.sh" "$MODEL"
fi

echo ""
echo "======================================================================"
echo "whisper.cpp is built and ready."
echo ""
echo "In Transcripter -> Preferences, set:"
echo "  whisper.cpp binary path: $BINARY"
echo "  whisper.cpp model path:  $MODEL_PATH"
echo ""
echo "Model size/speed/accuracy tradeoff: tiny.en is fastest/least accurate,"
echo "base.en is a good default, small.en/medium.en trade speed for accuracy,"
echo "large-v3 is most accurate but slowest and largest (~3GB)."
echo ""
echo "This lives outside the Transcripter project at $INSTALL_DIR, so it is"
echo "untouched by app rebuilds -- rerunning this script is a fast no-op"
echo "once the binary and model already exist."
echo "======================================================================"
