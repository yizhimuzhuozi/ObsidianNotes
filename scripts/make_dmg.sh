#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="ObsidianNotes"
APP_BUNDLE="${1:-$ROOT_DIR/$APP_NAME.app}"
VERSION="${2:-0.6.5}"
OUT_DMG="${3:-$ROOT_DIR/Release/${APP_NAME}-v${VERSION}-macOS-Universal.dmg}"
VOL_NAME="Obsidian Notes"

if [ ! -d "$APP_BUNDLE" ]; then
  echo "❌ 找不到应用包: $APP_BUNDLE"
  exit 1
fi

mkdir -p "$(dirname "$OUT_DMG")"
TMP_DIR="$(mktemp -d)"
STAGE_DIR="$TMP_DIR/stage"
RW_DMG="$TMP_DIR/temp_rw.dmg"
BG_PNG="$TMP_DIR/bg.png"

cleanup() {
  if [ -d "/Volumes/$VOL_NAME" ]; then
    hdiutil detach "/Volumes/$VOL_NAME" -quiet -force 2>/dev/null || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

echo "1/4 生成 Retina 拖拽安装背景图..."
cat > "$TMP_DIR/make_bg.swift" << 'SWIFT'
import AppKit
import Foundation

let outPath = CommandLine.arguments[1]
let ptW: CGFloat = 600
let ptH: CGFloat = 380
let scale: CGFloat = 2
let pxW = Int(ptW * scale)
let pxH = Int(ptH * scale)

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: pxW,
    pixelsHigh: pxH,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else { exit(1) }

rep.size = NSSize(width: ptW, height: ptH)

NSGraphicsContext.saveGraphicsState()
guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { exit(1) }
NSGraphicsContext.current = ctx
let cg = ctx.cgContext

// 1. 柔和浅灰白渐变背景
let bgRect = NSRect(x: 0, y: 0, width: ptW, height: ptH)
let gradient = NSGradient(
    starting: NSColor(calibratedRed: 0.978, green: 0.980, blue: 0.988, alpha: 1.0),
    ending: NSColor(calibratedRed: 0.938, green: 0.943, blue: 0.958, alpha: 1.0)
)!
gradient.draw(in: bgRect, angle: -90)

// 2. 顶部极简标题与副标题（AppKit 坐标系原点在左下角）
let titleStyle = NSMutableParagraphStyle()
titleStyle.alignment = .center
let titleAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 19, weight: .semibold),
    .foregroundColor: NSColor(calibratedRed: 0.11, green: 0.11, blue: 0.13, alpha: 0.92),
    .paragraphStyle: titleStyle
]
NSAttributedString(string: "Obsidian Notes", attributes: titleAttrs)
    .draw(in: NSRect(x: 0, y: ptH - 64, width: ptW, height: 28))

let subAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 12.5, weight: .regular),
    .foregroundColor: NSColor(calibratedRed: 0.35, green: 0.36, blue: 0.40, alpha: 0.85),
    .paragraphStyle: titleStyle
]
NSAttributedString(string: "将应用拖入右侧「应用程序」即可安装  ·  Drag to Applications", attributes: subAttrs)
    .draw(in: NSRect(x: 0, y: ptH - 88, width: ptW, height: 20))

// 3. 左右两个柔和卡片底座（对应 Finder 坐标 y=195 -> AppKit y = 380 - 195 = 185）
func drawSlot(centerX: CGFloat, centerY: CGFloat, dashed: Bool) {
    let w: CGFloat = 148
    let h: CGFloat = 152
    let rect = NSRect(x: centerX - w / 2, y: centerY - h / 2, width: w, height: h)
    let path = NSBezierPath(roundedRect: rect, xRadius: 24, yRadius: 24)
    NSColor(calibratedWhite: 1.0, alpha: 0.68).setFill()
    path.fill()
    if dashed {
        NSColor(calibratedRed: 0.08, green: 0.46, blue: 0.95, alpha: 0.28).setStroke()
        path.lineWidth = 1.4
        path.setLineDash([5, 4], count: 2, phase: 0)
    } else {
        NSColor(calibratedWhite: 0.0, alpha: 0.07).setStroke()
        path.lineWidth = 1.0
    }
    path.stroke()
}

