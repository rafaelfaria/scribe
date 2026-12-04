#!/bin/bash
# Produces a signed, notarized, stapled dist/Scribe-<version>.dmg.
#
#   scripts/release.sh 1.0.0 [build-number]
#
# One-time setup (stores an app-specific password in your keychain; create it
# at account.apple.com → Sign-In and Security → App-Specific Passwords):
#   xcrun notarytool store-credentials scribe-notary \
#     --apple-id <your Apple ID email> --team-id <TEAM ID>
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version> [build]}"
BUILD="${2:-$(date +%Y%m%d%H%M)}"
PROFILE="${SCRIBE_NOTARY_PROFILE:-scribe-notary}"
APP="build/Scribe.app"
DMG="dist/Scribe-$VERSION.dmg"

if ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
  echo "Notarization credentials '$PROFILE' not found. Run the one-time setup in this script's header." >&2
  exit 1
fi

python3 scripts/gen-credits.py
SCRIBE_VERSION="$VERSION" SCRIBE_BUILD="$BUILD" SCRIBE_RELEASE=1 ./build.sh

IDENTITY="$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=\(Developer ID Application.*\)/\1/p')"
[[ -n "$IDENTITY" ]] || { echo "App is not Developer ID signed." >&2; exit 1; }
codesign --verify --strict --deep --verbose=2 "$APP"

mkdir -p dist
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Scribe" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"

xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$DMG"
spctl --assess --type open --context context:primary-signature --verbose "$DMG"

echo "Ready to ship: $DMG"
