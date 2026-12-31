#!/usr/bin/env bash
# Builds ToneTap in release mode and packages it as a signed macOS .app bundle.
# Usage: ./build-app.sh  ->  build/ToneTap.app
set -euo pipefail
cd "$(dirname "$0")"

echo "Building ToneTap (release)..."
swift build -c release

APP_DIR="build/ToneTap.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp ".build/release/ToneTap" "$APP_DIR/Contents/MacOS/ToneTap"
cp "Packaging/Info.plist" "$APP_DIR/Contents/Info.plist"
chmod +x "$APP_DIR/Contents/MacOS/ToneTap"

echo "Ad-hoc signing $APP_DIR with hardened runtime..."
# ToneTap holds System Audio Recording and Accessibility permissions; enabling
# the hardened runtime prevents DYLD_INSERT_LIBRARIES injection from inheriting
# those grants. Do not add disable-library-validation unless a real dependency
# requires it.
codesign --force --options runtime --sign - --timestamp=none "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

echo "Done! Launch with: open $APP_DIR"
echo "Note: Grant System Audio Recording permission when prompted."
