#!/bin/bash
# Builds Scribe.app into ./build. Pass --run to launch it afterwards.
#
# Env overrides:
#   SCRIBE_VERSION / SCRIBE_BUILD   marketing version and build number
#   SCRIBE_SIGN_IDENTITY            signing identity (default: Developer ID Application)
#   SCRIBE_RELEASE=1                add a secure timestamp (needed for notarization)
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Scribe"
APP="build/Scribe.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Scribe"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/Credits.html "$APP/Contents/Resources/"

# llama.cpp ships as a dynamic framework; embed it and point the binary at it.
BIN_DIR="$(dirname "$BIN")"
mkdir -p "$APP/Contents/Frameworks"
cp -R "$BIN_DIR/llama.framework" "$APP/Contents/Frameworks/"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/Scribe" 2>/dev/null || true

PLIST="$APP/Contents/Info.plist"
[[ -n "${SCRIBE_VERSION:-}" ]] && /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $SCRIBE_VERSION" "$PLIST"
[[ -n "${SCRIBE_BUILD:-}" ]] && /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $SCRIBE_BUILD" "$PLIST"

# Dev and release builds share the Developer ID identity so macOS keeps the
# Microphone/Accessibility grants across rebuilds and when switching between them.
IDENTITY="${SCRIBE_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')}"
if [[ -z "$IDENTITY" ]]; then
  echo "warning: no Developer ID Application identity; signing ad hoc (not distributable)" >&2
  IDENTITY="-"
fi
TIMESTAMP="--timestamp=none"
[[ "${SCRIBE_RELEASE:-}" == "1" ]] && TIMESTAMP="--timestamp"

# Sign nested code first; the app signature covers it.
codesign --force --options runtime $TIMESTAMP --sign "$IDENTITY" "$APP/Contents/Frameworks/llama.framework"
codesign --force --options runtime $TIMESTAMP \
  --entitlements Resources/Scribe.entitlements \
  --sign "$IDENTITY" "$APP"

echo "Built $APP ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST"))"
if [[ "${1:-}" == "--run" ]]; then
  pkill -x Scribe 2>/dev/null || true
  open "$APP"
fi
