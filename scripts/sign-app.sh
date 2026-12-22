#!/usr/bin/env bash
set -euo pipefail

# Signs a local TesserGrid.app bundle using your persistent Code Signing
# certificate so macOS preserves Accessibility permissions across rebuilds.

APP_PATH="${1:-/Applications/TesserGrid.app}"
SIGN_IDENTITY="${CODESIGN_IDENTITY:-TesserGrid Signing}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ENTITLEMENTS="${SCRIPT_DIR}/../App/Resources/TesserGrid.entitlements"

if [ ! -d "$APP_PATH" ]; then
  echo "Error: App bundle not found at: $APP_PATH" >&2
  echo "Usage: $0 [/path/to/TesserGrid.app]" >&2
  exit 1
fi

TIMESTAMP_FLAG="--timestamp=none"
case "$SIGN_IDENTITY" in
  "Developer ID Application:"*)
    TIMESTAMP_FLAG="--timestamp"
    ;;
esac

codesign \
  --force \
  --deep \
  --options runtime \
  "$TIMESTAMP_FLAG" \
  --entitlements "$ENTITLEMENTS" \
  --sign "$SIGN_IDENTITY" \
  "$APP_PATH"

codesign --verify --deep --strict --verbose=2 "$APP_PATH"
codesign -dr - "$APP_PATH"
