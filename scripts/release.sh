#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <tag> [notes-file]   e.g. $0 v1.0.3"
  exit 1
fi

TAG="$1"
NOTES_ARG="${2:-}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="$ROOT_DIR/build/dist"
TEMPLATE_FILE="$ROOT_DIR/docs/release-notes-template.md"

cd "$ROOT_DIR"

swift test
"$ROOT_DIR/scripts/build_app.sh"

rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR"

ZIP_PATH="$DIST_DIR/Pluck-${TAG}-macOS.zip"
DMG_PATH="$DIST_DIR/Pluck-${TAG}-macOS.dmg"

ditto -c -k --sequesterRsrc --keepParent "$ROOT_DIR/build/Pluck.app" "$ZIP_PATH"
hdiutil create -volname "Pluck" -srcfolder "$ROOT_DIR/build/Pluck.app" -ov -format UDZO "$DMG_PATH"

NOTES_FILE="$DIST_DIR/release-notes-${TAG}.md"
if [[ -n "$NOTES_ARG" ]]; then
  cp "$NOTES_ARG" "$NOTES_FILE"
else
  PREV_TAG="$(git describe --tags --abbrev=0 --exclude="$TAG" 2>/dev/null || true)"
  COMMIT_LIST=""
  if [[ -n "$PREV_TAG" ]]; then
    COMMIT_LIST="$(git log "${PREV_TAG}..HEAD" --pretty=format:'- %s' || true)"
  else
    COMMIT_LIST="$(git log -n 10 --pretty=format:'- %s' || true)"
  fi

  cat > "$NOTES_FILE" <<EOF
### 新增
${COMMIT_LIST:-- 暂无}

### 修复
- （按需补充修复说明）

### 已知问题
- 开源版本采用本地 Ad-hoc 签名，首次从网页下载安装请使用 \`brew install --cask --no-quarantine manzijian/pluck/pluck\` 或执行 \`xattr -cr /Applications/Pluck.app\`。
EOF

  echo "Generated release notes draft at: $NOTES_FILE"
  if [[ -t 0 && -n "${EDITOR:-}" ]]; then
    "$EDITOR" "$NOTES_FILE"
  elif [[ -t 0 ]]; then
    read -r -p "Review/edit $NOTES_FILE then press Enter to publish (Ctrl+C to abort)..." _
  fi
fi

git tag -f "$TAG"
git push origin HEAD
git push -f origin "$TAG"

gh release create "$TAG" "$ZIP_PATH" "$DMG_PATH" \
  --title "Pluck $TAG" \
  --notes-file "$NOTES_FILE"

ZIP_SHA="$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
echo ""
echo "Published $TAG successfully."
echo "Zip SHA256 for homebrew-pluck Cask: $ZIP_SHA"
