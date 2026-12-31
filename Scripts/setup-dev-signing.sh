#!/usr/bin/env bash
# Creates a stable local code-signing identity in the login keychain for
# development builds. TCC (Accessibility / System Audio Recording) binds
# permissions to the code signature; ad-hoc signatures change their cdhash on
# every rebuild, which produces stale permission entries. A stable local
# certificate keeps the designated requirement stable across rebuilds.
set -euo pipefail

IDENTITY_NAME="${TONETAP_DEV_SIGN_IDENTITY:-ToneTap Local Dev}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"$IDENTITY_NAME\""; then
  echo "Development signing identity '$IDENTITY_NAME' already exists."
  exit 0
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$TMP_DIR/key.pem" \
  -out "$TMP_DIR/cert.pem" \
  -days 3650 \
  -subj "/CN=$IDENTITY_NAME" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" \
  -addext "basicConstraints=critical,CA:FALSE" >/dev/null 2>&1

P12_PASSWORD="$(openssl rand -hex 16)"
openssl pkcs12 -export \
  -inkey "$TMP_DIR/key.pem" \
  -in "$TMP_DIR/cert.pem" \
  -out "$TMP_DIR/identity.p12" \
  -name "$IDENTITY_NAME" \
  -passout "pass:$P12_PASSWORD" >/dev/null 2>&1

security import "$TMP_DIR/identity.p12" \
  -k "$KEYCHAIN" \
  -P "$P12_PASSWORD" \
  -T /usr/bin/codesign \
  -T /usr/bin/security >/dev/null

security add-trusted-cert -r trustRoot -k "$KEYCHAIN" "$TMP_DIR/cert.pem"

echo "Created local development signing identity '$IDENTITY_NAME' in login keychain."
echo "Rebuild with ./build-app.sh; TCC permissions now survive future rebuilds."
