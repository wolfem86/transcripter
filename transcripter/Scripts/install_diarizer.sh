#!/usr/bin/env bash
set -euo pipefail

# Clones, builds, and sets up sherpa-onnx + speaker-diarization models for
# Transcripter's optional "separate the Other channel into distinct voices"
# feature (DiarizationRunner). Entirely optional and additive: skip this
# script and Transcripter behaves exactly as it always has, with everyone
# besides you showing up as a single undifferentiated "Other".
#
# Fully local/offline once installed: the models are a one-time download,
# and there are zero network calls or ongoing cost at transcription time --
# same story as whisper.cpp, not a cloud API and not a per-use charge.
#
# Requires the same Xcode Command Line Tools (git, clang, cmake) as
# Scripts/install_whisper.sh -- if that script already ran successfully on
# this Mac, you already have everything this one needs.
#
# Usage: Scripts/install_diarizer.sh
#
# NOTE: this integration hasn't been built/run on an actual Mac yet (this
# project is developed without access to a macOS toolchain -- see
# docs/SETUP.md's "first build is the real first compile" note, which
# applies doubly hard here since it's a brand-new dependency). The CLI flag
# names, model filenames, and build steps below were confirmed directly
# against sherpa-onnx's own source and release pages, but if anything here
# doesn't match what actually happens on your machine, send back the exact
# error/output and it'll get fixed -- same as every other real bug found in
# this project so far.

INSTALL_DIR="${SHERPA_ONNX_DIR:-$HOME/sherpa-onnx}"

if ! command -v git >/dev/null 2>&1; then
  echo "git is required. Install Xcode Command Line Tools first: xcode-select --install" >&2
  exit 1
fi
if ! command -v cmake >/dev/null 2>&1; then
  echo "cmake is required. Install it via Homebrew: brew install cmake" >&2
  exit 1
fi

if [ ! -d "$INSTALL_DIR" ]; then
  echo "==> Cloning sherpa-onnx into $INSTALL_DIR"
  git clone https://github.com/k2-fsa/sherpa-onnx.git "$INSTALL_DIR"
else
  echo "==> Using existing sherpa-onnx checkout at $INSTALL_DIR"
fi

cd "$INSTALL_DIR"

BINARY="$INSTALL_DIR/build/bin/sherpa-onnx-offline-speaker-diarization"

if [ -f "$BINARY" ] && [ "${FORCE_REBUILD:-0}" != "1" ]; then
  echo "==> sherpa-onnx already built at $BINARY (set FORCE_REBUILD=1 to rebuild from scratch)"
else
  echo "==> Building sherpa-onnx (this also pulls in ONNX Runtime as part of the"
  echo "    build, so expect it to take noticeably longer than whisper.cpp did --"
  echo "    several minutes is normal, not stuck)"
  cmake -B build
  cmake --build build --config Release -j

  if [ ! -f "$BINARY" ]; then
    echo "" >&2
    echo "Could not find $BINARY after building." >&2
    echo "Check the build output above for errors. If the build succeeded but the" >&2
    echo "binary landed somewhere else under $INSTALL_DIR/build, run:" >&2
    echo "  find $INSTALL_DIR/build -name '*speaker-diarization*' -type f" >&2
    echo "and send back what it finds so the install script can be corrected." >&2
    exit 1
  fi
fi

MODELS_DIR="$INSTALL_DIR/models"
mkdir -p "$MODELS_DIR"
cd "$MODELS_DIR"

SEGMENTATION_DIR="$MODELS_DIR/sherpa-onnx-pyannote-segmentation-3-0"
SEGMENTATION_MODEL="$SEGMENTATION_DIR/model.onnx"
if [ -f "$SEGMENTATION_MODEL" ]; then
  echo "==> Segmentation model already downloaded: $SEGMENTATION_MODEL"
else
  echo "==> Downloading segmentation model (pyannote segmentation-3.0)"
  curl -L -o segmentation.tar.bz2 "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-segmentation-models/sherpa-onnx-pyannote-segmentation-3-0.tar.bz2"
  tar xjf segmentation.tar.bz2
  rm segmentation.tar.bz2
fi

EMBEDDING_MODEL="$MODELS_DIR/3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx"
if [ -f "$EMBEDDING_MODEL" ]; then
  echo "==> Embedding model already downloaded: $EMBEDDING_MODEL"
else
  echo "==> Downloading speaker embedding model"
  curl -L -o "$EMBEDDING_MODEL" "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx"
fi

echo ""
echo "======================================================================"
echo "sherpa-onnx speaker diarization is built and ready."
echo ""
echo "In Transcripter -> Preferences, under \"Speaker separation for Other\", set:"
echo "  Diarizer binary path:      $BINARY"
echo "  Segmentation model path:   $SEGMENTATION_MODEL"
echo "  Embedding model path:      $EMBEDDING_MODEL"
echo ""
echo "Note on the embedding model: it was trained on Mandarin speech"
echo "(3dspeaker/eres2net), not English. That's fine here -- it's a"
echo "voiceprint/acoustic model, not a language model, so it doesn't need to"
echo "understand what's being said to tell voices apart. If separation"
echo "quality on your English calls isn't good enough in practice, an"
echo "English-trained alternative (NVIDIA NeMo TitaNet) exists and can be"
echo "swapped in later -- ask for that change if you hit this."
echo ""
echo "This lives outside the Transcripter project at $INSTALL_DIR, so it is"
echo "untouched by app rebuilds -- rerunning this script is a fast no-op"
echo "once everything is already downloaded and built."
echo ""
echo "This whole feature is optional. Leaving the three Preferences fields"
echo "blank (the default, if you skip this script entirely) keeps the"
echo "original behavior: the Other channel stays a single undifferentiated"
echo "speaker, same as before this existed."
echo "======================================================================"