let iconCenterY: CGFloat = 178
drawSlot(centerX: 165, centerY: iconCenterY, dashed: false)
drawSlot(centerX: 435, centerY: iconCenterY, dashed: true)

// 4. 中间优雅的现代向右指引箭头
let arrowY = iconCenterY + 6
let arrowPath = NSBezierPath()
arrowPath.move(to: NSPoint(x: 274, y: arrowY))
arrowPath.line(to: NSPoint(x: 324, y: arrowY))
arrowPath.move(to: NSPoint(x: 311, y: arrowY + 12))
arrowPath.line(to: NSPoint(x: 325, y: arrowY))
arrowPath.line(to: NSPoint(x: 311, y: arrowY - 12))
arrowPath.lineWidth = 2.6
arrowPath.lineCapStyle = .round
arrowPath.lineJoinStyle = .round
NSColor(calibratedRed: 0.09, green: 0.47, blue: 0.96, alpha: 0.80).setStroke()
arrowPath.stroke()

// 底部柔和提示
let footAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 10.5, weight: .regular),
    .foregroundColor: NSColor(calibratedRed: 0.45, green: 0.46, blue: 0.50, alpha: 0.72),
    .paragraphStyle: titleStyle
]
NSAttributedString(string: "macOS 14.0+ · Apple Silicon & Intel Universal", attributes: footAttrs)
    .draw(in: NSRect(x: 0, y: 20, width: ptW, height: 16))

cg.flush()
NSGraphicsContext.restoreGraphicsState()

guard let pngData = rep.representation(using: .png, properties: [:]) else { exit(1) }
try pngData.write(to: URL(fileURLWithPath: outPath))
SWIFT
swift "$TMP_DIR/make_bg.swift" "$BG_PNG"

echo "2/4 准备镜像内容..."
mkdir -p "$STAGE_DIR/.background"
cp -R "$APP_BUNDLE" "$STAGE_DIR/$APP_NAME.app"
ln -s /Applications "$STAGE_DIR/Applications"
cp "$BG_PNG" "$STAGE_DIR/.background/bg.png"

if [ -f "$APP_BUNDLE/Contents/Resources/AppIcon.icns" ]; then
  cp "$APP_BUNDLE/Contents/Resources/AppIcon.icns" "$STAGE_DIR/.VolumeIcon.icns"
fi

# 卸载可能残留的同名卷
if [ -d "/Volumes/$VOL_NAME" ]; then
  hdiutil detach "/Volumes/$VOL_NAME" -quiet -force 2>/dev/null || true
fi

echo "3/4 创建临时可读写镜像并配置 Finder 拖拽视图..."
hdiutil create \
  -srcfolder "$STAGE_DIR" \
  -volname "$VOL_NAME" \
  -fs HFS+ \
  -fsargs "-c c=64,a=16,e=16" \
  -format UDRW \
  -size 40m \
  "$RW_DMG" -quiet

MOUNT_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
DEV_NODE="$(echo "$MOUNT_OUT" | awk '/^\/dev\// {print $1; exit}')"
MOUNT_POINT="/Volumes/$VOL_NAME"

# 设置卷自定义图标标记（可选）
if command -v SetFile >/dev/null 2>&1 && [ -f "$MOUNT_POINT/.VolumeIcon.icns" ]; then
  SetFile -c icnC "$MOUNT_POINT/.VolumeIcon.icns" 2>/dev/null || true
  SetFile -a C "$MOUNT_POINT" 2>/dev/null || true
fi

sleep 1

# 使用 Finder AppleScript 配置精美的拖拽安装窗口布局
osascript << APPLESCRIPT
tell application "Finder"
  tell disk "$VOL_NAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {240, 180, 840, 560}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 96
    set text size of viewOptions to 13
    set background picture of viewOptions to file ".background:bg.png"
    set position of item "$APP_NAME.app" of container window to {165, 198}
    set position of item "Applications" of container window to {435, 198}
    close
    open
    update without registering applications
    delay 1.5
    close
  end tell
end tell
APPLESCRIPT

sync
sleep 1
hdiutil detach "$DEV_NODE" -quiet || hdiutil detach "$MOUNT_POINT" -quiet -force

echo "4/4 压缩生成最终只读 DMG..."
rm -f "$OUT_DMG"
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$OUT_DMG" -quiet

echo "✅ DMG 制作完成: $OUT_DMG"
ls -lh "$OUT_DMG"
