#!/bin/bash
# Builds build/Deskmix-<version>.dmg (app + Applications shortcut) for a GitHub release.
# Usage: ./scripts/make-dmg.sh
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="Deskmix"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
DMG="build/${APP_NAME}-${VERSION}.dmg"
STAGING="build/dmg"

./build.sh

echo "==> Creating ${DMG}…"
rm -rf "$STAGING" "$DMG"
mkdir -p "$STAGING"
cp -R "build/${APP_NAME}.app" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
rm -rf "$STAGING"

echo "Done: $DMG"
shasum -a 256 "$DMG"
