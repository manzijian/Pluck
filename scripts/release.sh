#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <tag>   e.g. $0 v1.0.1"
  exit 1
fi

TAG="$1"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="$ROOT_DIR/build/dist"

cd "$ROOT_DIR"

swift test
"$ROOT_DIR/scripts/build_app.sh"

rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR"

ZIP_PATH="$DIST_DIR/Pluck-${TAG}-macOS.zip"
DMG_PATH="$DIST_DIR/Pluck-${TAG}-macOS.dmg"

ditto -c -k --sequesterRsrc --keepParent "$ROOT_DIR/build/Pluck.app" "$ZIP_PATH"
hdiutil create -volname "Pluck" -srcfolder "$ROOT_DIR/build/Pluck.app" -ov -format UDZO "$DMG_PATH"

git tag -f "$TAG"
git push origin HEAD
git push -f origin "$TAG"

gh release create "$TAG" "$ZIP_PATH" "$DMG_PATH" \
  --title "Pluck $TAG" \
  --generate-notes
