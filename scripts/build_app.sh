#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="ObsidianNotes"
APP_BUNDLE="$ROOT_DIR/$APP_NAME.app"
UNIVERSAL=false

for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=true ;;
  esac
done

if [ -d "$ROOT_DIR/editor/node_modules" ] && command -v node >/dev/null 2>&1; then
  echo "1/4 构建离线编辑器..."
  (cd "$ROOT_DIR/editor" && node build.mjs)
else
  echo "1/4 使用仓库内置的预构建编辑器（如需修改前端代码，请先在 editor/ 运行 npm install）..."
fi

echo "2/4 生成应用图标..."
ICON_TMP="$(mktemp -d)"
swift "$ROOT_DIR/scripts/make_icon.swift" "$ICON_TMP"
iconutil -c icns "$ICON_TMP/AppIcon.iconset" -o "$ICON_TMP/AppIcon.icns"

cd "$ROOT_DIR"
if [ "$UNIVERSAL" = true ]; then
  echo "3/4 编译原生 Swift 应用 (Universal: Apple Silicon + Intel, macOS 14+)..."
  swift build -c release --arch arm64 --arch x86_64
  BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
else
  echo "3/4 编译原生 Swift 应用 (Release)..."
  swift build -c release
  BIN_DIR="$(swift build -c release --show-bin-path)"
fi

EXECUTABLE="$BIN_DIR/$APP_NAME"
RESOURCE_BUNDLE="$BIN_DIR/${APP_NAME}_${APP_NAME}.bundle"

echo "4/4 组装 $APP_NAME.app..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$ICON_TMP/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
rm -rf "$ICON_TMP"

if [ -d "$RESOURCE_BUNDLE" ]; then
  cp -R "$RESOURCE_BUNDLE" "$APP_BUNDLE/Contents/Resources/"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>ObsidianNotes</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.local.ObsidianNotes</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Obsidian Notes</string>
  <key>CFBundleDisplayName</key>
  <string>Obsidian Notes</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.6.5</string>
  <key>CFBundleVersion</key>
  <string>2</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP_BUNDLE" 2>/dev/null || true
echo "✅ 构建完成: $APP_BUNDLE"

# 若本机已在 /Applications 安装，自动同步最新包避免旧版双开冲突
if [ -d "/Applications/$APP_NAME.app" ]; then
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP_BUNDLE" "/Applications/$APP_NAME.app"
  echo "✅ 已同步更新: /Applications/$APP_NAME.app"
fi
