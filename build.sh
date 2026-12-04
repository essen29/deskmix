#!/bin/bash
# Builds build/Deskmix.app. Usage: ./build.sh [--install]
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Deskmix"
APP="build/${APP_NAME}.app"

if [[ "$(uname -m)" != "arm64" ]]; then
    echo "Warning: DDC control only works on Apple Silicon." >&2
fi

echo "==> Compiling (release)…"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

echo "==> Assembling ${APP}…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# A stable identity keeps macOS permissions (Accessibility, audio capture) across rebuilds.
IDENTITY="${SIGN_IDENTITY:-MacAudioController Dev}"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    echo "==> Signing with certificate \"${IDENTITY}\"…"
    codesign --force --sign "$IDENTITY" "$APP"
else
    echo "==> Ad-hoc signing…"
    echo "    Warning: macOS will forget permissions after every rebuild (keys will stop working)."
    echo "    Run scripts/create-signing-cert.sh once to avoid this."
    codesign --force --sign - "$APP"
fi

echo "Done: $APP"

if [[ "${1:-}" == "--install" ]]; then
    echo "==> Installing to /Applications…"
    pkill -x "$APP_NAME" 2>/dev/null || true
    # Remove the build installed under the app's previous name, if any.
    pkill -x MacAudioController 2>/dev/null || true
    rm -rf "/Applications/MacAudioController.app"
    rm -rf "/Applications/${APP_NAME}.app"
    cp -R "$APP" /Applications/
    open "/Applications/${APP_NAME}.app"
    echo "Launched. If keys do not work, run:"
    echo "    tccutil reset Accessibility pl.patryk.MacAudioController"
    echo "and grant the Accessibility permission again."
fi
