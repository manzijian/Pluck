#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="$ROOT_DIR/build/Pluck.app"

echo "Building release binaries..."
swift build -c release --package-path "$ROOT_DIR"

BIN_DIR="$(swift build -c release --package-path "$ROOT_DIR" --show-bin-path)"

rm -rf "$ROOT_DIR/build/ZijianPaste.app" "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BIN_DIR/Pluck" "$APP_BUNDLE/Contents/MacOS/Pluck"
cp "$BIN_DIR/pluck-mcp" "$APP_BUNDLE/Contents/MacOS/pluck-mcp"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

codesign --force --deep --sign - "$APP_BUNDLE"

echo "Built $APP_BUNDLE"
ls -lh "$APP_BUNDLE/Contents/MacOS/"
