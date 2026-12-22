#!/usr/bin/env bash
set -euo pipefail

# Generates a 10-year self-signed Code Signing certificate for TesserGrid so
# macOS TCC (Accessibility permissions) recognizes updates as the same app
# across releases (anchored by `identifier + certificate leaf hash`).
#
# The certificate and encrypted .p12 are stored outside this git repository
# in ~/.tessergrid-signing/ (mode 700/600) and NEVER committed to git.

CERT_NAME="${1:-TesserGrid Signing}"
REPO="${TESSERGRID_GITHUB_REPO:-TesserGrid/tessergrid-macos}"
OUT_DIR="${HOME}/.tessergrid-signing"
P12_PATH="${OUT_DIR}/TesserGrid-Signing.p12"

mkdir -p "$OUT_DIR"
chmod 700 "$OUT_DIR"

if [ -f "$P12_PATH" ]; then
  echo "A signing certificate already exists at: $P12_PATH"
  echo "Reusing the same certificate is required so macOS keeps Accessibility permissions across updates."
  echo "Delete or move $P12_PATH manually if you truly want to generate a new identity."
  exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "${TMP_DIR}/codesign.cnf" <<EOF
[req]
distinguished_name = dn
prompt = no
x509_extensions = codesign_ext

[dn]
CN = ${CERT_NAME}

[codesign_ext]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

# Generate a strong random password for the .p12 archive (or allow override via env).
# Avoid streaming /dev/urandom into `head` under `set -o pipefail` (SIGPIPE causes silent exit).
P12_PASSWORD="${P12_PASSWORD:-$(/usr/bin/openssl rand -hex 16)}"

# Use macOS built-in LibreSSL (/usr/bin/openssl) so `security import` always reads the PKCS#12 cleanly.
/usr/bin/openssl req -x509 \
  -newkey rsa:2048 \
  -nodes \
  -keyout "${TMP_DIR}/key.pem" \
  -out "${TMP_DIR}/cert.pem" \
  -days 3650 \
  -config "${TMP_DIR}/codesign.cnf" 2>/dev/null

/usr/bin/openssl pkcs12 -export \
  -inkey "${TMP_DIR}/key.pem" \
  -in "${TMP_DIR}/cert.pem" \
  -out "$P12_PATH" \
  -passout "pass:${P12_PASSWORD}"

chmod 600 "$P12_PATH"

FINGERPRINT="$(/usr/bin/openssl x509 -in "${TMP_DIR}/cert.pem" -noout -fingerprint -sha1 | cut -d= -f2)"

echo ""
echo "Created 10-year Code Signing certificate:"
echo "  Identity:    ${CERT_NAME}"
echo "  SHA-1:       ${FINGERPRINT}"
echo "  Saved .p12:  ${P12_PATH}"
echo "  Password:    ${P12_PASSWORD}"
echo ""
echo "IMPORTANT: Back up ${P12_PATH} and the password above in your password manager!"
echo ""

# Import into local login keychain so local builds can sign with the same identity.
read -r -p "Import certificate into your local macOS login keychain? [Y/n] " IMPORT_ANS
if [[ -z "$IMPORT_ANS" || "$IMPORT_ANS" =~ ^[Yy]$ ]]; then
  security import "$P12_PATH" \
    -k "${HOME}/Library/Keychains/login.keychain-db" \
    -P "$P12_PASSWORD" \
    -T /usr/bin/codesign
  echo "Imported into login keychain. You can now run: ./scripts/sign-app.sh /Applications/TesserGrid.app"
fi

echo ""
if command -v gh >/dev/null 2>&1; then
  read -r -p "Upload signing secrets to GitHub repo ${REPO} now via gh CLI? [Y/n] " GH_ANS
  if [[ -z "$GH_ANS" || "$GH_ANS" =~ ^[Yy]$ ]]; then
    base64 -i "$P12_PATH" | tr -d '\n' | gh secret set CODESIGN_CERT_P12_BASE64 -R "$REPO"
    printf '%s' "$P12_PASSWORD" | gh secret set CODESIGN_CERT_PASSWORD -R "$REPO"
    printf '%s' "$CERT_NAME" | gh secret set CODESIGN_IDENTITY -R "$REPO"
    echo "Uploaded CODESIGN_CERT_P12_BASE64, CODESIGN_CERT_PASSWORD, and CODESIGN_IDENTITY to ${REPO}."
    echo "All future tag releases (v*) will automatically sign with '${CERT_NAME}'!"
  else
    echo "Skipped GitHub secret upload. To upload later, run:"
    echo "  base64 -i '${P12_PATH}' | tr -d '\n' | gh secret set CODESIGN_CERT_P12_BASE64 -R '${REPO}'"
    echo "  gh secret set CODESIGN_CERT_PASSWORD -R '${REPO}'"
    echo "  printf '%s' '${CERT_NAME}' | gh secret set CODESIGN_IDENTITY -R '${REPO}'"
  fi
else
  echo "Install GitHub CLI (gh) or add these 3 secrets manually in GitHub Settings → Secrets → Actions:"
  echo "  - CODESIGN_CERT_P12_BASE64  (base64 -i '${P12_PATH}' | tr -d '\n')"
  echo "  - CODESIGN_CERT_PASSWORD"
  echo "  - CODESIGN_IDENTITY         (${CERT_NAME})"
fi
