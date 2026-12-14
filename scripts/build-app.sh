#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
APP="$ROOT/dist/Xshot.app"
SIGN_IDENTITY="${XSHOT_SIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]]; then
    SIGN_IDENTITIES="$(security find-identity -v -p codesigning | awk '/"xShot Dev"$/ { print $2 }')"
    if [[ "$(printf '%s\n' "$SIGN_IDENTITIES" | sed '/^$/d' | wc -l | tr -d ' ')" -gt 1 ]]; then
        echo "Found multiple xShot Dev signing identities. Set XSHOT_SIGN_IDENTITY to the desired certificate fingerprint." >&2
        exit 1
    fi
    SIGN_IDENTITY="${SIGN_IDENTITIES:--}"
fi
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "Warning: ad-hoc signing changes the app identity on each build and can reset screen recording authorization." >&2
    echo "Set XSHOT_SIGN_IDENTITY to a stable code-signing identity to avoid this." >&2
fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Xshot" "$APP/Contents/MacOS/Xshot"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/Xshot.icns" "$APP/Contents/Resources/Xshot.icns"
codesign --force --sign "$SIGN_IDENTITY" "$APP"
echo "Built: $APP"
