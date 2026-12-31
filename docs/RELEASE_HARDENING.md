# Release Signing, Notarization & Entitlements (F4 follow-through)

Local development uses `build-app.sh` with the hardened runtime. For stable
local TCC permissions across rebuilds, create the local development signing
identity once:

```bash
./Scripts/setup-dev-signing.sh   # creates user-trusted "ToneTap Local Dev" cert in login keychain
./build-app.sh                   # auto-detects and signs with the local identity
codesign -dv --verbose=4 build/ToneTap.app
codesign -d -r- build/ToneTap.app  # designated requirement binds identifier + certificate leaf
```

`build-app.sh` falls back to ad-hoc signing when no local identity exists (or
when `TONETAP_SIGN_IDENTITY` selects another identity). Ad-hoc builds still opt
into the hardened runtime and deliberately do **not** add
`disable-library-validation` or other weakening exceptions. Rebuilding an ad-hoc
bundle changes its cdhash identity, so macOS TCC permissions become stale; the
local development certificate keeps the designated requirement stable so
Accessibility/System Audio Recording grants survive rebuilds. If an old ad-hoc
grant is stale, reset it once with `tccutil reset Accessibility
com.tonetap.macos` (and `AudioCapture`/`ListenEvent` as applicable) and grant
again using the stably signed build.

## Entitlements audit

Current bundle (`Packaging/Info.plist`, no `.entitlements` file) uses:

- `LSUIElement`: menu-bar-only app, no Dock icon.
- `NSAudioCaptureUsageDescription`: required TCC explanation for System Audio
  Recording used by CoreAudio Process Taps.
- Accessibility: requested at runtime via `AXIsProcessTrustedWithOptions` for
  media-key interception and Control Center menu-bar anchor lookup; no
  entitlement is needed for that TCC permission.

No sandbox, network, camera/microphone capture, Apple Events, file-access, or
`com.apple.security.cs.disable-library-validation` entitlement is present or
needed. Keep the entitlement set empty/minimal for distribution unless a future
feature adds a concrete requirement; audit again at that time.

## Developer ID distribution

Prerequisites (one-time, outside the repo):

1. Apple Developer Program membership and a **Developer ID Application**
   certificate installed in the login Keychain.
2. A local notarytool keychain profile (credentials stay in Keychain; never in
   this repository or scripts):

   ```bash
   xcrun notarytool store-credentials "tonetap-notary" \
     --apple-id "you@example.com" \
     --team-id "TEAMID" \
     --password "app-specific-password"
   ```

Build and notarize from a clean checkout at a recorded commit:

```bash
# 1. Record toolchain/provenance for the release notes.
git rev-parse HEAD
swift --version
xcode-select -p

# 2. Clean release build and bundle assembly (no signing yet).
rm -rf .build build
swift build -c release --product ToneTap
APP=build/ToneTap.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/ToneTap "$APP/Contents/MacOS/ToneTap"
cp Packaging/Info.plist "$APP/Contents/Info.plist"
chmod +x "$APP/Contents/MacOS/ToneTap"

# 3. Sign with hardened runtime + secure timestamp (no --deep for signing;
#    this app has a single executable and no nested frameworks/helpers).
IDENTITY="Developer ID Application: Your Name (TEAMID)"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -dv --verbose=4 "$APP"   # expect runtime flag, not adhoc

# 4. Notarize a zip of the signed app, then staple the ticket.
ditto -c -k --keepParent "$APP" build/ToneTap.zip
xcrun notarytool submit build/ToneTap.zip \
  --keychain-profile "tonetap-notary" --wait
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"

# 5. Final Gatekeeper assessment and distributable archive.
spctl --assess --type execute --verbose=4 "$APP"
ditto -c -k --keepParent "$APP" "build/ToneTap-$(git rev-parse --short HEAD).zip"
```

Notes:

- Submit the zip for notarization, staple the `.app` **before** creating the
  final distributable zip so Gatekeeper validates offline.
- Do not embed credentials, API keys, or notarytool passwords in scripts,
  build logs, or the repository. Use Keychain profiles or CI-managed secrets.
- Reproducibility is documented by recording commit/toolchain/command steps;
  macOS code signing timestamps and Swift build artifacts are not promised to be
  bit-for-bit identical. Re-run `codesign --verify --deep --strict`,
  `stapler validate`, and `spctl --assess` on the final archive.
- Local development uses the stable `ToneTap Local Dev` identity when created
  via `./Scripts/setup-dev-signing.sh`; ad-hoc remains the fallback (and can be
  forced with `TONETAP_SIGN_IDENTITY=- ./build-app.sh`) for public release
  artifacts until a Developer ID certificate is available.
