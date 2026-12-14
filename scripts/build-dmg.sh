#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

ARCH="${XSHOT_ARCH:-x86_64}"
case "$ARCH" in
    x86_64) SUFFIX="Intel" ;;
    arm64) SUFFIX="AppleSilicon" ;;
    *) echo "Unsupported XSHOT_ARCH: $ARCH (use x86_64 or arm64)" >&2; exit 1 ;;
esac
SCRATCH="$ROOT/.build-$ARCH"
OUT_DIR="$ROOT/release"
APP="$OUT_DIR/Xshot-$SUFFIX.app"
STAGING="$OUT_DIR/dmg-staging-$SUFFIX"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Resources/Info.plist")"
DMG="$OUT_DIR/Xshot-$VERSION-$SUFFIX.dmg"

swift build -c release --arch "$ARCH" --scratch-path "$SCRATCH"
BIN_DIR="$(swift build -c release --arch "$ARCH" --scratch-path "$SCRATCH" --show-bin-path)"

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

rm -rf "$APP" "$STAGING" "$DMG"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$STAGING"
cp "$BIN_DIR/Xshot" "$APP/Contents/MacOS/Xshot"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/Xshot.icns" "$APP/Contents/Resources/Xshot.icns"
codesign --force --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --strict --deep "$APP"

cp -R "$APP" "$STAGING/Xshot.app"
ln -s /Applications "$STAGING/Applications"
cp "$ROOT/Resources/首次使用说明.txt" "$STAGING/首次使用说明.txt"

if [[ "$SIGN_IDENTITY" != "-" ]]; then
    mkdir -p "$STAGING/可选-签名证书"
    if security find-certificate -c "xShot Dev" -p 2>/dev/null | openssl x509 -outform der -out "$STAGING/可选-签名证书/xShot Dev.cer" 2>/dev/null; then
        :
    else
        rmdir "$STAGING/可选-签名证书" 2>/dev/null || true
    fi
fi

hdiutil create -volname "Xshot $VERSION" -srcfolder "$STAGING" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGING"
echo "Built: $DMG"
