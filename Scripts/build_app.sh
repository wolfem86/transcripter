#!/usr/bin/env bash
set -euo pipefail

# Builds Transcripter.app from the Swift Package and assembles a real macOS
# app bundle. `swift build` alone only produces a bare Unix executable; a
# menu bar app needs a proper .app/Contents/{MacOS,Info.plist} layout for
# LSUIElement (no Dock icon), permission-prompt attribution, etc. to work.
#
# Usage: Scripts/build_app.sh [debug|release]
#
# Signing identity: by default this ad-hoc signs the app, which means macOS
# treats every rebuild as a brand-new app for permission purposes (TCC ties
# Microphone/Screen Recording grants to the code signature) -- you'll be
# re-prompted, or see a stale "already granted" toggle next to a fresh
# permission dialog, on every rebuild. To stop that, create a persistent
# local signing certificate once (see docs/SETUP.md, "Stop re-granting
# permissions on every rebuild") -- that step writes
# ~/.transcripter/build.local.env with TRANSCRIPTER_SIGN_IDENTITY set, which
# this script picks up automatically on every future run, in every new
# terminal, with nothing to re-export by hand.
#
# IMPORTANT: that file lives in your home directory, NOT inside this project
# folder, on purpose. If it lived in Scripts/ (as it used to), replacing this
# whole project folder with a freshly-unzipped copy -- which is a completely
# normal thing to do when picking up a code update -- would silently delete
# it, revert you to ad-hoc signing, and trigger a fresh permission prompt on
# the very next build with no obvious cause. Living outside the project
# folder means it survives no matter how many times the folder itself gets
# replaced.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# Local, machine-specific settings (currently just the signing identity)
# persist here, outside the project folder, so they survive both new
# terminal sessions and the project folder itself being replaced.
LOCAL_ENV="$HOME/.transcripter/build.local.env"
LEGACY_LOCAL_ENV="$ROOT_DIR/Scripts/build.local.env"
if [ -f "$LOCAL_ENV" ]; then
  # shellcheck disable=SC1090
  source "$LOCAL_ENV"
elif [ -f "$LEGACY_LOCAL_ENV" ]; then
  echo "==> Found a legacy Scripts/build.local.env -- migrating it to $LOCAL_ENV"
  echo "    so it survives future project-folder replacements."
  mkdir -p "$(dirname "$LOCAL_ENV")"
  cp "$LEGACY_LOCAL_ENV" "$LOCAL_ENV"
  # shellcheck disable=SC1090
  source "$LOCAL_ENV"
fi

CONFIG="${1:-release}"
SIGN_IDENTITY="${TRANSCRIPTER_SIGN_IDENTITY:--}"
APP_NAME="Transcripter"
BUNDLE="$ROOT_DIR/build/$APP_NAME.app"

echo "==> Building ($CONFIG)…"
swift build -c "$CONFIG"

BIN_PATH="$ROOT_DIR/.build/$CONFIG/$APP_NAME"
if [ ! -f "$BIN_PATH" ]; then
  echo "Build did not produce the expected binary at $BIN_PATH" >&2
  exit 1
fi

echo "==> Assembling app bundle at $BUNDLE"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS"
mkdir -p "$BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$BUNDLE/Contents/MacOS/$APP_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$BUNDLE/Contents/Info.plist"

echo "==> Code signing with identity: $SIGN_IDENTITY"
if [ "$SIGN_IDENTITY" = "-" ]; then
  echo "    Ad-hoc signature -- macOS will treat this build as a new app for"
  echo "    permission purposes and may re-prompt for Microphone/Screen Recording"
  echo "    access. Set TRANSCRIPTER_SIGN_IDENTITY to a stable local certificate"
  echo "    to stop that; see docs/SETUP.md."
fi
codesign --force --deep --sign "$SIGN_IDENTITY" "$BUNDLE"

echo "==> Done: $BUNDLE"
echo "Run it with: open \"$BUNDLE\""
