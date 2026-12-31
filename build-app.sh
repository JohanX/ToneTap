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

# Prefer a stable local development certificate so TCC permissions
# (Accessibility / System Audio Recording) survive rebuilds. Ad-hoc signatures
# change their cdhash each build and leave stale TCC grants. Set
# TONETAP_SIGN_IDENTITY to override; otherwise fall back to ad-hoc when no local
# identity has been created via Scripts/setup-dev-signing.sh.
SIGN_IDENTITY="${TONETAP_SIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]] && security find-identity -v -p codesigning 2>/dev/null | grep -Fq '"ToneTap Local Dev"'; then
  SIGN_IDENTITY="ToneTap Local Dev"
fi

if [[ -n "$SIGN_IDENTITY" ]]; then
  echo "Signing $APP_DIR with hardened runtime using '$SIGN_IDENTITY'..."
else
  echo "Ad-hoc signing $APP_DIR with hardened runtime..."
fi
# ToneTap holds System Audio Recording and Accessibility permissions; enabling
# the hardened runtime prevents DYLD_INSERT_LIBRARIES injection from inheriting
# those grants. Do not add disable-library-validation unless a real dependency
# requires it.
if [[ -n "$SIGN_IDENTITY" ]]; then
  codesign --force --options runtime --sign "$SIGN_IDENTITY" --timestamp=none "$APP_DIR"
else
  codesign --force --options runtime --sign - --timestamp=none "$APP_DIR"
fi
codesign --verify --deep --strict "$APP_DIR"

echo "Done! Launch with: open $APP_DIR"
echo "Note: Grant System Audio Recording permission when prompted."
