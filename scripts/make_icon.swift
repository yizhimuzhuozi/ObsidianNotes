#!/usr/bin/env swift
import AppKit

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let iconsetPath = "\(outDir)/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: iconsetPath, withIntermediateDirectories: true)

let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

func drawIcon(pixelSize: Int) -> Data? {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixelSize, height: pixelSize)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let s = CGFloat(pixelSize)
    let pad = s * 0.09
    let rect = NSRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let radius = rect.width * 0.225

    // 柔和浅灰白渐变卡片底（呼应 Raycast Notes 质感）
    let bgPath = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    let gradient = NSGradient(
        starting: NSColor(calibratedRed: 0.985, green: 0.985, blue: 0.992, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.915, green: 0.915, blue: 0.930, alpha: 1.0)
    )
    gradient?.draw(in: bgPath, angle: -90)

    // 细腻外描边
    NSColor(calibratedWhite: 0.0, alpha: 0.08).setStroke()
    bgPath.lineWidth = max(1, s * 0.01)
    bgPath.stroke()

    // 顶部三点微缩交通灯装饰
    let dotY = rect.maxY - rect.height * 0.14
    let dotR = rect.width * 0.028
    let dotStartX = rect.minX + rect.width * 0.14
    let dotColors: [NSColor] = [
        NSColor(calibratedRed: 1.0, green: 0.37, blue: 0.34, alpha: 0.95),
        NSColor(calibratedWhite: 0.78, alpha: 0.8),
        NSColor(calibratedWhite: 0.78, alpha: 0.8)
    ]
    for (idx, color) in dotColors.enumerated() {
        let cx = dotStartX + CGFloat(idx) * (dotR * 3.1)
        let dotRect = NSRect(x: cx - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2)
        color.setFill()
        NSBezierPath(ovalIn: dotRect).fill()
    }

    // 大标题横条
    let titleRect = NSRect(
        x: rect.minX + rect.width * 0.13,
        y: rect.maxY - rect.height * 0.34,
        width: rect.width * 0.44,
        height: rect.height * 0.075
    )
    NSColor(calibratedRed: 0.12, green: 0.12, blue: 0.14, alpha: 1.0).setFill()
    NSBezierPath(roundedRect: titleRect, xRadius: titleRect.height * 0.45, yRadius: titleRect.height * 0.45).fill()

    // 三行待办复选框 + 文本条（第一行已完成紫色对勾呼应 Obsidian）
    let rowYs: [CGFloat] = [0.51, 0.66, 0.81]
    let lineWidths: [CGFloat] = [0.56, 0.50, 0.36]
    let boxSize = rect.width * 0.095
    let boxX = rect.minX + rect.width * 0.13

    for i in 0..<3 {
        let rowCenterY = rect.maxY - rect.height * rowYs[i]
        let boxRect = NSRect(x: boxX, y: rowCenterY - boxSize / 2, width: boxSize, height: boxSize)
        let boxPath = NSBezierPath(roundedRect: boxRect, xRadius: boxSize * 0.28, yRadius: boxSize * 0.28)

        if i == 0 {
            NSColor(calibratedRed: 0.48, green: 0.34, blue: 0.92, alpha: 1.0).setFill()
            boxPath.fill()
            // 白色小对勾
            let check = NSBezierPath()
            check.move(to: NSPoint(x: boxRect.minX + boxSize * 0.24, y: boxRect.midY - boxSize * 0.02))
            check.line(to: NSPoint(x: boxRect.minX + boxSize * 0.44, y: boxRect.minY + boxSize * 0.28))
            check.line(to: NSPoint(x: boxRect.maxX - boxSize * 0.22, y: boxRect.maxY - boxSize * 0.26))
            NSColor.white.setStroke()
            check.lineWidth = max(1, boxSize * 0.15)
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            check.stroke()
        } else {
            NSColor(calibratedWhite: 0.0, alpha: 0.24).setStroke()
            boxPath.lineWidth = max(1, boxSize * 0.13)
            boxPath.stroke()
        }

        let barRect = NSRect(
            x: boxRect.maxX + rect.width * 0.055,
            y: rowCenterY - rect.height * 0.025,
            width: rect.width * lineWidths[i],
            height: rect.height * 0.05
        )
        NSColor(calibratedWhite: i == 0 ? 0.65 : 0.36, alpha: 1.0).setFill()
        NSBezierPath(roundedRect: barRect, xRadius: barRect.height * 0.5, yRadius: barRect.height * 0.5).fill()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

for (size, filename) in sizes {
    if let data = drawIcon(pixelSize: size) {
        try? data.write(to: URL(fileURLWithPath: "\(iconsetPath)/\(filename)"))
    }
}
