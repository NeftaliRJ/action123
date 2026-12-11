#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Action123"
APP_BUNDLE="$ROOT_DIR/build/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"

if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--open" ) ]]; then
    echo "Usage: $0 [--open]" >&2
    exit 2
fi

echo "Packaging app icon..."
ICON_PNG="$ROOT_DIR/Assets/AppIcon.png"
ICONSET_DIR="$ROOT_DIR/build/AppIcon.iconset"


rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"
sips -z 16 16     "$ICON_PNG" --out "$ICONSET_DIR/icon_16x16.png" >/dev/null
sips -z 32 32     "$ICON_PNG" --out "$ICONSET_DIR/icon_16x16@2x.png" >/dev/null
sips -z 32 32     "$ICON_PNG" --out "$ICONSET_DIR/icon_32x32.png" >/dev/null
sips -z 64 64     "$ICON_PNG" --out "$ICONSET_DIR/icon_32x32@2x.png" >/dev/null
sips -z 128 128   "$ICON_PNG" --out "$ICONSET_DIR/icon_128x128.png" >/dev/null
sips -z 256 256   "$ICON_PNG" --out "$ICONSET_DIR/icon_128x128@2x.png" >/dev/null
sips -z 256 256   "$ICON_PNG" --out "$ICONSET_DIR/icon_256x256.png" >/dev/null
sips -z 512 512   "$ICON_PNG" --out "$ICONSET_DIR/icon_256x256@2x.png" >/dev/null
sips -z 512 512   "$ICON_PNG" --out "$ICONSET_DIR/icon_512x512.png" >/dev/null
cp "$ICON_PNG"    "$ICONSET_DIR/icon_512x512@2x.png"

echo "Building $APP_NAME (release)..."
swift build -c release --package-path "$ROOT_DIR"

BIN_PATH="$(swift build -c release --package-path "$ROOT_DIR" --show-bin-path)/$APP_NAME"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"
iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
rm -rf "$ICONSET_DIR"

plutil -lint "$ROOT_DIR/macos/Info.plist"
cp "$ROOT_DIR/macos/Info.plist" "$CONTENTS/Info.plist"

codesign --force --sign "${ACTION123_SIGNING_IDENTITY:--}" "$APP_BUNDLE"
echo "Bundled at: $APP_BUNDLE"

codesign --verify --strict "$APP_BUNDLE"
if [[ "${1:-}" == "--open" ]]; then
    open "$APP_BUNDLE"
fi
