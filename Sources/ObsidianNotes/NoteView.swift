import AppKit
import Carbon
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 本地状态容器

@MainActor
final class LocalState<Value>: ObservableObject {
    @Published var value: Value
    init(_ value: Value) {
        self.value = value
    }
}

@MainActor
final class ResizeTrackingState: ObservableObject {
    var isLiveResizing: Bool = false
    var latestSize: CGSize = CGSize(width: 440, height: 640)
}

private enum ActiveOverlay: Equatable {
    case none
    case calendar
    case commands
    case notes
    case update
    case heading
    case textStyle
    case list
}

@MainActor
private final class NoteViewUIState: ObservableObject {
    @Published var showFormatBar = false
    @Published var showCharCount = false
    @Published var isStatsHovered = false
    @Published var isTitleHovered = false
    @Published var activeOverlay: ActiveOverlay = .none
    @Published var showLinkPrompt = false
    @Published var linkInputText = ""
    @Published var showRenamePrompt = false
    @Published var renameInputText = ""
    @Published var renameErrorMessage: String? = nil
    @Published var isDropTargeted = false
    @Published var isWindowHovered = false
    @Published var isFindBarVisible = false
    @Published var isReplaceExpanded = false
    @Published var findQuery = ""
    @Published var replaceText = ""
    @Published var findFocusToken = 0
    @Published var replaceFocusToken = 0

    func toggle(_ overlay: ActiveOverlay) {
        withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
            activeOverlay = (activeOverlay == overlay) ? .none : overlay
        }
    }

    func dismissOverlay() {
        if activeOverlay != .none {
            withAnimation(.easeOut(duration: 0.12)) {
                activeOverlay = .none
            }
        }
    }
}

// MARK: - 原生毛玻璃与自动聚焦搜索输入框（支持 ↑↓ 方向键 / ↩ 回车 / Esc）

private struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var cornerRadius: CGFloat = 26

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.isEmphasized = false
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        view.maskImage = Self.makeRoundedMaskImage(cornerRadius: cornerRadius)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
        nsView.layer?.cornerRadius = cornerRadius
        nsView.layer?.cornerCurve = .continuous
    }

    /// 生成 9-slice 拉伸大圆角遮罩，确保 macOS 实时毛玻璃严格沿 26pt 超椭圆大圆角裁切无方角溢出
    private static func makeRoundedMaskImage(cornerRadius: CGFloat) -> NSImage {
        let edge = cornerRadius * 2 + 2
        let size = NSSize(width: edge, height: edge)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius)
        image.resizingMode = .stretch
        return image
    }
}

/// 原生窗口拖拽区域：在无边框大圆角窗口上让顶部栏 100% 丝滑拖动移动窗口
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }

    func makeNSView(context: Context) -> DragView {
        DragView()
    }

    func updateNSView(_ nsView: DragView, context: Context) {}
}

private struct AutoFocusSearchField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    var onMoveUp: () -> Void
    var onMoveDown: () -> Void
    var onSubmit: () -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.placeholderString = placeholder
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 14.5, weight: .regular)
        field.textColor = .labelColor
        field.delegate = context.coordinator
        field.stringValue = text

        // 挂载后立刻聚焦，打开面板就能直接打字
        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
        }
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: AutoFocusSearchField

        init(parent: AutoFocusSearchField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            // 中文等输入法拼写组合态时交还给 IME，避免按回车上屏英文误触发提交
            if textView.hasMarkedText() {
                return false
            }
            if commandSelector == #selector(NSResponder.moveUp(_:)) {
                parent.onMoveUp()
                return true
            }
            if commandSelector == #selector(NSResponder.moveDown(_:)) {
                parent.onMoveDown()
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onCancel()
                return true
            }
            return false
        }
    }
}

// MARK: - 颜色与通透无白底玻璃胶囊（彻底告别牛奶白药丸感）

extension Color {
    static var raycastGlassTopTint: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedRed: 0.13, green: 0.135, blue: 0.15, alpha: 0.36)
            } else {
                return NSColor(calibratedRed: 0.98, green: 0.985, blue: 0.995, alpha: 0.38)
            }
        })
    }

    static var raycastGlassTint: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedRed: 0.10, green: 0.105, blue: 0.12, alpha: 0.28)
            } else {
                return NSColor(calibratedRed: 0.94, green: 0.95, blue: 0.965, alpha: 0.25)
            }
        })
    }

    static var raycastTopCapsuleFill: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 1.0, alpha: 0.08)
            } else {
                return NSColor(calibratedWhite: 1.0, alpha: 0.34)
            }
        })
    }

    static var raycastBottomCapsuleFill: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedRed: 0.19, green: 0.19, blue: 0.21, alpha: 0.62)
            } else {
                return NSColor(calibratedRed: 0.97, green: 0.975, blue: 0.985, alpha: 0.72)
            }
        })
    }

    static var raycastPanelFill: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedRed: 0.16, green: 0.16, blue: 0.18, alpha: 0.52)
            } else {
                // 轻薄通透磨砂白，让背后窗口内的文字与色彩像图 3 一样自然虚化透出
                return NSColor(calibratedRed: 0.975, green: 0.978, blue: 0.985, alpha: 0.56)
            }
        })
    }

    static var raycastPanelHighlightRow: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 1.0, alpha: 0.11)
            } else {
                return NSColor(calibratedWhite: 0.0, alpha: 0.075)
            }
        })
    }

    static var raycastCapsuleBorder: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 1.0, alpha: 0.16)
            } else {
                return NSColor(calibratedWhite: 0.0, alpha: 0.13)
            }
        })
    }

    static var raycastCapsuleInnerGlow: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 1.0, alpha: 0.08)
            } else {
                return NSColor(calibratedWhite: 1.0, alpha: 0.45)
            }
        })
    }

    static var raycastTitle: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 0.78, alpha: 0.82)
            } else {
                return NSColor(calibratedRed: 0.32, green: 0.32, blue: 0.35, alpha: 0.78)
            }
        })
    }

    static var raycastIcon: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 0.92, alpha: 0.94)
            } else {
                return NSColor(calibratedRed: 0.08, green: 0.08, blue: 0.09, alpha: 0.95)
            }
        })
    }

    static var raycastToolbarIcon: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 0.84, alpha: 0.76)
            } else {
                return NSColor(calibratedRed: 0.24, green: 0.24, blue: 0.27, alpha: 0.62)
            }
        })
    }

    static var raycastToolbarIconActive: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 0.98, alpha: 0.98)
            } else {
                return NSColor(calibratedRed: 0.06, green: 0.06, blue: 0.08, alpha: 0.94)
            }
        })
    }

    static var raycastKeycapFill: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 1.0, alpha: 0.09)
            } else {
                return NSColor(calibratedWhite: 0.0, alpha: 0.04)
            }
        })
    }

    static var raycastKeycapBorder: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 1.0, alpha: 0.16)
            } else {
                return NSColor(calibratedWhite: 0.0, alpha: 0.14)
            }
        })
    }

    static var raycastGlassTopHighlight: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 1.0, alpha: 0.22)
            } else {
                return NSColor(calibratedWhite: 1.0, alpha: 0.75)
            }
        })
    }

    static var raycastGlassMidHighlight: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 1.0, alpha: 0.10)
            } else {
                return NSColor(calibratedWhite: 1.0, alpha: 0.32)
            }
        })
    }

    static var raycastGlassBottomHighlight: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 1.0, alpha: 0.05)
            } else {
                return NSColor(calibratedWhite: 1.0, alpha: 0.18)
            }
        })
    }

    static var calendarSelectedCellFill: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 1.0, alpha: 0.14)
            } else {
                return NSColor(calibratedWhite: 1.0, alpha: 0.82)
            }
        })
    }

    static var calendarAddedBadgeFill: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedRed: 0.15, green: 0.25, blue: 0.42, alpha: 0.96)
            } else {
                return NSColor(calibratedRed: 0.91, green: 0.95, blue: 1.0, alpha: 1.0)
            }
        })
    }

    static var calendarAddedBadgeText: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedRed: 0.56, green: 0.78, blue: 1.0, alpha: 1.0)
            } else {
                return NSColor(calibratedRed: 0.12, green: 0.46, blue: 0.90, alpha: 1.0)
            }
        })
    }

    static var calendarDoneBadgeFill: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedRed: 0.13, green: 0.31, blue: 0.22, alpha: 0.96)
            } else {
                return NSColor(calibratedRed: 0.90, green: 0.98, blue: 0.93, alpha: 1.0)
            }
        })
    }

    static var calendarDoneBadgeText: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedRed: 0.48, green: 0.90, blue: 0.66, alpha: 1.0)
            } else {
                return NSColor(calibratedRed: 0.10, green: 0.58, blue: 0.34, alpha: 1.0)
            }
        })
    }

    static var calendarBadgeBorder: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedWhite: 1.0, alpha: 0.18)
            } else {
                return NSColor(calibratedWhite: 1.0, alpha: 0.92)
            }
        })
    }
}

/// ⌘F 悬浮搜索栏专用柔雾毛玻璃表面（窗口内真实背景虚化 + 柔和半透明遮罩，既隐约透出下方文字又保证输入绝对清晰）
private struct FindBarGlassSurface: ViewModifier {
    var cornerRadius: CGFloat = 20

    private static var fillColor: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(calibratedRed: 0.17, green: 0.175, blue: 0.19, alpha: 0.80)
            } else {
                return NSColor(calibratedRed: 0.965, green: 0.97, blue: 0.98, alpha: 0.82)
            }
        })
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(
                ZStack {
                    VisualEffectBackground(material: .popover, blendingMode: .withinWindow, cornerRadius: cornerRadius)
                    shape.fill(Self.fillColor)
                }
                .clipShape(shape)
                .overlay(
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.raycastGlassTopHighlight, Color.raycastGlassBottomHighlight],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.95
                        )
                        .padding(0.5)
                )
                .overlay(shape.strokeBorder(Color.raycastCapsuleBorder, lineWidth: 0.7))
                .shadow(color: Color.black.opacity(0.12), radius: 12, x: 0, y: 4)
                .shadow(color: Color.black.opacity(0.05), radius: 2.5, x: 0, y: 1)
            )
    }
}

/// Raycast Notes 同款液态玻璃胶囊修饰器（macOS 26+ 原生 Liquid Glass；macOS 14–15 窗口内实时毛玻璃降级）
private struct RaycastLiquidGlassCapsule: ViewModifier {
    var interactive: Bool = false

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(interactive ? .regular.interactive() : .regular, in: .capsule)
        } else {
            content
                .background(
                    ZStack {
                        VisualEffectBackground(material: .popover, blendingMode: .withinWindow, cornerRadius: 20)
                        Capsule().fill(Color.raycastBottomCapsuleFill)
                    }
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.raycastGlassTopHighlight, Color.raycastGlassBottomHighlight],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.9
                            )
                            .padding(0.5)
                    )
                    .overlay(Capsule().strokeBorder(Color.raycastCapsuleBorder, lineWidth: 0.7))
                    .shadow(color: Color.black.opacity(0.11), radius: 10, x: 0, y: 3)
                    .shadow(color: Color.black.opacity(0.05), radius: 2, x: 0, y: 1)
                )
        }
    }
}

/// Raycast Notes 同款液态玻璃圆形按钮修饰器（macOS 26+ 原生 Liquid Glass；macOS 14–15 窗口内实时毛玻璃降级）
private struct RaycastLiquidGlassCircle: ViewModifier {
    var interactive: Bool = true

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(interactive ? .regular.interactive() : .regular, in: .circle)
        } else {
            content
                .background(
                    ZStack {
                        VisualEffectBackground(material: .popover, blendingMode: .withinWindow, cornerRadius: 20)
                        Circle().fill(Color.raycastBottomCapsuleFill)
                    }
                    .clipShape(Circle())
                    .overlay(
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.raycastGlassTopHighlight, Color.raycastGlassBottomHighlight],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.9
                            )
                            .padding(0.5)
                    )
                    .overlay(Circle().strokeBorder(Color.raycastCapsuleBorder, lineWidth: 0.7))
                    .shadow(color: Color.black.opacity(0.11), radius: 10, x: 0, y: 3)
                    .shadow(color: Color.black.opacity(0.05), radius: 2, x: 0, y: 1)
                )
        }
    }
}

/// 图 3 同款大圆角高透虚化毛玻璃悬浮卡片（支持真正的窗口内实时背景虚化 + 玻璃高光内边 + 立体双层投影）
private struct FloatingGlassCard<Content: View>: View {
    var cornerRadius: CGFloat = 22
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .background(
                ZStack {
                    VisualEffectBackground(material: .popover, blendingMode: .withinWindow, cornerRadius: cornerRadius)
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color.raycastPanelFill)
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.raycastGlassTopHighlight,
                                Color.raycastGlassMidHighlight,
                                Color.raycastGlassBottomHighlight
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1.0
                    )
                    .padding(0.5)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.10), lineWidth: 0.65)
            )
            .shadow(color: Color.black.opacity(0.18), radius: 26, x: 0, y: 12)
            .shadow(color: Color.black.opacity(0.06), radius: 5, x: 0, y: 2)
    }
}

/// 独立圆角按键键帽（如 [⌥] [⌘] [1]）
struct ShortcutKeycaps: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 3.5) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(key)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.62))
                    .frame(minWidth: 22, minHeight: 22)
                    .padding(.horizontal, key.count > 1 ? 4 : 0)
                    .background(
                        RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                            .fill(Color.raycastKeycapFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                            .strokeBorder(Color.raycastKeycapBorder, lineWidth: 0.75)
                    )
            }
        }
        .fixedSize()
    }
}

// MARK: - 精细矢量工具栏图标（8 个图标统一线宽、绝不裁切）

private struct HeadingGlyph: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            var p = Path()
            p.move(to: CGPoint(x: w * 0.20, y: h * 0.14))
            p.addLine(to: CGPoint(x: w * 0.20, y: h * 0.86))
            p.move(to: CGPoint(x: w * 0.80, y: h * 0.14))
            p.addLine(to: CGPoint(x: w * 0.80, y: h * 0.86))
            p.move(to: CGPoint(x: w * 0.20, y: h * 0.50))
            p.addLine(to: CGPoint(x: w * 0.80, y: h * 0.50))
            ctx.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 14.5, height: 15)
    }
}

private struct SerifIGlyph: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            var p = Path()
            p.move(to: CGPoint(x: w * 0.26, y: h * 0.16))
            p.addLine(to: CGPoint(x: w * 0.74, y: h * 0.16))
            p.move(to: CGPoint(x: w * 0.50, y: h * 0.16))
            p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.84))
            p.move(to: CGPoint(x: w * 0.26, y: h * 0.84))
            p.addLine(to: CGPoint(x: w * 0.74, y: h * 0.84))
            ctx.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 13.5, height: 15)
    }
}

/// 优雅衬线 T 图标（1:1 复刻图 5 右下角收起态格式按钮）
private struct SerifTGlyph: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            var p = Path()
            // 顶部横杠 + 两侧微垂衬线
            p.move(to: CGPoint(x: w * 0.16, y: h * 0.28))
            p.addLine(to: CGPoint(x: w * 0.16, y: h * 0.16))
            p.addLine(to: CGPoint(x: w * 0.84, y: h * 0.16))
            p.addLine(to: CGPoint(x: w * 0.84, y: h * 0.28))
            // 中间竖干
            p.move(to: CGPoint(x: w * 0.50, y: h * 0.16))
            p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.84))
            // 底部衬线横脚
            p.move(to: CGPoint(x: w * 0.32, y: h * 0.84))
            p.addLine(to: CGPoint(x: w * 0.68, y: h * 0.84))
            ctx.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 15, height: 15.5)
    }
}

private struct InlineCodeGlyph: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            var p = Path()
            p.move(to: CGPoint(x: w * 0.37, y: h * 0.24))
            p.addLine(to: CGPoint(x: w * 0.13, y: h * 0.50))
            p.addLine(to: CGPoint(x: w * 0.37, y: h * 0.76))
            p.move(to: CGPoint(x: w * 0.63, y: h * 0.24))
            p.addLine(to: CGPoint(x: w * 0.87, y: h * 0.50))
            p.addLine(to: CGPoint(x: w * 0.63, y: h * 0.76))
            ctx.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 16, height: 15)
    }
}

private struct CodeBlockGlyph: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let rect = CGRect(x: 2.0, y: 2.8, width: w - 4.0, height: h - 4.6)

            var box = Path()
            box.move(to: CGPoint(x: rect.minX + 8.0, y: rect.minY))
            box.addLine(to: CGPoint(x: rect.maxX - 3, y: rect.minY))
            box.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + 3), control: CGPoint(x: rect.maxX, y: rect.minY))
            box.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - 3))
            box.addQuadCurve(to: CGPoint(x: rect.maxX - 3, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
            box.addLine(to: CGPoint(x: rect.minX + 3, y: rect.maxY))
            box.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - 3), control: CGPoint(x: rect.minX, y: rect.maxY))
            box.addLine(to: CGPoint(x: rect.minX, y: rect.minY + 6.5))
            ctx.stroke(box, with: .foreground, style: StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round))

            var carets = Path()
            carets.move(to: CGPoint(x: 3.0, y: 1.3))
            carets.addLine(to: CGPoint(x: 1.0, y: 3.4))
            carets.addLine(to: CGPoint(x: 3.0, y: 5.5))
            carets.move(to: CGPoint(x: 5.8, y: 1.3))
            carets.addLine(to: CGPoint(x: 7.8, y: 3.4))
            carets.addLine(to: CGPoint(x: 5.8, y: 5.5))
            ctx.stroke(carets, with: .foreground, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 17, height: 16)
    }
}

private struct QuoteGlyph: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            var q = Path()
            q.move(to: CGPoint(x: 2.6, y: 2.0))
            q.addLine(to: CGPoint(x: 1.5, y: 5.6))
            q.move(to: CGPoint(x: 5.8, y: 2.0))
            q.addLine(to: CGPoint(x: 4.7, y: 5.6))
            ctx.stroke(q, with: .foreground, style: StrokeStyle(lineWidth: 1.75, lineCap: .round))

            var lines = Path()
            lines.move(to: CGPoint(x: 8.8, y: 3.8))
            lines.addLine(to: CGPoint(x: w - 1.2, y: 3.8))
            lines.move(to: CGPoint(x: 1.6, y: h * 0.56))
            lines.addLine(to: CGPoint(x: w - 1.2, y: h * 0.56))
            lines.move(to: CGPoint(x: 1.6, y: h * 0.84))
            lines.addLine(to: CGPoint(x: w - 1.2, y: h * 0.84))
            ctx.stroke(lines, with: .foreground, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        }
        .frame(width: 16.5, height: 15.5)
    }
}

private struct ChecklistGlyph: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let circle = Path(ellipseIn: CGRect(x: 1.2, y: 2.0, width: 4.2, height: 4.2))
            ctx.stroke(circle, with: .foreground, style: StrokeStyle(lineWidth: 1.35))

            var check = Path()
            check.move(to: CGPoint(x: 1.2, y: h * 0.72))
            check.addLine(to: CGPoint(x: 2.9, y: h * 0.86))
            check.addLine(to: CGPoint(x: 5.8, y: h * 0.58))
            ctx.stroke(check, with: .foreground, style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round))

            var lines = Path()
            lines.move(to: CGPoint(x: 8.2, y: 3.5))
            lines.addLine(to: CGPoint(x: w - 1.2, y: 3.5))
            lines.move(to: CGPoint(x: 8.2, y: h * 0.52))
            lines.addLine(to: CGPoint(x: w - 1.2, y: h * 0.52))
            lines.move(to: CGPoint(x: 8.2, y: h * 0.78))
            lines.addLine(to: CGPoint(x: w - 1.2, y: h * 0.78))
            ctx.stroke(lines, with: .foreground, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
        .frame(width: 17, height: 15)
    }
}

// MARK: - 主界面 NoteView

struct NoteView: View {
    @ObservedObject var session: NoteWindowSession
    @ObservedObject var store = PinnedNotesStore.shared
    @ObservedObject var editorController: WebEditorController
    @ObservedObject var syncManager: FileSyncManager
    @StateObject private var ui = NoteViewUIState()
    @StateObject private var onboardingState = OnboardingState()
    @StateObject private var containerSize = LocalState(CGSize(width: 440, height: 640))
    @StateObject private var resizeTracker = ResizeTrackingState()

    init(session: NoteWindowSession) {
        self.session = session
        self.editorController = session.editorController
        self.syncManager = session.syncManager
    }

    private var chromeVisible: Bool {
        session.isWindowFocused || ui.isWindowHovered || ui.activeOverlay != .none
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VisualEffectBackground(material: .popover, blendingMode: .behindWindow, cornerRadius: 26)
                .ignoresSafeArea()
            LinearGradient(
                colors: [Color.raycastGlassTopTint, Color.raycastGlassTint],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            if !store.hasCompletedOnboarding {
                OnboardingView(
                    store: store,
                    state: onboardingState,
                    onCloseWindow: { session.onWindowClose?() },
                    onMinimizeWindow: { session.onWindowMinimize?() },
                    onZoomWindow: { session.onWindowZoom?() }
                ) {
                    if let current = session.currentNote {
                        // 重新触发加载，确保新挂载的 WebEditorView 立即渲染原 .md 全部内容
                        session.selectNote(current)
                    } else if let first = store.notes.first {
                        session.selectNote(first)
                    } else if let firstInDir = store.scanDirectoryNotes().first {
                        session.selectNote(PinnedNote(url: firstInDir.url, isPinnedTop: false))
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        session.editorController.focus()
                    }
                }
                .transition(.opacity)
                .zIndex(80)
            } else {
                // 主编辑区铺满全窗，支持文字向上穿过顶栏、向下穿过底栏时平滑渐隐
                mainContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                // 悬浮顶栏与 ⌘F 液态玻璃查找栏（位于内容之上，滚动文字自然透过毛玻璃）
                VStack(spacing: 0) {
                    topBar
                    if syncManager.saveFailed && session.currentNote != nil {
                        saveErrorBanner
                    }
                    if ui.isFindBarVisible && session.currentNote != nil {
                        EditorFindBarView(
                            query: $ui.findQuery,
                            replaceText: $ui.replaceText,
                            isReplaceExpanded: $ui.isReplaceExpanded,
                            findFocusToken: ui.findFocusToken,
                            replaceFocusToken: ui.replaceFocusToken,
                            findState: editorController.findState,
                            onQueryChanged: { newValue in
                                editorController.setFindQuery(newValue, autoScroll: true)
                            },
                            onFindPrevious: {
                                editorController.findPrevious()
                            },
                            onFindNext: {
                                editorController.findNext()
                            },
                            onReplaceCurrent: {
                                editorController.replaceCurrentMatch(with: ui.replaceText)
                            },
                            onReplaceAll: {
                                editorController.replaceAllMatches(with: ui.replaceText)
                            },
                            onFocusFind: {
                                ui.findFocusToken &+= 1
                            },
                            onFocusReplace: {
                                ui.replaceFocusToken &+= 1
                            },
                            onClose: {
                                closeFindBar()
                            }
                        )
                        .padding(.top, 2)
                        .padding(.horizontal, 14)
                        .transition(.opacity.combined(with: .offset(y: -8)))
                    }
                    Spacer(minLength: 0)
                }
                .zIndex(22)

                if session.currentNote != nil {
                    bottomFloatingToolbar
                        .padding(.bottom, 14)
                        .padding(.horizontal, 14)
                        .zIndex(25)

                    if ui.activeOverlay == .none {
                        ZStack(alignment: .topLeading) {
                            Color.clear
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .allowsHitTesting(false)

                            DoneDateGlassTooltipLayer(
                                tooltip: editorController.doneDateTooltip,
                                containerSize: containerSize.value
                            )
                            .zIndex(1)

                            DueDateGlassTooltipLayer(
                                tooltip: editorController.dueDateTooltip,
                                containerSize: containerSize.value
                            )
                            .zIndex(1.5)

                            SelectionActionGlassPillLayer(
                                pill: editorController.selectionPill,
                                containerSize: containerSize.value,
                                onAction: { action in
                                    editorController.triggerSelectionPillAction(action)
                                }
                            )
                            .zIndex(2)

                            LinkGlassPopoverLayer(
                                popover: editorController.linkPopover,
                                containerSize: containerSize.value,
                                onHoverChanged: { hovering in
                                    editorController.setNativeLinkPopoverHover(hovering)
                                },
                                onAction: { action, value in
                                    editorController.performLinkPopoverAction(action, value: value)
                                },
                                onRestoreFocus: {
                                    editorController.focus()
                                }
                            )
                            .zIndex(3)

                            CommentGlassPopoverLayer(
                                popover: editorController.commentPopover,
                                containerSize: containerSize.value,
                                onHoverChanged: { hovering in
                                    editorController.setNativeCommentPopoverHover(hovering)
                                },
                                onAction: { action, text in
                                    editorController.performCommentPopoverAction(action, text: text)
                                },
                                onRestoreFocus: {
                                    editorController.focus()
                                }
                            )
                            .zIndex(4)

                            WikiMentionGlassMenuLayer(
                                menu: editorController.wikiMentionMenu,
                                containerSize: containerSize.value,
                                onSearchChanged: { text in
                                    editorController.updateWikiMentionSearch(text)
                                },
                                onAction: { action, idx in
                                    editorController.performWikiMentionAction(action, index: idx)
                                },
                                onRestoreFocus: {
                                    editorController.focus()
                                }
                            )
                            .zIndex(5)

                            SlashCommandGlassMenuLayer(
                                menu: editorController.slashMenu,
                                containerSize: containerSize.value,
                                onSearchChanged: { text in
                                    editorController.updateSlashMenuSearch(text)
                                },
                                onAction: { action, idx in
                                    editorController.performSlashMenuAction(action, index: idx)
                                },
                                onRestoreFocus: {
                                    editorController.focus()
                                }
                            )
                            .zIndex(6)

                            DueDateGlassPickerLayer(
                                state: editorController.dueDatePicker,
                                containerSize: containerSize.value,
                                onApply: { dateStr, timeStr in
                                    editorController.applyDueDate(date: dateStr, time: timeStr)
                                },
                                onClear: {
                                    editorController.applyDueDate(date: "", time: "")
                                },
                                onDismiss: {
                                    editorController.closeDueDatePicker(restoreFocus: true)
                                }
                            )
                            .zIndex(7)
                        }
                        .zIndex(28)
                    }
                }

                if ui.activeOverlay != .none {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .onTapGesture { ui.dismissOverlay() }

                    overlayPanelLayer
                        .transition(
                            .asymmetric(
                                insertion: .opacity.combined(with: .scale(scale: 0.95, anchor: overlayAnchor)).combined(with: .offset(y: -4)),
                                removal: .opacity.combined(with: .scale(scale: 0.97, anchor: overlayAnchor))
                            )
                        )
                        .zIndex(50)
                }

                if ui.showLinkPrompt {
                    Color.black.opacity(0.08)
                        .ignoresSafeArea()
                        .onTapGesture { ui.showLinkPrompt = false }
                        .zIndex(60)

                    VStack {
                        Spacer()
                        LinkInsertSheet(initialURL: ui.linkInputText) { url in
                            editorController.execCommand("link", value: url)
                            ui.showLinkPrompt = false
                            editorController.focus()
                        } onCancel: {
                            ui.showLinkPrompt = false
                            editorController.focus()
                        }
                        Spacer()
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    .zIndex(61)
                }

                if ui.showRenamePrompt {
                    Color.black.opacity(0.08)
                        .ignoresSafeArea()
                        .onTapGesture {
                            ui.renameErrorMessage = nil
                            ui.showRenamePrompt = false
                        }
                        .zIndex(60)

                    VStack {
                        Spacer()
                        RenameNoteSheet(
                            initialTitle: ui.renameInputText,
                            errorMessage: ui.renameErrorMessage
                        ) { newTitle in
                            let result = session.renameCurrentNote(to: newTitle)
                            if result.success {
                                ui.renameErrorMessage = nil
                                ui.showRenamePrompt = false
                                editorController.focus()
                            } else {
                                ui.renameErrorMessage = result.errorMessage
                            }
                        } onCancel: {
                            ui.renameErrorMessage = nil
                            ui.showRenamePrompt = false
                            editorController.focus()
                        }
                        Spacer()
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    .zIndex(61)
                }

                if ui.isDropTargeted {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.65), style: StrokeStyle(lineWidth: 2, dash: [6]))
                        .background(Color.accentColor.opacity(0.06).clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous)))
                        .padding(10)
                        .allowsHitTesting(false)
                }
            }
        }
        .animation(.easeInOut(duration: 0.22), value: store.hasCompletedOnboarding)
        .animation(.spring(response: 0.22, dampingFraction: 0.86), value: ui.showLinkPrompt)
        .animation(.spring(response: 0.22, dampingFraction: 0.86), value: ui.showRenamePrompt)
        .animation(.spring(response: 0.22, dampingFraction: 0.88), value: ui.isFindBarVisible)
        .animation(.spring(response: 0.22, dampingFraction: 0.88), value: ui.isReplaceExpanded)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        if geo.size.width > 10 && geo.size.height > 10 {
                            resizeTracker.latestSize = geo.size
                            containerSize.value = geo.size
                        }
                    }
                    .onChange(of: geo.size) { _, newSize in
                        if newSize.width > 10 && newSize.height > 10 {
                            resizeTracker.latestSize = newSize
                            if !resizeTracker.isLiveResizing {
                                containerSize.value = newSize
                            }
                        }
                    }
            }
        )
        .onReceive(NotificationCenter.default.publisher(for: .obsidianNoteWindowLiveResizeChanged)) { note in
            let resizing = (note.userInfo?["isResizing"] as? Bool) ?? false
            resizeTracker.isLiveResizing = resizing
            if !resizing && containerSize.value != resizeTracker.latestSize {
                containerSize.value = resizeTracker.latestSize
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.raycastGlassTopHighlight,
                            Color.raycastGlassMidHighlight,
                            Color.raycastGlassBottomHighlight
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.95
                )
                .padding(0.5)
                .allowsHitTesting(false)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.raycastCapsuleBorder.opacity(0.72), lineWidth: 0.65)
                .allowsHitTesting(false)
        )
        .onAppear {
            bindSessionCallbacks()
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.16)) {
                ui.isWindowHovered = hovering
            }
        }
        .onExitCommand {
            if ui.showLinkPrompt {
                ui.showLinkPrompt = false
            } else if ui.showRenamePrompt {
                ui.renameErrorMessage = nil
                ui.showRenamePrompt = false
            } else if ui.activeOverlay != .none {
                ui.dismissOverlay()
            } else if ui.isFindBarVisible {
                closeFindBar()
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $ui.isDropTargeted) { providers in
            handleFileDrop(providers: providers)
        }
        .onChange(of: store.notes) { oldNotes, newNotes in
            if let current = session.currentNote {
                let wasInOldPinned = oldNotes.contains(where: { $0.id == current.id })
                let stillInNewPinned = newNotes.contains(where: { $0.id == current.id })
                if wasInOldPinned && !stillInNewPinned {
                    session.selectNote(newNotes.first)
                }
            } else if let first = newNotes.first {
                session.selectNote(first)
            }
        }
        .onChange(of: store.fontScale) { _, newScale in
            editorController.setFontScale(newScale.factor)
        }
        .onChange(of: store.hideCompletedTasks) { _, hidden in
            editorController.setHideCompletedTasks(hidden)
        }
        .onAppear {
            editorController.setHideCompletedTasks(store.hideCompletedTasks)
        }
        .onChange(of: store.language) { _, _ in
            editorController.setLocale(L10n.languageCode)
        }
        .onChange(of: session.currentNote?.id) { _, newId in
            if newId == nil && ui.isFindBarVisible {
                closeFindBar(restoreEditorFocus: false)
            }
        }
    }

    private func openFindBar() {
        guard session.currentNote != nil else { return }
        ui.dismissOverlay()
        let wasVisible = ui.isFindBarVisible
        if !wasVisible {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                ui.isFindBarVisible = true
            }
        }
        editorController.fetchSelectedTextForFind { selected in
            if let selected, !selected.isEmpty {
                ui.findQuery = selected
                editorController.setFindQuery(selected, autoScroll: true)
            } else if !ui.findQuery.isEmpty {
                editorController.setFindQuery(ui.findQuery, autoScroll: !wasVisible)
            }
            ui.findFocusToken &+= 1
        }
    }

    private func closeFindBar(restoreEditorFocus: Bool = true) {
        withAnimation(.easeOut(duration: 0.16)) {
            ui.isFindBarVisible = false
            ui.isReplaceExpanded = false
        }
        editorController.clearFind()
        if restoreEditorFocus {
            DispatchQueue.main.async {
                editorController.focus()
            }
        }
    }

    /// 绑定全部窗口级真实快捷键与调试回调
    private func bindSessionCallbacks() {
        let uiRef = ui
        let sessionRef = session
        let storeRef = store

        session.editorController.onToggleCommandPalette = {
            uiRef.toggle(.commands)
        }
        session.editorController.onRequestPickImage = {
            uiRef.dismissOverlay()
            pickImageToInsert()
        }

        session.onWindowShortcut = { shortcut in
            // 引导页展示期间屏蔽编辑/面板快捷键，避免在后台误创建文件或切换隐藏浮层
            guard storeRef.hasCompletedOnboarding else { return false }
            switch shortcut {
            case .find:
                guard sessionRef.currentNote != nil else { return false }
                openFindBar()
                return true
            case .toggleCommandPalette:
                uiRef.toggle(.commands)
                return true
            case .toggleNotesList:
                uiRef.toggle(.notes)
                return true
            case .togglePinWindow:
                sessionRef.isAlwaysOnTop.toggle()
                uiRef.dismissOverlay()
                return true
            case .pinFile:
                uiRef.dismissOverlay()
                storeRef.pickMarkdownFiles { added in
                    if let first = added.first {
                        sessionRef.selectNote(first)
                    }
                }
                return true
            case .newNote:
                uiRef.dismissOverlay()
                storeRef.createNewMarkdownFile { created in
                    if let created {
                        sessionRef.selectNote(created)
                    }
                }
                return true
            case .openInNewWindow:
                if let current = sessionRef.currentNote {
                    sessionRef.onOpenInNewWindow?(current, nil)
                    uiRef.dismissOverlay()
                    return true
                }
                return false
            case .openInObsidian:
                if sessionRef.currentNote != nil {
                    sessionRef.openInObsidian()
                    uiRef.dismissOverlay()
                    return true
                }
                return false
            case .revealInFinder:
                if sessionRef.currentNote != nil {
                    sessionRef.revealInFinder()
                    uiRef.dismissOverlay()
                    return true
                }
                return false
            case .copyMarkdown:
                if sessionRef.currentNote != nil {
                    sessionRef.editorController.copyMarkdownToPasteboard()
                    uiRef.dismissOverlay()
                    return true
                }
                return false
            case .copyPath:
                if sessionRef.currentNote != nil {
                    sessionRef.copyPathToPasteboard()
                    uiRef.dismissOverlay()
                    return true
                }
                return false
            case .toggleSlashMenu:
                if sessionRef.currentNote != nil {
                    uiRef.dismissOverlay()
                    sessionRef.editorController.openSlashMenu()
                    return true
                }
                return false
            case .toggleWikiLinkMenu:
                if sessionRef.currentNote != nil {
                    uiRef.dismissOverlay()
                    sessionRef.editorController.openWikiLinkMenu()
                    return true
                }
                return false
            case .navigateBack:
                if sessionRef.navigateBack() {
                    uiRef.dismissOverlay()
                    return true
                }
                return false
            case .navigateForward:
                if sessionRef.navigateForward() {
                    uiRef.dismissOverlay()
                    return true
                }
                return false
            case .escape:
                if uiRef.activeOverlay != .none {
                    uiRef.dismissOverlay()
                    return true
                }
                if uiRef.isFindBarVisible {
                    closeFindBar()
                    return true
                }
                return false
            }
        }

        let onboardingRef = onboardingState
        session.onShowUpdatePanel = {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                uiRef.activeOverlay = .update
            }
        }
        session.onDebugOverlay = { name in
            switch name {
            case "onboarding_1":
                onboardingRef.step = 0
            case "onboarding_2":
                onboardingRef.step = 1
            case "onboarding_3":
                onboardingRef.step = 2
            case "calendar": uiRef.activeOverlay = .calendar
            case "heading": uiRef.activeOverlay = .heading
            case "commands": uiRef.activeOverlay = .commands
            case "notes": uiRef.activeOverlay = .notes
            case "update": uiRef.activeOverlay = .update
            case let cmd where cmd == "find" || cmd.hasPrefix("find:"):
                uiRef.activeOverlay = .none
                if cmd.hasPrefix("find:") {
                    uiRef.findQuery = String(cmd.dropFirst(5))
                }
                uiRef.isFindBarVisible = true
                uiRef.isReplaceExpanded = false
            case let cmd where cmd == "find_replace" || cmd.hasPrefix("find_replace:"):
                uiRef.activeOverlay = .none
                if cmd.hasPrefix("find_replace:") {
                    uiRef.findQuery = String(cmd.dropFirst(13))
                }
                uiRef.isFindBarVisible = true
                uiRef.isReplaceExpanded = true
            default:
                uiRef.activeOverlay = .none
                if uiRef.isFindBarVisible {
                    closeFindBar(restoreEditorFocus: false)
                }
            }
        }
    }

    private var overlayAnchor: UnitPoint {
        switch ui.activeOverlay {
        case .calendar, .update: return .top
        case .commands, .notes: return .topTrailing
        case .heading, .textStyle: return .bottomLeading
        case .list: return .bottomTrailing
        case .none: return .center
        }
    }

    // MARK: 无尖角悬浮面板层

    @ViewBuilder
    private var overlayPanelLayer: some View {
        switch ui.activeOverlay {
        case .calendar:
            VStack {
                CalendarTaskPanel(session: session, store: store) {
                    ui.dismissOverlay()
                }
                .padding(.top, 56)
                .padding(.horizontal, 20)
                Spacer()
            }

        case .commands:
            VStack {
                CommandPalettePanel(session: session, store: store) {
                    ui.dismissOverlay()
                } onOpenNotesList: {
                    ui.toggle(.notes)
                } onOpenFind: {
                    openFindBar()
                } onRenameNote: {
                    ui.dismissOverlay()
                    if let current = session.currentNote {
                        ui.renameInputText = current.displayTitle
                        ui.renameErrorMessage = nil
                        ui.showRenamePrompt = true
                    }
                } onCheckUpdates: {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                        ui.activeOverlay = .update
                    }
                    if UpdateManager.shared.availableRelease == nil {
                        UpdateManager.shared.checkForUpdates(userInitiated: true)
                    }
                }
                .padding(.top, 64)
                .padding(.horizontal, 24)
                Spacer()
            }

        case .notes:
            VStack {
                PinnedNotesPanel(session: session, store: store) {
                    ui.dismissOverlay()
                }
                .padding(.top, 64)
                .padding(.horizontal, 24)
                Spacer()
            }

        case .update:
            VStack {
                UpdateOverlayPanel(updater: UpdateManager.shared) {
                    ui.dismissOverlay()
                }
                .padding(.top, 64)
                .padding(.horizontal, 22)
                Spacer()
            }

        case .heading:
            VStack {
                Spacer()
                HStack {
                    LiquidGlassMenuCard(cornerRadius: 18) {
                        VStack(spacing: 2) {
                            RaycastFormatMenuRow(
                                iconText: "H1",
                                title: L10n.t("一级标题", "Heading 1"),
                                keys: ["⌥", "⌘", "1"],
                                isSelected: editorController.selectionState.h1
                            ) {
                                editorController.execCommand("heading", value: 1)
                                ui.dismissOverlay()
                            }
                            RaycastFormatMenuRow(
                                iconText: "H2",
                                title: L10n.t("二级标题", "Heading 2"),
                                keys: ["⌥", "⌘", "2"],
                                isSelected: editorController.selectionState.h2
                            ) {
                                editorController.execCommand("heading", value: 2)
                                ui.dismissOverlay()
                            }
                            RaycastFormatMenuRow(
                                iconText: "H3",
                                title: L10n.t("三级标题", "Heading 3"),
                                keys: ["⌥", "⌘", "3"],
                                isSelected: editorController.selectionState.h3
                            ) {
                                editorController.execCommand("heading", value: 3)
                                ui.dismissOverlay()
                            }
                        }
                        .padding(7)
                        .frame(width: 224)
                    }
                    .padding(.leading, 22)
                    .padding(.bottom, 62)
                    Spacer()
                }
            }

        case .textStyle:
            VStack {
                Spacer()
                HStack {
                    LiquidGlassMenuCard(cornerRadius: 18) {
                        VStack(spacing: 2) {
                            RaycastFormatMenuRow(
                                iconText: "B",
                                title: L10n.t("粗体", "Bold"),
                                keys: ["⌘", "B"],
                                isSelected: editorController.selectionState.bold
                            ) {
                                editorController.execCommand("bold")
                                ui.dismissOverlay()
                            }
                            RaycastFormatMenuRow(
                                iconText: "I",
                                title: L10n.t("斜体", "Italic"),
                                keys: ["⌘", "I"],
                                isSelected: editorController.selectionState.italic,
                                italicIcon: true
                            ) {
                                editorController.execCommand("italic")
                                ui.dismissOverlay()
                            }
                            RaycastFormatMenuRow(
                                iconText: "U",
                                title: L10n.t("下划线", "Underline"),
                                keys: ["⌘", "U"],
                                isSelected: editorController.selectionState.underline
                            ) {
                                editorController.execCommand("underline")
                                ui.dismissOverlay()
                            }
                            RaycastFormatMenuRow(
                                iconText: "S",
                                title: L10n.t("删除线", "Strikethrough"),
                                keys: ["⇧", "⌘", "X"],
                                isSelected: editorController.selectionState.strike
                            ) {
                                editorController.execCommand("strike")
                                ui.dismissOverlay()
                            }
                        }
                        .padding(7)
                        .frame(width: 224)
                    }
                    .padding(.leading, 60)
                    .padding(.bottom, 62)
                    Spacer()
                }
            }

        case .list:
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    LiquidGlassMenuCard(cornerRadius: 18) {
                        VStack(spacing: 2) {
                            RaycastFormatMenuRow(
                                sfSymbol: "checkmark.circle",
                                title: L10n.t("待办清单", "Task List"),
                                keys: ["⇧", "⌘", "L"],
                                isSelected: editorController.selectionState.taskList
                            ) {
                                editorController.execCommand("taskList")
                                ui.dismissOverlay()
                            }
                            RaycastFormatMenuRow(
                                sfSymbol: "list.bullet",
                                title: L10n.t("无序列表", "Bullet List"),
                                keys: ["⇧", "⌘", "8"],
                                isSelected: editorController.selectionState.bulletList
                            ) {
                                editorController.execCommand("bulletList")
                                ui.dismissOverlay()
                            }
                            RaycastFormatMenuRow(
                                sfSymbol: "list.number",
                                title: L10n.t("有序列表", "Numbered List"),
                                keys: ["⇧", "⌘", "7"],
                                isSelected: editorController.selectionState.orderedList
                            ) {
                                editorController.execCommand("orderedList")
                                ui.dismissOverlay()
                            }
                        }
                        .padding(7)
                        .frame(width: 224)
                    }
                    .padding(.trailing, 48)
                    .padding(.bottom, 62)
                }
            }

        case .none:
            EmptyView()
        }
    }

    // MARK: 顶部栏（左：原生风格红黄绿交通灯；中：纯净标题；右：通透三键胶囊；底层支持整条丝滑拖拽）

    private var topBar: some View {
        ZStack {
            // 原生拖拽热区（留出顶边 4pt 保留窗口上边缘缩放手势）
            WindowDragArea()
                .padding(.top, 4)

            // 左侧红黄绿交通灯（精确与右上角胶囊垂直居中，失焦时柔和淡出，悬停显示原生符号）
            HStack {
                WindowTrafficLights(
                    isWindowFocused: session.isWindowFocused,
                    onClose: { session.onWindowClose?() },
                    onMinimize: { session.onWindowMinimize?() },
                    onZoom: { session.onWindowZoom?() }
                )
                .padding(.leading, 18)
                .opacity(chromeVisible ? 1.0 : 0.0)
                .animation(.easeInOut(duration: 0.16), value: chromeVisible)
                Spacer()
            }

            // 居中文件名按钮（图 2 红框位置：点击弹出任务统计日历，左右空白仍可丝滑拖动窗口）
            Button {
                ui.toggle(.calendar)
            } label: {
                HStack(spacing: 4) {
                    Text(session.currentNote?.displayTitle ?? "Obsidian Notes")
                        .font(.custom("PingFang SC", size: 13).weight(.medium))
                        .foregroundStyle(Color.raycastTitle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(
                            ui.activeOverlay == .calendar
                                ? Color.primary.opacity(0.08)
                                : (ui.isTitleHovered ? Color.primary.opacity(0.055) : Color.clear)
                        )
                )
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.14)) {
                    ui.isTitleHovered = hovering
                }
            }
            .opacity(chromeVisible ? 0.96 : 0.62)
            .padding(.horizontal, 128)
            .help(L10n.t("点击查看每日任务日历统计（右键可重命名）", "Click for task calendar (right-click to rename)"))
            .contextMenu {
                if let current = session.currentNote {
                    Button(L10n.t("重命名笔记…", "Rename Note…")) {
                        ui.dismissOverlay()
                        ui.renameInputText = current.displayTitle
                        ui.renameErrorMessage = nil
                        ui.showRenamePrompt = true
                    }
                    Divider()
                    Button(L10n.t("在 Obsidian 中打开", "Open in Obsidian")) {
                        session.openInObsidian()
                    }
                    Button(L10n.t("在访达中显示", "Reveal in Finder")) {
                        session.revealInFinder()
                    }
                }
            }

            // 右上角通透胶囊（⌘ / 笔记列表 / +）
            HStack {
                Spacer()
                HStack(spacing: 2) {
                    TopCapsuleButton(systemName: "command", helpText: L10n.t("快捷命令与操作 (⌘K)", "Commands & Settings (⌘K)")) {
                        ui.toggle(.commands)
                    }

                    TopCapsuleButton(systemName: "square.on.square", helpText: L10n.t("已固定的笔记 (⌘P)", "Pinned Notes (⌘P)")) {
                        ui.toggle(.notes)
                    }

                    TopCapsuleButton(systemName: "plus", helpText: L10n.t("在 \(store.newNoteDirectoryName) 新建今日日期笔记 (⌘N)", "New Today's Note in \(store.newNoteDirectoryName) (⌘N)")) {
                        ui.dismissOverlay()
                        if let created = store.createTodayDatedNote() {
                            session.selectNote(created)
                            session.editorController.focus(toEnd: true)
                        }
                    }
                }
                .padding(.horizontal, 5)
                .frame(height: 38)
                .modifier(RaycastLiquidGlassCapsule(interactive: false))
                .padding(.trailing, 14)
                .opacity(chromeVisible ? 1.0 : 0.0)
                .animation(.easeInOut(duration: 0.16), value: chromeVisible)
            }
        }
        .frame(height: 54)
    }

    // MARK: 文件保存失败提示横幅

    private var saveErrorBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(red: 0.90, green: 0.32, blue: 0.24))
            Text(L10n.t("保存失败：文件可能为只读或无写入权限", "Save failed: file may be read-only or unavailable"))
                .font(.custom("PingFang SC", size: 11.5).weight(.medium))
                .foregroundStyle(.primary.opacity(0.88))
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                syncManager.retrySave()
            } label: {
                Text(L10n.t("重试", "Retry"))
                    .font(.custom("PingFang SC", size: 11.5).weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(Color.accentColor.opacity(0.12)))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color(red: 0.94, green: 0.32, blue: 0.24).opacity(0.11))
        .overlay(alignment: .bottom) {
            Divider().opacity(0.35)
        }
    }

    // MARK: 主编辑区 / 空状态

    @ViewBuilder
    private var mainContent: some View {
        if let note = session.currentNote {
            if syncManager.fileMissing {
                missingFileView(note: note)
            } else {
                WebEditorView(
                    controller: editorController,
                    onDropMarkdownURLs: { urls in
                        let added = store.addFiles(urls: urls)
                        if let first = added.first {
                            session.selectNote(first)
                        }
                    },
                    onDropImageURLs: { urls in
                        for url in urls {
                            if let relPath = session.importImageToAttachments(from: url) {
                                editorController.execCommand("image", value: relPath)
                            }
                        }
                    }
                )
            }
        } else {
            emptyStateView
        }
    }

    private var emptyStateView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.t("固定你的 Obsidian 任务", "Pin Your Obsidian Notes"))
                .font(.custom("PingFang SC", size: 24).weight(.bold))
                .foregroundStyle(.primary)

            Text(L10n.t(
                "选择一个或多个 Obsidian 里的 Markdown (.md) 文件，或直接把文件拖到这里。所有编辑与复选框勾选都会实时双向同步。",
                "Pick one or more Markdown (.md) files from your vault, or drag them right here. Every edit and task check syncs live."
            ))
            .font(.custom("PingFang SC", size: 14))
            .foregroundStyle(.secondary)
            .lineSpacing(4)

            HStack(spacing: 10) {
                Button {
                    store.pickMarkdownFiles { added in
                        if let first = added.first {
                            session.selectNote(first)
                        }
                    }
                } label: {
                    Label(L10n.t("选择 Obsidian 笔记 (.md)", "Pick Obsidian Notes (.md)"), systemImage: "doc.badge.plus")
                        .font(.custom("PingFang SC", size: 13).weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8.5)
                        .background(Capsule().fill(Color.accentColor))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    store.createNewMarkdownFile { created in
                        if let created {
                            session.selectNote(created)
                        }
                    }
                } label: {
                    Text(L10n.t("新建今日笔记", "New Daily Note"))
                        .font(.custom("PingFang SC", size: 13).weight(.medium))
                        .foregroundStyle(Color.primary.opacity(0.86))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8.5)
                        .modifier(RaycastLiquidGlassCapsule(interactive: true))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 4)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 22)
        .padding(.top, 70)
    }

    private func missingFileView(note: PinnedNote) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.questionmark")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
            Text(L10n.t("找不到原始文件", "Original File Not Found"))
                .font(.system(size: 15, weight: .semibold))
            Text(note.fileURL.path)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            HStack(spacing: 10) {
                Button(L10n.t("重新加载", "Reload")) {
                    session.selectNote(note)
                }
                .buttonStyle(.bordered)

                Button(L10n.t("从列表移除", "Remove"), role: .destructive) {
                    store.remove(note)
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 底部液态玻璃悬浮格式工具栏（对标 Raycast Notes：居中玻璃胶囊 + 贴右独立关闭圆钮）

    private var formatBarCapsule: some View {
        HStack(spacing: 2) {
            DropdownToolbarButton(
                isActive: editorController.selectionState.hasHeading || ui.activeOverlay == .heading,
                helpText: L10n.t("标题层级", "Headings")
            ) {
                HeadingGlyph()
            } action: {
                ui.toggle(.heading)
            }

            DropdownToolbarButton(
                isActive: editorController.selectionState.hasTextStyle || ui.activeOverlay == .textStyle,
                helpText: L10n.t("文字样式", "Text Style")
            ) {
                SerifIGlyph()
            } action: {
                ui.toggle(.textStyle)
            }

            FormatIconButton(
                isActive: editorController.selectionState.link,
                helpText: L10n.t("插入链接", "Insert Link")
            ) {
                Image(systemName: "link")
                    .font(.system(size: 14.5, weight: .medium))
            } action: {
                ui.dismissOverlay()
                ui.linkInputText = editorController.selectionState.linkHref
                ui.showLinkPrompt = true
            }

            FormatIconButton(
                isActive: false,
                helpText: L10n.t("插入图片", "Insert Image")
            ) {
                Image(systemName: "photo")
                    .font(.system(size: 14.5, weight: .medium))
            } action: {
                ui.dismissOverlay()
                pickImageToInsert()
            }

            FormatIconButton(
                isActive: editorController.selectionState.code,
                helpText: L10n.t("行内代码", "Inline Code")
            ) {
                InlineCodeGlyph()
            } action: {
                ui.dismissOverlay()
                editorController.execCommand("code")
            }

            toolbarDivider

            FormatIconButton(
                isActive: editorController.selectionState.codeBlock,
                helpText: L10n.t("代码块", "Code Block")
            ) {
                CodeBlockGlyph()
            } action: {
                ui.dismissOverlay()
                editorController.execCommand("codeBlock")
            }

            FormatIconButton(
                isActive: editorController.selectionState.blockquote,
                helpText: L10n.t("引用", "Quote")
            ) {
                QuoteGlyph()
            } action: {
                ui.dismissOverlay()
                editorController.execCommand("blockquote")
            }

            toolbarDivider

            DropdownToolbarButton(
                isActive: editorController.selectionState.hasList || ui.activeOverlay == .list,
                helpText: L10n.t("待办清单与列表", "Tasks & Lists")
            ) {
                ChecklistGlyph()
            } action: {
                ui.toggle(.list)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 6)
        .frame(height: 39)
        .modifier(RaycastLiquidGlassCapsule(interactive: false))
    }

    private var closeFormatBarButton: some View {
        Button {
            ui.dismissOverlay()
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                ui.showFormatBar = false
            }
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.76))
                .frame(width: 39, height: 39)
                .contentShape(Circle())
                .modifier(RaycastLiquidGlassCircle(interactive: true))
        }
        .buttonStyle(.plain)
        .help(L10n.t("隐藏格式工具栏", "Hide formatting bar"))
    }

    @ViewBuilder
    private var formatBarGroupRow: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 8) {
                GeometryReader { geo in
                    if geo.size.width >= 402 {
                        ZStack {
                            formatBarCapsule
                                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                            if chromeVisible {
                                HStack {
                                    Spacer(minLength: 0)
                                    closeFormatBarButton
                                        .transition(.opacity.combined(with: .scale(scale: 0.90)))
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        HStack(spacing: 8) {
                            Spacer(minLength: 0)
                            formatBarCapsule
                                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                            if chromeVisible {
                                closeFormatBarButton
                                    .transition(.opacity.combined(with: .scale(scale: 0.90)))
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        } else {
            GeometryReader { geo in
                if geo.size.width >= 402 {
                    ZStack {
                        formatBarCapsule
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                        if chromeVisible {
                            HStack {
                                Spacer(minLength: 0)
                                closeFormatBarButton
                                    .transition(.opacity)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        formatBarCapsule
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                        if chromeVisible {
                            closeFormatBarButton
                                .transition(.opacity)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private var bottomFloatingToolbar: some View {
        Group {
            if ui.showFormatBar {
                formatBarGroupRow
                    .frame(height: 39)
            } else {
                ZStack {
                    // 底部居中字数/字符数统计（点击切换，悬停弹出原生 Liquid Glass 胶囊提示）
                    Button {
                        ui.showCharCount.toggle()
                    } label: {
                        Text(
                            ui.showCharCount
                                ? L10n.t("\(editorController.charCount) 字符", "\(editorController.charCount) characters")
                                : L10n.t("\(editorController.wordCount) 字", "\(editorController.wordCount) words")
                        )
                            .font(.custom("PingFang SC", size: 12.5).weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(Color.raycastTitle.opacity(ui.isStatsHovered ? 0.94 : 0.68))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        withAnimation(.easeInOut(duration: 0.14)) {
                            ui.isStatsHovered = hovering
                        }
                    }
                    .overlay(alignment: .top) {
                        if ui.isStatsHovered {
                            Text(L10n.t("切换字符数和单词数统计", "Toggle word & character count"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Color.primary.opacity(0.90))
                                .fixedSize()
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5.5)
                                .modifier(RaycastLiquidGlassCapsule(interactive: false))
                                .offset(y: -36)
                                .allowsHitTesting(false)
                                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                        }
                    }

                    // 右下角优雅衬线 T 展开按钮
                    HStack {
                        Spacer()
                        Button {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                ui.showFormatBar = true
                            }
                        } label: {
                            SerifTGlyph()
                                .foregroundStyle(Color.raycastIcon)
                                .frame(width: 39, height: 39)
                                .contentShape(Circle())
                                .modifier(RaycastLiquidGlassCircle(interactive: true))
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("显示格式工具栏", "Show formatting bar"))
                        .opacity(chromeVisible ? 1.0 : 0.62)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 39)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: chromeVisible)
    }

    private var toolbarDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.13))
            .frame(width: 0.5, height: 14)
            .padding(.horizontal, 3.5)
    }

    private func pickImageToInsert() {
        let panel = NSOpenPanel()
        panel.title = L10n.t("选择要插入的图片", "Select Images to Insert")
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.begin { response in
            guard response == .OK else { return }
            for url in panel.urls {
                if let relPath = session.importImageToAttachments(from: url) {
                    editorController.execCommand("image", value: relPath)
                }
            }
        }
    }

    private func handleFileDrop(providers: [NSItemProvider]) -> Bool {
        let imageExts: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "bmp", "tiff", "svg"]
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL?
                    if let data = item as? Data {
                        url = URL(dataRepresentation: data, relativeTo: nil)
                    } else {
                        url = item as? URL
                    }
                    guard let fileURL = url else { return }
                    Task { @MainActor in
                        let ext = fileURL.pathExtension.lowercased()
                        if imageExts.contains(ext) {
                            if let relPath = session.importImageToAttachments(from: fileURL) {
                                editorController.execCommand("image", value: relPath)
                            }
                        } else if ext == "md" || ext == "markdown" {
                            let added = store.addFiles(urls: [fileURL])
                            if let first = added.first {
                                session.selectNote(first)
                            }
                        }
                    }
                }
            }
        }
        return accepted
    }
}

// MARK: - 1:1 复刻 macOS 26 Raycast Notes 红黄绿交通灯按钮

struct WindowTrafficLights: View {
    let isWindowFocused: Bool
    let onClose: () -> Void
    let onMinimize: () -> Void
    let onZoom: () -> Void
    @StateObject private var hoverGroup = LocalState(false)

    var body: some View {
        HStack(spacing: 8) {
            TrafficLightDot(
                fill: Color(red: 1.0, green: 0.37, blue: 0.34),
                stroke: Color.black.opacity(0.14),
                symbol: "xmark",
                showSymbol: hoverGroup.value,
                isActive: true,
                action: onClose
            )
            TrafficLightDot(
                fill: isWindowFocused ? Color.primary.opacity(0.08) : Color.primary.opacity(0.06),
                stroke: Color.primary.opacity(0.16),
                symbol: "minus",
                showSymbol: hoverGroup.value,
                isActive: false,
                action: onMinimize
            )
            TrafficLightDot(
                fill: isWindowFocused ? Color.primary.opacity(0.08) : Color.primary.opacity(0.06),
                stroke: Color.primary.opacity(0.16),
                symbol: "plus",
                showSymbol: hoverGroup.value,
                isActive: false,
                action: onZoom
            )
        }
        .onHover { hoverGroup.value = $0 }
    }
}

private struct TrafficLightDot: View {
    let fill: Color
    let stroke: Color
    let symbol: String
    let showSymbol: Bool
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(fill)
                    .overlay(Circle().strokeBorder(stroke, lineWidth: 0.6))
                if showSymbol {
                    Image(systemName: symbol)
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(isActive ? Color.black.opacity(0.55) : Color.primary.opacity(0.5))
                }
            }
            .frame(width: 12.5, height: 12.5)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 工具栏按钮与下拉菜单行

private struct TopCapsuleButton: View {
    let systemName: String
    let helpText: String
    let action: () -> Void
    @StateObject private var hover = LocalState(false)

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(Color.primary.opacity(hover.value ? 0.96 : 0.80))
                .frame(width: 31, height: 30)
                .background(
                    Capsule()
                        .fill(hover.value ? Color.primary.opacity(0.085) : Color.clear)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                hover.value = hovering
            }
        }
        .help(helpText)
    }
}

private struct DropdownToolbarButton<Content: View>: View {
    let isActive: Bool
    let helpText: String
    @ViewBuilder let label: () -> Content
    let action: () -> Void
    @StateObject private var hover = LocalState(false)

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                label()
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .opacity(0.75)
            }
            .fixedSize()
            .foregroundStyle(isActive ? Color.raycastToolbarIconActive : Color.raycastToolbarIcon)
            .frame(height: 31)
            .padding(.horizontal, 8)
            .background(
                Capsule()
                    .fill(
                        isActive
                            ? Color.primary.opacity(0.10)
                            : (hover.value ? Color.primary.opacity(0.065) : Color.clear)
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                hover.value = hovering
            }
        }
        .help(helpText)
    }
}

private struct FormatIconButton<Content: View>: View {
    let isActive: Bool
    let helpText: String
    @ViewBuilder let icon: () -> Content
    let action: () -> Void
    @StateObject private var hover = LocalState(false)

    var body: some View {
        Button(action: action) {
            icon()
                .foregroundStyle(isActive ? Color.raycastToolbarIconActive : Color.raycastToolbarIcon)
                .frame(width: 31, height: 31)
                .background(
                    Capsule()
                        .fill(
                            isActive
                                ? Color.primary.opacity(0.10)
                                : (hover.value ? Color.primary.opacity(0.065) : Color.clear)
                        )
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                hover.value = hovering
            }
        }
        .help(helpText)
    }
}

private struct RaycastFormatMenuRow: View {
    var iconText: String? = nil
    var sfSymbol: String? = nil
    let title: String
    let keys: [String]
    var isSelected: Bool = false
    var italicIcon: Bool = false
    let action: () -> Void

    @StateObject private var hover = LocalState(false)

    private var shortcutDisplay: String {
        keys.joined(separator: " ")
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Group {
                    if let iconText {
                        Text(iconText)
                            .font(.system(size: iconText.count > 1 ? 12.5 : 14.5, weight: .bold, design: italicIcon ? .serif : .rounded))
                            .italic(italicIcon)
                    } else if let sfSymbol {
                        Image(systemName: sfSymbol)
                            .font(.system(size: 13.5, weight: .medium))
                    }
                }
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary.opacity(hover.value ? 0.94 : 0.74))
                .frame(width: 22, alignment: .center)

                Text(title)
                    .font(.system(size: 13.5, weight: isSelected || hover.value ? .medium : .regular))
                    .foregroundStyle(Color.primary.opacity(hover.value || isSelected ? 0.96 : 0.88))

                Spacer(minLength: 10)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }

                if !keys.isEmpty {
                    Text(shortcutDisplay)
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.primary.opacity(hover.value ? 0.66 : 0.42))
                        .tracking(0.3)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        hover.value
                            ? Color.raycastPanelHighlightRow
                            : (isSelected ? Color.accentColor.opacity(0.09) : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.11)) {
                hover.value = hovering
            }
        }
    }
}

// MARK: - 右上角「⌘ 命令面板」（支持自动聚焦 + ↑↓ 方向键 + ↩ 回车执行 + Esc 关闭）

private enum CommandActionGroup: Int {
    case notes = 0
    case currentNote = 1
    case editView = 2
    case preferences = 3
    case danger = 4

    var sectionTitle: String? {
        switch self {
        case .notes: return L10n.t("笔记", "Notes")
        case .currentNote: return L10n.t("当前笔记", "Current Note")
        case .editView: return L10n.t("编辑与视图", "Edit & View")
        case .preferences: return L10n.t("偏好与应用", "Preferences & App")
        case .danger: return nil
        }
    }
}

private struct CommandActionItem: Identifiable {
    let id: String
    let icon: String
    let title: String
    let keywords: String
    let keys: [String]
    let group: CommandActionGroup
    let isDanger: Bool
    let action: () -> Void

    init(
        id: String,
        icon: String,
        title: String,
        keywords: String,
        keys: [String],
        group: CommandActionGroup,
        isDanger: Bool = false,
        action: @escaping () -> Void
    ) {
        self.id = id
        self.icon = icon
        self.title = title
        self.keywords = keywords
        self.keys = keys
        self.group = group
        self.isDanger = isDanger
        self.action = action
    }
}

private struct CommandPalettePanel: View {
    @ObservedObject var session: NoteWindowSession
    @ObservedObject var store: PinnedNotesStore
    @ObservedObject private var updater = UpdateManager.shared
    let onDismiss: () -> Void
    let onOpenNotesList: () -> Void
    let onOpenFind: () -> Void
    let onRenameNote: () -> Void
    let onCheckUpdates: () -> Void

    @StateObject private var query = LocalState("")
    @StateObject private var selectedIndex = LocalState(0)
    @StateObject private var keyboardNavTick = LocalState(0)
    @StateObject private var recording = LocalState(false)

    private var allActions: [CommandActionItem] {
        var list: [CommandActionItem] = [
            // 1. 笔记
            CommandActionItem(
                id: "new-note",
                icon: "plus",
                title: L10n.t("新建今日日期笔记（\(store.newNoteDirectoryName)）", "New Daily Note"),
                keywords: "new create daily today 新建 日期 创建",
                keys: ["⌘", "N"],
                group: .notes
            ) {
                onDismiss()
                if let created = store.createTodayDatedNote() {
                    session.selectNote(created)
                    session.editorController.focus(toEnd: true)
                }
            },
            CommandActionItem(
                id: "browse-notes",
                icon: "square.on.square",
                title: L10n.t("浏览与搜索笔记", "Browse & Search Notes"),
                keywords: "browse switch list search 列表 切换 浏览 搜索",
                keys: ["⌘", "P"],
                group: .notes
            ) {
                onOpenNotesList()
            },
            CommandActionItem(
                id: "pin-file",
                icon: "doc.badge.plus",
                title: L10n.t("固定已有 Obsidian 笔记 (.md)", "Pin Obsidian Note (.md)"),
                keywords: "add pin open 选择 固定 添加",
                keys: ["⌘", "O"],
                group: .notes
            ) {
                onDismiss()
                store.pickMarkdownFiles { added in
                    if let first = added.first {
                        session.selectNote(first)
                    }
                }
            }
        ]

        // 2. 当前笔记
        if let current = session.currentNote {
            list.append(contentsOf: [
                CommandActionItem(
                    id: "rename-note",
                    icon: "pencil",
                    title: L10n.t("重命名当前笔记（同步更新 Obsidian）", "Rename Current Note (Sync Obsidian)"),
                    keywords: "rename title filename 重命名 改名 标题 文件名",
                    keys: [],
                    group: .currentNote
                ) {
                    onRenameNote()
                },
                CommandActionItem(
                    id: "new-window",
                    icon: "macwindow.badge.plus",
                    title: L10n.t("在独立新窗口打开此笔记", "Open in New Window"),
                    keywords: "window split 独立 多窗口 拆分",
                    keys: ["⇧", "⌘", "N"],
                    group: .currentNote
                ) {
                    session.onOpenInNewWindow?(current, nil)
                    onDismiss()
                },
                CommandActionItem(
                    id: "open-obsidian",
                    icon: "arrow.up.forward.app",
                    title: L10n.t("在 Obsidian 中打开", "Open in Obsidian"),
                    keywords: "obsidian 打开 跳转",
                    keys: ["⇧", "⌘", "O"],
                    group: .currentNote
                ) {
                    session.openInObsidian()
                    onDismiss()
                },
                CommandActionItem(
                    id: "reveal-finder",
                    icon: "folder",
                    title: L10n.t("在访达中显示原文件", "Reveal in Finder"),
                    keywords: "finder folder 目录 文件",
                    keys: ["⌥", "⌘", "R"],
                    group: .currentNote
                ) {
                    session.revealInFinder()
                    onDismiss()
                },
                CommandActionItem(
                    id: "copy-markdown",
                    icon: "doc.on.clipboard",
                    title: L10n.t("将笔记复制为 Markdown", "Copy Note as Markdown"),
                    keywords: "copy markdown 复制",
                    keys: ["⇧", "⌘", "C"],
                    group: .currentNote
                ) {
                    session.editorController.copyMarkdownToPasteboard()
                    onDismiss()
                },
                CommandActionItem(
                    id: "copy-path",
                    icon: "link",
                    title: L10n.t("复制笔记文件路径", "Copy File Path"),
                    keywords: "path link 路径 链接",
                    keys: ["⇧", "⌘", "D"],
                    group: .currentNote
                ) {
                    session.copyPathToPasteboard()
                    onDismiss()
                }
            ])
        }

        // 3. 编辑与视图
        list.append(
            CommandActionItem(
                id: "toggle-pin-window",
                icon: session.isAlwaysOnTop ? "pin.slash" : "pin",
                title: session.isAlwaysOnTop ? L10n.t("取消置顶笔记窗口", "Unfloat Window") : L10n.t("置顶笔记窗口", "Float Window on Top"),
                keywords: "pin top float 置顶 浮窗",
                keys: ["⇧", "⌘", "P"],
                group: .editView
            ) {
                session.isAlwaysOnTop.toggle()
                onDismiss()
            }
        )

        if session.currentNote != nil {
            list.append(contentsOf: [
                CommandActionItem(
                    id: "find-in-note",
                    icon: "magnifyingglass",
                    title: L10n.t("在当前笔记中查找与替换", "Find & Replace in Note"),
                    keywords: "find search replace query 查找 搜索 替换",
                    keys: ["⌘", "F"],
                    group: .editView
                ) {
                    onOpenFind()
                },
                CommandActionItem(
                    id: "insert-task",
                    icon: "checkmark.circle",
                    title: L10n.t("插入待办清单 (- [ ])", "Insert Task List (- [ ])"),
                    keywords: "task todo checkbox 任务 待办",
                    keys: ["⇧", "⌘", "L"],
                    group: .editView
                ) {
                    session.editorController.execCommand("taskList")
                    onDismiss()
                },
                CommandActionItem(
                    id: "toggle-hide-completed",
                    icon: store.hideCompletedTasks ? "eye" : "eye.slash",
                    title: store.hideCompletedTasks
                        ? L10n.t("显示已完成的任务", "Show Completed Tasks")
                        : L10n.t("隐藏已完成的任务", "Hide Completed Tasks"),
                    keywords: "hide show completed done task 隐藏 显示 完成 任务",
                    keys: [],
                    group: .editView
                ) {
                    store.hideCompletedTasks.toggle()
                    session.editorController.setHideCompletedTasks(store.hideCompletedTasks)
                    onDismiss()
                },
                CommandActionItem(
                    id: "auto-space-cjk",
                    icon: "text.alignleft",
                    title: L10n.t("中英文自动加空格", "Auto-Space CJK & Latin"),
                    keywords: "space cjk typography format 空格 排版 中英文",
                    keys: [],
                    group: .editView
                ) {
                    session.editorController.execCommand("autoSpace")
                    onDismiss()
                }
            ])
        }

        // 4. 偏好与应用
        list.append(
            CommandActionItem(
                id: "change-save-dir",
                icon: "folder.badge.gearshape",
                title: L10n.t("更改新建保存目录（当前：\(store.newNoteDirectoryName)）", "Change Daily Notes Folder (\(store.newNoteDirectoryName))"),
                keywords: "folder directory path 目录 文件夹 保存",
                keys: [],
                group: .preferences
            ) {
                onDismiss()
                store.pickNewNoteDirectory()
            }
        )

        list.append(
            CommandActionItem(
                id: "cycle-appearance",
                icon: "circle.lefthalf.filled",
                title: L10n.t("切换界面外观（当前：\(store.appearance.label)）", "Appearance (\(store.appearance.label))"),
                keywords: "theme appearance dark light 深色 浅色 外观",
                keys: [],
                group: .preferences
            ) {
                let all = AppAppearance.allCases
                if let idx = all.firstIndex(of: store.appearance) {
                    store.appearance = all[(idx + 1) % all.count]
                }
            }
        )

        list.append(
            CommandActionItem(
                id: "cycle-language",
                icon: "globe",
                title: L10n.t("切换语言（当前：\(store.language.label)）", "Language (\(store.language.label))"),
                keywords: "language locale chinese english 中文 英文 语言 切换",
                keys: [],
                group: .preferences
            ) {
                let all = AppLanguage.allCases
                if let idx = all.firstIndex(of: store.language) {
                    store.language = all[(idx + 1) % all.count]
                }
            }
        )

        let updateItemTitle: String = {
            if let rel = updater.availableRelease {
                return L10n.t("发现新版本 v\(rel.version)（当前 v\(updater.currentVersion)）", "Update Available v\(rel.version) (v\(updater.currentVersion))")
            }
            return L10n.t("检查更新（当前 v\(updater.currentVersion)）", "Check for Updates (v\(updater.currentVersion))")
        }()

        list.append(
            CommandActionItem(
                id: "check-updates",
                icon: updater.availableRelease != nil ? "arrow.down.circle.fill" : "arrow.triangle.2.circlepath",
                title: updateItemTitle,
                keywords: "update upgrade version release 更新 升级 版本 检查",
                keys: [],
                group: .preferences
            ) {
                onCheckUpdates()
            }
        )

        list.append(
            CommandActionItem(
                id: "reopen-onboarding",
                icon: "sparkles",
                title: L10n.t("重新打开新手引导", "Reopen Setup Guide"),
                keywords: "onboarding setup guide welcome 引导 新手 配置",
                keys: [],
                group: .preferences
            ) {
                onDismiss()
                withAnimation(.easeInOut(duration: 0.22)) {
                    store.hasCompletedOnboarding = false
                }
            }
        )

        // 5. 底部危险区（删除与退出，细线留白隔开 + 克制警示红）
        if session.currentNote != nil {
            list.append(
                CommandActionItem(
                    id: "trash-current-note",
                    icon: "trash",
                    title: L10n.t("删除当前笔记（移至废纸篓）", "Delete Current Note (Move to Trash)"),
                    keywords: "delete trash remove 删除 废纸篓 移除 笔记",
                    keys: [],
                    group: .danger,
                    isDanger: true
                ) {
                    onDismiss()
                    session.trashCurrentNote()
                }
            )
        }

        list.append(
            CommandActionItem(
                id: "quit",
                icon: "power",
                title: L10n.t("退出 Obsidian Notes", "Quit Obsidian Notes"),
                keywords: "quit exit 退出",
                keys: ["⌘", "Q"],
                group: .danger,
                isDanger: true
            ) {
                NSApp.terminate(nil)
            }
        )

        return list
    }

    private var filteredActions: [CommandActionItem] {
        let q = query.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return allActions }
        return allActions.filter {
            $0.title.localizedCaseInsensitiveContains(q) ||
            $0.keywords.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        LiquidGlassMenuCard(cornerRadius: 22) {
            VStack(spacing: 0) {
                // 顶部自动聚焦搜索框（搜索图标 + 轻透无框输入 + 一键清空）
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.46))

                    AutoFocusSearchField(
                        placeholder: L10n.t("搜索操作…", "Search commands…"),
                        text: $query.value,
                        onMoveUp: {
                            guard !filteredActions.isEmpty else { return }
                            selectedIndex.value = max(0, selectedIndex.value - 1)
                            keyboardNavTick.value += 1
                        },
                        onMoveDown: {
                            guard !filteredActions.isEmpty else { return }
                            selectedIndex.value = min(filteredActions.count - 1, selectedIndex.value + 1)
                            keyboardNavTick.value += 1
                        },
                        onSubmit: {
                            let idx = min(max(0, selectedIndex.value), max(0, filteredActions.count - 1))
                            if filteredActions.indices.contains(idx) {
                                filteredActions[idx].action()
                            }
                        },
                        onCancel: onDismiss
                    )
                    .frame(height: 22)

                    if !query.value.isEmpty {
                        Button {
                            query.value = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Color.primary.opacity(0.36))
                        }
                        .buttonStyle(.plain)
                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.horizontal, 10)

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 2) {
                            if filteredActions.isEmpty {
                                Text(L10n.t("未找到匹配的操作", "No matching commands"))
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(Color.primary.opacity(0.42))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 28)
                            } else {
                                ForEach(Array(filteredActions.enumerated()), id: \.element.id) { idx, item in
                                    let isNewGroup = idx == 0 || filteredActions[idx - 1].group != item.group
                                    if isNewGroup {
                                        if idx > 0 {
                                            Rectangle()
                                                .fill(Color.primary.opacity(item.group == .danger ? 0.09 : 0.07))
                                                .frame(height: 0.5)
                                                .padding(.top, item.group == .danger ? 9 : 6)
                                                .padding(.bottom, item.group == .danger ? 7 : 4)
                                                .padding(.horizontal, 10)
                                        }
                                        if let header = item.group.sectionTitle {
                                            Text(header)
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(Color.primary.opacity(0.46))
                                                .padding(.horizontal, 11)
                                                .padding(.top, idx == 0 ? 4 : 2)
                                                .padding(.bottom, 3)
                                        }
                                    }
                                    CommandPaletteRow(
                                        icon: item.icon,
                                        title: item.title,
                                        keys: item.keys,
                                        isDanger: item.isDanger,
                                        isHighlighted: idx == selectedIndex.value,
                                        onHover: { selectedIndex.value = idx },
                                        action: item.action
                                    )
                                    .id(item.id)
                                }
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 356)
                    .onChange(of: keyboardNavTick.value) { _, _ in
                        let idx = selectedIndex.value
                        guard filteredActions.indices.contains(idx) else { return }
                        let targetID = filteredActions[idx].id
                        DispatchQueue.main.async {
                            withAnimation(.easeOut(duration: 0.12)) {
                                proxy.scrollTo(targetID, anchor: .center)
                            }
                        }
                    }
                }

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.horizontal, 10)

                // 底部设置区：Liquid Glass 胶囊分段字号 + 胶囊快捷键录制
                VStack(spacing: 9) {
                    HStack(spacing: 8) {
                        Image(systemName: "textformat.size")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.56))
                            .frame(width: 18, alignment: .center)
                        Text(L10n.t("字体大小", "Font Size"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.72))
                        Spacer()
                        GlassFontScaleSegmented(selection: $store.fontScale)
                    }

                    HStack(spacing: 8) {
                        Image(systemName: "keyboard")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.56))
                            .frame(width: 18, alignment: .center)
                        Text(L10n.t("全局呼出快捷键", "Global Hotkey"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.72))
                        Spacer()
                        HotkeyRecorderButton(
                            config: $store.hotkeyConfig,
                            isRecording: $recording.value
                        )
                    }
                }
                .padding(.horizontal, 15)
                .padding(.vertical, 11)
            }
            .frame(maxWidth: 340)
        }
        .onChange(of: query.value) { _, _ in
            selectedIndex.value = 0
        }
    }
}

/// 仅在卡片外围扩散的纯形状双层投影（通过 compositingGroup + destinationOut 将卡片内部 100% 抠空，不污染 Liquid Glass 通透度）
struct FloatingCardOuterShadow: View {
    @Environment(\.colorScheme) private var colorScheme

    var cornerRadius: CGFloat = 22
    var isCapsule: Bool = false
    var ambientOpacity: Double = 0.20
    var ambientRadius: CGFloat = 26
    var ambientOffsetY: CGFloat = 10
    var contactOpacity: Double = 0.08
    var contactRadius: CGFloat = 5
    var contactOffsetY: CGFloat = 2

    var body: some View {
        let darkBoost: Double = colorScheme == .dark ? 1.8 : 1.0
        let spread = ambientRadius * 2.5 + abs(ambientOffsetY) + 12

        ZStack {
            cardShape
                .fill(Color.black)
                .shadow(
                    color: Color.black.opacity(min(0.65, ambientOpacity * darkBoost)),
                    radius: ambientRadius,
                    x: 0,
                    y: ambientOffsetY
                )
                .shadow(
                    color: Color.black.opacity(min(0.32, contactOpacity * darkBoost)),
                    radius: contactRadius,
                    x: 0,
                    y: contactOffsetY
                )

            cardShape
                .fill(Color.black)
                .blendMode(.destinationOut)
        }
        .padding(spread)
        .drawingGroup(opaque: false)
        .padding(-spread)
        .allowsHitTesting(false)
    }

    private var cardShape: AnyShape {
        isCapsule
            ? AnyShape(Capsule())
            : AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// 原生 Liquid Glass 悬浮菜单大卡片（macOS 26+ 原生 .glassEffect + 外扩散立体投影；macOS 14–15 高透毛玻璃降级）
private struct LiquidGlassMenuCard<Content: View>: View {
    var cornerRadius: CGFloat = 22
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(macOS 26.0, *) {
            content()
                .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius, style: .continuous))
                .background(
                    FloatingCardOuterShadow(
                        cornerRadius: cornerRadius,
                        ambientOpacity: 0.20,
                        ambientRadius: 26,
                        ambientOffsetY: 10,
                        contactOpacity: 0.08,
                        contactRadius: 5,
                        contactOffsetY: 2
                    )
                )
        } else {
            FloatingGlassCard(cornerRadius: cornerRadius) {
                content()
            }
        }
    }
}

/// Liquid Glass 胶囊分段字号选择器（滑块弹簧过渡，告别笨重传统分段框）
private struct GlassFontScaleSegmented: View {
    @Binding var selection: AppFontScale
    @Namespace private var thumbNS

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppFontScale.allCases) { scale in
                let isSelected = selection == scale
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                        selection = scale
                    }
                } label: {
                    Text(scale.label)
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? Color.primary.opacity(0.94) : Color.primary.opacity(0.56))
                        .frame(minWidth: 46, minHeight: 22)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(Color(nsColor: NSColor(name: nil) { appearance in
                                        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                                            return NSColor(calibratedWhite: 1.0, alpha: 0.20)
                                        } else {
                                            return NSColor(calibratedWhite: 1.0, alpha: 0.84)
                                        }
                                    }))
                                    .shadow(color: Color.black.opacity(0.08), radius: 3, x: 0, y: 1)
                                    .matchedGeometryEffect(id: "fontScaleThumb", in: thumbNS)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2.5)
        .background(
            Capsule()
                .fill(Color(nsColor: NSColor(name: nil) { appearance in
                    if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                        return NSColor(calibratedWhite: 1.0, alpha: 0.08)
                    } else {
                        return NSColor(calibratedWhite: 0.0, alpha: 0.055)
                    }
                }))
        )
    }
}

private struct CommandPaletteRow: View {
    let icon: String
    let title: String
    let keys: [String]
    var isDanger: Bool = false
    var isHighlighted: Bool = false
    let onHover: () -> Void
    let action: () -> Void

    private var shortcutDisplay: String {
        keys.joined(separator: " ")
    }

    private var dangerForeground: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(calibratedRed: 1.0, green: 0.44, blue: 0.40, alpha: 1.0)
                : NSColor(calibratedRed: 0.82, green: 0.19, blue: 0.16, alpha: 1.0)
        })
    }

    var body: some View {
        let iconColor: Color = isDanger
            ? dangerForeground.opacity(isHighlighted ? 0.96 : 0.82)
            : (isHighlighted ? Color.primary.opacity(0.95) : Color.primary.opacity(0.72))
        let titleColor: Color = isDanger
            ? dangerForeground.opacity(isHighlighted ? 1.0 : 0.88)
            : Color.primary.opacity(isHighlighted ? 0.96 : 0.88)
        let keyColor: Color = isDanger
            ? dangerForeground.opacity(isHighlighted ? 0.78 : 0.56)
            : Color.primary.opacity(isHighlighted ? 0.68 : 0.44)
        let highlightBg: Color = isDanger
            ? Color.red.opacity(0.11)
            : Color.raycastPanelHighlightRow

        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(iconColor)
                    .frame(width: 22, alignment: .center)

                Text(title)
                    .font(.system(size: 13.5, weight: isHighlighted ? .medium : .regular))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if !keys.isEmpty {
                    Text(shortcutDisplay)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(keyColor)
                        .tracking(0.3)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isHighlighted ? highlightBg : Color.clear)
                    .animation(.easeOut(duration: 0.11), value: isHighlighted)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { onHover() }
        }
    }
}

// MARK: - 图 1 右侧同款「浏览笔记」大圆角虚化玻璃卡片（分组：已置顶 / 已固定 / 文件夹全部 .md 笔记）

private enum BrowseNoteEntry: Identifiable {
    case pinned(PinnedNote)
    case folder(FolderNoteItem)

    var id: String {
        switch self {
        case .pinned(let note): return "pinned:\(note.id.uuidString)"
        case .folder(let item): return "folder:\(item.url.path)"
        }
    }

    var standardizedPath: String {
        switch self {
        case .pinned(let note): return note.fileURL.standardizedFileURL.path
        case .folder(let item): return item.url.standardizedFileURL.path
        }
    }
}

private struct NoteSearchMatch {
    let isTitleMatch: Bool
    let snippet: String?
}

private enum NoteContentSearchHelper {
    static func tokens(from query: String) -> [String] {
        query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
    }

    static func evaluate(title: String, folder: String, body: String?, tokens: [String]) -> NoteSearchMatch? {
        guard !tokens.isEmpty else {
            return NoteSearchMatch(isTitleMatch: true, snippet: nil)
        }
        let titleMatched = tokens.allSatisfy { token in
            title.localizedCaseInsensitiveContains(token) || folder.localizedCaseInsensitiveContains(token)
        }
        if titleMatched {
            let snippet = body.flatMap { extractSnippet(from: $0, tokens: tokens) }
            return NoteSearchMatch(isTitleMatch: true, snippet: snippet)
        }
        guard let body, !body.isEmpty else { return nil }
        let combinedMatched = tokens.allSatisfy { token in
            title.localizedCaseInsensitiveContains(token) ||
            folder.localizedCaseInsensitiveContains(token) ||
            body.localizedCaseInsensitiveContains(token)
        }
        guard combinedMatched else { return nil }
        let snippet = extractSnippet(from: body, tokens: tokens)
        return NoteSearchMatch(isTitleMatch: false, snippet: snippet)
    }

    /// 从正文中定位首个命中关键词的上下文行，轻度清洗 Markdown 符号并截取紧凑摘要
    static func extractSnippet(from body: String, tokens: [String]) -> String? {
        guard !tokens.isEmpty else { return nil }
        let lines = body.components(separatedBy: .newlines)
        var bestLine: String?
        var bestTokenRange: Range<String.Index>?

        // 优先找同一行命中最多关键词的行
        var bestScore = 0
        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            var score = 0
            var firstRange: Range<String.Index>?
            for token in tokens {
                if let r = trimmed.range(of: token, options: [.caseInsensitive, .diacriticInsensitive]) {
                    score += 1
                    if firstRange == nil || r.lowerBound < firstRange!.lowerBound {
                        firstRange = r
                    }
                }
            }
            if score > bestScore {
                bestScore = score
                bestLine = trimmed
                bestTokenRange = firstRange
                if score == tokens.count { break }
            }
        }

        guard let line = bestLine else { return nil }
        let cleaned = cleanMarkdownLine(line)
        guard !cleaned.isEmpty else { return nil }

        // 重新在清洗后的文本上找首个命中位置用于居中截取
        var anchorRange: Range<String.Index>?
        for token in tokens {
            if let r = cleaned.range(of: token, options: [.caseInsensitive, .diacriticInsensitive]) {
                if anchorRange == nil || r.lowerBound < anchorRange!.lowerBound {
                    anchorRange = r
                }
            }
        }
        let targetRange = anchorRange ?? bestTokenRange
        guard let r = targetRange, r.lowerBound >= cleaned.startIndex, r.upperBound <= cleaned.endIndex else {
            return String(cleaned.prefix(56))
        }

        let matchOffset = cleaned.distance(from: cleaned.startIndex, to: r.lowerBound)
        let totalCount = cleaned.count
        if totalCount <= 58 {
            return cleaned
        }

        let startOffset = max(0, matchOffset - 16)
        let endOffset = min(totalCount, startOffset + 56)
        let startIdx = cleaned.index(cleaned.startIndex, offsetBy: startOffset)
        let endIdx = cleaned.index(cleaned.startIndex, offsetBy: endOffset)
        var slice = String(cleaned[startIdx..<endIdx]).trimmingCharacters(in: .whitespaces)
        if startOffset > 0 { slice = "…" + slice }
        if endOffset < totalCount { slice += "…" }
        return slice
    }

    private static func cleanMarkdownLine(_ line: String) -> String {
        var s = line
        // 去掉行首任务框 / 列表 / 标题 / 引用标记
        let prefixes = ["- [ ] ", "- [x] ", "- [X] ", "* [ ] ", "* [x] ", "- ", "* ", "> "]
        for p in prefixes where s.hasPrefix(p) {
            s = String(s.dropFirst(p.count))
            break
        }
        while s.hasPrefix("#") {
            s = String(s.dropFirst())
        }
        s = s.trimmingCharacters(in: .whitespaces)
        // 轻度清理常见行内标记
        s = s.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "~~", with: "")
            .replacingOccurrences(of: "==", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "[[", with: "")
            .replacingOccurrences(of: "]]", with: "")
        return s.trimmingCharacters(in: .whitespaces)
    }

    static func highlightedAttributedString(text: String, tokens: [String]) -> AttributedString {
        var attr = AttributedString(text)
        guard !tokens.isEmpty else { return attr }
        for token in tokens where !token.isEmpty {
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let range = text.range(of: token, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<text.endIndex) {
                if let attrStart = AttributedString.Index(range.lowerBound, within: attr),
                   let attrEnd = AttributedString.Index(range.upperBound, within: attr) {
                    attr[attrStart..<attrEnd].foregroundColor = .accentColor
                    attr[attrStart..<attrEnd].font = .custom("PingFang SC", size: 11.5).weight(.semibold)
                }
                searchStart = range.upperBound
            }
        }
        return attr
    }
}

private struct PinnedNotesPanel: View {
    @ObservedObject var session: NoteWindowSession
    @ObservedObject var store: PinnedNotesStore
    let onDismiss: () -> Void
    @StateObject private var search = LocalState("")
    @StateObject private var selectedIndex = LocalState(0)
    @StateObject private var keyboardNavTick = LocalState(0)
    @StateObject private var folderNotesState = LocalState<[FolderNoteItem]>([])
    @StateObject private var pinnedMetaCache = LocalState<[UUID: (charCount: Int, relativeTime: String)]>([:])
    @StateObject private var noteBodyCache = LocalState<[String: String]>([:])
    @StateObject private var bodyLoadToken = LocalState(0)

    private var searchTokens: [String] {
        NoteContentSearchHelper.tokens(from: search.value)
    }

    private var pinnedMatches: [(note: PinnedNote, match: NoteSearchMatch)] {
        let tokens = searchTokens
        let bodies = noteBodyCache.value
        var titleHits: [(PinnedNote, NoteSearchMatch)] = []
        var bodyHits: [(PinnedNote, NoteSearchMatch)] = []
        for note in store.notes where note.pinnedToTop {
            let path = note.fileURL.standardizedFileURL.path
            if let match = NoteContentSearchHelper.evaluate(
                title: note.displayTitle,
                folder: note.folderHint,
                body: bodies[path],
                tokens: tokens
            ) {
                if match.isTitleMatch {
                    titleHits.append((note, match))
                } else {
                    bodyHits.append((note, match))
                }
            }
        }
        return titleHits + bodyHits
    }

    private var regularPinnedMatches: [(note: PinnedNote, match: NoteSearchMatch)] {
        let tokens = searchTokens
        let bodies = noteBodyCache.value
        var titleHits: [(PinnedNote, NoteSearchMatch)] = []
        var bodyHits: [(PinnedNote, NoteSearchMatch)] = []
        for note in store.notes where !note.pinnedToTop {
            let path = note.fileURL.standardizedFileURL.path
            if let match = NoteContentSearchHelper.evaluate(
                title: note.displayTitle,
                folder: note.folderHint,
                body: bodies[path],
                tokens: tokens
            ) {
                if match.isTitleMatch {
                    titleHits.append((note, match))
                } else {
                    bodyHits.append((note, match))
                }
            }
        }
        return titleHits + bodyHits
    }

    private var folderMatches: [(item: FolderNoteItem, match: NoteSearchMatch)] {
        let pinnedPaths = Set(store.notes.map { $0.fileURL.standardizedFileURL.path })
        let tokens = searchTokens
        let bodies = noteBodyCache.value
        var titleHits: [(FolderNoteItem, NoteSearchMatch)] = []
        var bodyHits: [(FolderNoteItem, NoteSearchMatch)] = []
        for item in folderNotesState.value {
            let path = item.url.standardizedFileURL.path
            guard !pinnedPaths.contains(path) else { continue }
            if let match = NoteContentSearchHelper.evaluate(
                title: item.title,
                folder: item.folderLabel,
                body: bodies[path],
                tokens: tokens
            ) {
                if match.isTitleMatch {
                    titleHits.append((item, match))
                } else {
                    bodyHits.append((item, match))
                }
            }
        }
        return titleHits + bodyHits
    }

    private var allVisibleEntries: [(entry: BrowseNoteEntry, snippet: String?)] {
        pinnedMatches.map { (.pinned($0.note), $0.match.snippet) } +
        regularPinnedMatches.map { (.pinned($0.note), $0.match.snippet) } +
        folderMatches.map { (.folder($0.item), $0.match.snippet) }
    }

    private var currentNotePath: String? {
        session.currentNote?.fileURL.standardizedFileURL.path
    }

    private func reloadFolderNotes() {
        let pinnedPaths = Set(store.notes.map { $0.fileURL.standardizedFileURL.path })
        folderNotesState.value = store.scanDirectoryNotes(excludingPaths: pinnedPaths)
        reloadNoteBodyCache()
    }

    private func reloadNoteBodyCache() {
        bodyLoadToken.value += 1
        let expectedToken = bodyLoadToken.value
        var uniqueURLs: [String: URL] = [:]
        for note in store.notes {
            let url = note.fileURL.standardizedFileURL
            uniqueURLs[url.path] = url
        }
        for item in folderNotesState.value {
            let url = item.url.standardizedFileURL
            uniqueURLs[url.path] = url
        }
        let targets = Array(uniqueURLs)
        let cacheState = noteBodyCache
        let tokenState = bodyLoadToken

        DispatchQueue.global(qos: .userInitiated).async {
            let maxBytes = 512 * 1024
            var loaded: [String: String] = [:]
            loaded.reserveCapacity(targets.count)
            for (path, url) in targets {
                if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                   let size = attrs[.size] as? Int,
                   size > maxBytes {
                    continue
                }
                if let raw = try? String(contentsOf: url, encoding: .utf8) {
                    loaded[path] = FileSyncManager.splitFrontmatter(raw).body
                }
            }
            DispatchQueue.main.async {
                guard tokenState.value == expectedToken else { return }
                cacheState.value = loaded
            }
        }
    }

    private func reloadPinnedMetaCache() {
        var next: [UUID: (charCount: Int, relativeTime: String)] = [:]
        for note in store.notes {
            next[note.id] = note.loadMetaInfo()
        }
        pinnedMetaCache.value = next
    }

    private func openEntry(_ entry: BrowseNoteEntry) {
        switch entry {
        case .pinned(let note):
            session.selectNote(note)
        case .folder(let item):
            let transient = PinnedNote(url: item.url, isPinnedTop: false)
            session.selectNote(transient)
        }
        onDismiss()
    }

    var body: some View {
        let entries = allVisibleEntries
        let pCount = pinnedMatches.count
        let rCount = regularPinnedMatches.count
        let fCount = folderMatches.count
        let tokens = searchTokens

        LiquidGlassMenuCard(cornerRadius: 22) {
            VStack(spacing: 0) {
                // 顶部搜索框
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.46))

                    AutoFocusSearchField(
                        placeholder: L10n.t("搜索标题或内容…", "Search titles or content…"),
                        text: $search.value,
                        onMoveUp: {
                            guard !entries.isEmpty else { return }
                            selectedIndex.value = max(0, selectedIndex.value - 1)
                            keyboardNavTick.value += 1
                        },
                        onMoveDown: {
                            guard !entries.isEmpty else { return }
                            selectedIndex.value = min(entries.count - 1, selectedIndex.value + 1)
                            keyboardNavTick.value += 1
                        },
                        onSubmit: {
                            let idx = min(max(0, selectedIndex.value), max(0, entries.count - 1))
                            if entries.indices.contains(idx) {
                                openEntry(entries[idx].entry)
                            }
                        },
                        onCancel: onDismiss
                    )
                    .frame(height: 22)

                    if !search.value.isEmpty {
                        Button {
                            search.value = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Color.primary.opacity(0.36))
                        }
                        .buttonStyle(.plain)
                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.horizontal, 10)

                if entries.isEmpty {
                    VStack(spacing: 10) {
                        Text(search.value.trimmingCharacters(in: .whitespaces).isEmpty
                             ? L10n.t("还没有固定笔记，所选文件夹中也暂无 .md 文件", "No notes found in pinned list or folder")
                             : L10n.t("没有匹配的笔记", "No matching notes"))
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 18)
                        if search.value.trimmingCharacters(in: .whitespaces).isEmpty {
                            Button(L10n.t("添加 Obsidian 笔记 (.md)", "Pin Obsidian Notes (.md)")) {
                                onDismiss()
                                store.pickMarkdownFiles { added in
                                    if let first = added.first {
                                        session.selectNote(first)
                                    }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 26)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(entries.enumerated()), id: \.element.entry.id) { idx, row in
                                    let entry = row.entry
                                    if idx == 0 && pCount > 0 {
                                        Text(L10n.t("已置顶", "Pinned"))
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(Color.primary.opacity(0.46))
                                            .padding(.horizontal, 12)
                                            .padding(.top, 8)
                                            .padding(.bottom, 4)
                                    }

                                    if idx == pCount && rCount > 0 {
                                        if pCount > 0 {
                                            Rectangle()
                                                .fill(Color.primary.opacity(0.07))
                                                .frame(height: 0.5)
                                                .padding(.vertical, 6)
                                                .padding(.horizontal, 10)
                                        }
                                        Text(L10n.t("已固定", "Saved"))
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(Color.primary.opacity(0.46))
                                            .padding(.horizontal, 12)
                                            .padding(.top, pCount == 0 ? 8 : 2)
                                            .padding(.bottom, 4)
                                    }

                                    if idx == pCount + rCount && fCount > 0 {
                                        if pCount > 0 || rCount > 0 {
                                            Rectangle()
                                                .fill(Color.primary.opacity(0.07))
                                                .frame(height: 0.5)
                                                .padding(.vertical, 6)
                                                .padding(.horizontal, 10)
                                        }
                                        HStack(spacing: 5) {
                                            Image(systemName: "folder")
                                                .font(.system(size: 10.5, weight: .semibold))
                                            Text(L10n.t("\(store.newNoteDirectoryName) 文件夹（\(fCount)）", "\(store.newNoteDirectoryName) (\(fCount))"))
                                                .font(.system(size: 11, weight: .semibold))
                                        }
                                        .foregroundStyle(Color.primary.opacity(0.46))
                                        .padding(.horizontal, 12)
                                        .padding(.top, (pCount == 0 && rCount == 0) ? 8 : 2)
                                        .padding(.bottom, 4)
                                    }

                                    switch entry {
                                    case .pinned(let note):
                                        PinnedNoteRow(
                                            note: note,
                                            meta: pinnedMetaCache.value[note.id],
                                            snippet: row.snippet,
                                            highlightTokens: tokens,
                                            isCurrent: currentNotePath == note.fileURL.standardizedFileURL.path,
                                            isHighlighted: idx == selectedIndex.value,
                                            onHover: { selectedIndex.value = idx },
                                            onSelect: {
                                                session.selectNote(note)
                                                onDismiss()
                                            },
                                            onTogglePinTop: { store.togglePinTop(note) },
                                            onOpenNewWindow: {
                                                session.onOpenInNewWindow?(note, nil)
                                                onDismiss()
                                            },
                                            onMoveUp: { store.moveUp(note) },
                                            onMoveDown: { store.moveDown(note) },
                                            onRemove: {
                                                store.remove(note)
                                                reloadFolderNotes()
                                            }
                                        )
                                        .id(entry.id)
                                    case .folder(let item):
                                        FolderNoteRow(
                                            item: item,
                                            snippet: row.snippet,
                                            highlightTokens: tokens,
                                            isCurrent: currentNotePath == item.url.standardizedFileURL.path,
                                            isHighlighted: idx == selectedIndex.value,
                                            onHover: { selectedIndex.value = idx },
                                            onSelect: {
                                                openEntry(.folder(item))
                                            },
                                            onPinToTop: {
                                                let added = store.addFiles(urls: [item.url])
                                                if let first = added.first, !first.pinnedToTop {
                                                    store.togglePinTop(first)
                                                }
                                                reloadFolderNotes()
                                            },
                                            onOpenNewWindow: {
                                                let target = PinnedNote(url: item.url, isPinnedTop: false)
                                                session.onOpenInNewWindow?(target, nil)
                                                onDismiss()
                                            }
                                        )
                                        .id(entry.id)
                                    }
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.bottom, 8)
                        }
                        // 自适应紧凑高度：不留丑陋大白空，条目多时流畅滚动
                        .frame(maxHeight: min(CGFloat(max(entries.count, 1)) * (tokens.isEmpty ? 62 : 76) + 54, 400))
                        .onChange(of: keyboardNavTick.value) { _, _ in
                            let idx = selectedIndex.value
                            guard entries.indices.contains(idx) else { return }
                            let targetID = entries[idx].entry.id
                            DispatchQueue.main.async {
                                withAnimation(.easeOut(duration: 0.12)) {
                                    proxy.scrollTo(targetID, anchor: .center)
                                }
                            }
                        }
                    }
                }

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.horizontal, 10)

                HStack(spacing: 8) {
                    NotesFooterCapsuleButton(
                        title: L10n.t("固定已有笔记", "Pin Existing Note"),
                        systemImage: "plus",
                        emphasized: true
                    ) {
                        onDismiss()
                        store.pickMarkdownFiles { added in
                            if let first = added.first {
                                session.selectNote(first)
                            }
                        }
                    }

                    Spacer()

                    NotesFooterCapsuleButton(
                        title: L10n.t("新建日期笔记", "New Daily Note"),
                        systemImage: "square.and.pencil",
                        emphasized: false
                    ) {
                        onDismiss()
                        if let created = store.createTodayDatedNote() {
                            session.selectNote(created)
                            session.editorController.focus(toEnd: true)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
            .frame(maxWidth: 340)
        }
        .onAppear {
            reloadPinnedMetaCache()
            reloadFolderNotes()
        }
        .onChange(of: store.notes) { _, _ in
            reloadPinnedMetaCache()
            reloadFolderNotes()
        }
        .onChange(of: store.newNoteDirectoryPath) { _, _ in
            reloadFolderNotes()
        }
        .onChange(of: search.value) { _, _ in
            selectedIndex.value = 0
        }
    }
}

private struct NotesFooterCapsuleButton: View {
    let title: String
    let systemImage: String
    var emphasized: Bool = false
    let action: () -> Void
    @StateObject private var hover = LocalState(false)

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 12, weight: emphasized ? .semibold : .medium))
                .foregroundStyle(Color.primary.opacity(emphasized ? (hover.value ? 0.96 : 0.84) : (hover.value ? 0.86 : 0.62)))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(hover.value ? Color.primary.opacity(0.08) : Color.clear)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                hover.value = hovering
            }
        }
    }
}

private struct FolderNoteRow: View {
    let item: FolderNoteItem
    var snippet: String? = nil
    var highlightTokens: [String] = []
    let isCurrent: Bool
    let isHighlighted: Bool
    let onHover: () -> Void
    let onSelect: () -> Void
    let onPinToTop: () -> Void
    let onOpenNewWindow: () -> Void

    @StateObject private var hover = LocalState(false)

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.custom("PingFang SC", size: 14).weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    if isCurrent {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                        Text(L10n.t("当前", "Current"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(item.relativeTime)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Text("•")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary.opacity(0.7))
                    Text(item.folderLabel)
                        .font(.custom("PingFang SC", size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .lineLimit(1)

                if let snippet, !snippet.isEmpty {
                    Text(NoteContentSearchHelper.highlightedAttributedString(text: snippet, tokens: highlightTokens))
                        .font(.custom("PingFang SC", size: 11.5))
                        .foregroundStyle(.secondary.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 6)

            if hover.value || isHighlighted {
                HStack(spacing: 6) {
                    Button(action: onPinToTop) {
                        Image(systemName: "pin")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.raycastIcon.opacity(0.85))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("固定并置顶到顶部", "Pin to top"))

                    Button(action: onOpenNewWindow) {
                        Image(systemName: "uiwindow.split.2x1")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.raycastIcon.opacity(0.85))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("在独立新浮窗中打开", "Open in separate window"))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9.5)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isHighlighted ? Color.raycastPanelHighlightRow : Color.clear)
                .animation(.easeOut(duration: 0.11), value: isHighlighted)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onHover { inside in
            hover.value = inside
            if inside { onHover() }
        }
        .onTapGesture(perform: onSelect)
        .contextMenu {
            Button(L10n.t("固定并置顶", "Pin to Top"), action: onPinToTop)
            Button(L10n.t("在新悬浮窗中打开", "Open in New Window"), action: onOpenNewWindow)
        }
    }
}

private struct PinnedNoteRow: View {
    let note: PinnedNote
    let meta: (charCount: Int, relativeTime: String)?
    var snippet: String? = nil
    var highlightTokens: [String] = []
    let isCurrent: Bool
    let isHighlighted: Bool
    let onHover: () -> Void
    let onSelect: () -> Void
    let onTogglePinTop: () -> Void
    let onOpenNewWindow: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onRemove: () -> Void

    @StateObject private var hover = LocalState(false)

    var body: some View {
        let info = meta ?? (charCount: 0, relativeTime: L10n.t("刚刚", "Just now"))

        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(note.displayTitle)
                    .font(.custom("PingFang SC", size: 14).weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    if isCurrent {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                        Text(L10n.t("当前", "Current"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(L10n.t("更新于: \(info.relativeTime)", "Updated: \(info.relativeTime)"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Text("•")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary.opacity(0.7))
                    Text(L10n.t("\(info.charCount) 字符", "\(info.charCount) characters"))
                        .font(.custom("PingFang SC", size: 12))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)

                if let snippet, !snippet.isEmpty {
                    Text(NoteContentSearchHelper.highlightedAttributedString(text: snippet, tokens: highlightTokens))
                        .font(.custom("PingFang SC", size: 11.5))
                        .foregroundStyle(.secondary.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 6)

            if hover.value || isHighlighted {
                HStack(spacing: 6) {
                    Button(action: onTogglePinTop) {
                        Image(systemName: note.pinnedToTop ? "pin.slash" : "pin")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.raycastIcon.opacity(0.85))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help(note.pinnedToTop ? L10n.t("移出置顶分组", "Unpin from top") : L10n.t("置顶到顶部", "Pin to top"))

                    Button(action: onOpenNewWindow) {
                        Image(systemName: "uiwindow.split.2x1")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.raycastIcon.opacity(0.85))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("在独立新浮窗中打开", "Open in separate window"))

                    Button(action: onRemove) {
                        Image(systemName: "trash")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.raycastIcon.opacity(0.85))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("取消固定（不删除原文件）", "Unpin (keeps original file)"))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isHighlighted ? Color.raycastPanelHighlightRow : Color.clear)
                .animation(.easeOut(duration: 0.11), value: isHighlighted)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onHover { inside in
            hover.value = inside
            if inside { onHover() }
        }
        .onTapGesture(perform: onSelect)
        .contextMenu {
            Button(note.pinnedToTop ? L10n.t("取消置顶", "Unpin") : L10n.t("置顶笔记", "Pin to Top"), action: onTogglePinTop)
            Button(L10n.t("在新悬浮窗中打开", "Open in New Window"), action: onOpenNewWindow)
            Divider()
            Button(L10n.t("上移", "Move Up"), action: onMoveUp)
            Button(L10n.t("下移", "Move Down"), action: onMoveDown)
            Divider()
            Button(L10n.t("取消固定（保留原文件）", "Unpin (Keep File)"), role: .destructive, action: onRemove)
        }
    }
}

// MARK: - 顶部标题触发的「极简小圆点日历」悬浮卡片（无杂乱数字，点击看新增/完成/计划明细）

private enum CalendarFilterTab: String, CaseIterable, Identifiable {
    case all = "全部"
    case notes = "笔记"
    case added = "新增"
    case completed = "完成"
    var id: String { rawValue }
}

@MainActor
private final class CalendarViewState: ObservableObject {
    @Published var displayMonth: Date
    /// 默认未点击（nil），不弹出任何格子的角标数字；点击某一天后才在该格子左上/右上浮现新增与完成数字
    @Published var clickedDate: Date? = nil
    @Published var filterTab: CalendarFilterTab = .all
    @Published var statsByDay: [String: DayTaskSummary] = [:]
    @Published var expandedNoteIDs: Set<String> = []

    init() {
        self.displayMonth = Date()
    }

    func toggleNoteExpanded(_ noteID: String) {
        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
            if expandedNoteIDs.contains(noteID) {
                expandedNoteIDs.remove(noteID)
            } else {
                expandedNoteIDs.insert(noteID)
            }
        }
    }

    var activeDetailDate: Date {
        clickedDate ?? Date()
    }

    func reload(store: PinnedNotesStore) {
        statsByDay = CalendarStatsEngine.scan(store: store)
    }

    func shiftMonth(by delta: Int) {
        if let next = Calendar.current.date(byAdding: .month, value: delta, to: displayMonth) {
            withAnimation(.easeInOut(duration: 0.18)) {
                displayMonth = next
            }
        }
    }

    func jumpToToday() {
        let now = Date()
        withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
            displayMonth = now
            clickedDate = now
            filterTab = .all
        }
    }
}

private struct CalendarTaskPanel: View {
    @ObservedObject var session: NoteWindowSession
    @ObservedObject var store: PinnedNotesStore
    let onDismiss: () -> Void
    @StateObject private var state = CalendarViewState()

    private var weekdays: [String] {
        L10n.isChinese
            ? ["一", "二", "三", "四", "五", "六", "日"]
            : ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    }
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)

    private var monthHeaderParts: (month: String, year: String) {
        let mFmt = DateFormatter()
        if L10n.isChinese {
            mFmt.dateFormat = "M月"
        } else {
            mFmt.locale = Locale(identifier: "en_US_POSIX")
            mFmt.dateFormat = "MMMM"
        }
        let yFmt = DateFormatter()
        yFmt.dateFormat = L10n.isChinese ? "yyyy年" : "yyyy"
        return (mFmt.string(from: state.displayMonth), yFmt.string(from: state.displayMonth))
    }

    private var monthDays: [Date?] {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2 // 周一起始
        let comps = cal.dateComponents([.year, .month], from: state.displayMonth)
        guard let firstOfMonth = cal.date(from: comps),
              let range = cal.range(of: .day, in: .month, for: firstOfMonth) else {
            return []
        }

        let firstWeekday = cal.component(.weekday, from: firstOfMonth)
        let leadingBlanks = (firstWeekday + 5) % 7
        var cells: [Date?] = Array(repeating: nil, count: leadingBlanks)
        for day in range {
            if let date = cal.date(byAdding: .day, value: day - 1, to: firstOfMonth) {
                cells.append(date)
            }
        }
        return cells
    }

    private var selectedKey: String {
        CalendarStatsEngine.dateKey(from: state.activeDetailDate)
    }

    private var selectedSummary: DayTaskSummary {
        state.statsByDay[selectedKey] ?? DayTaskSummary()
    }

    private var visibleNotes: [CalendarNoteItem] {
        switch state.filterTab {
        case .all, .notes:
            return selectedSummary.notes
        case .added, .completed:
            return []
        }
    }

    private var visibleItems: [CalendarTaskItem] {
        switch state.filterTab {
        case .all:
            return selectedSummary.allItems
        case .notes:
            return []
        case .added:
            return selectedSummary.added + selectedSummary.due
        case .completed:
            return selectedSummary.completed
        }
    }

    private var totalVisibleRows: Int {
        let expandedChangeRows = visibleNotes.reduce(0) { sum, note in
            sum + (state.expandedNoteIDs.contains(note.id) ? note.changes.count : 0)
        }
        return visibleNotes.count + expandedChangeRows + visibleItems.count
    }

    private var selectedDateLabel: String {
        let fmt = DateFormatter()
        if L10n.isChinese {
            fmt.dateFormat = "M月d日"
        } else {
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "MMM d"
        }
        let base = fmt.string(from: state.activeDetailDate)
        if Calendar.current.isDateInToday(state.activeDetailDate) {
            return L10n.t("\(base) · 今天", "\(base) · Today")
        }
        return base
    }

    var body: some View {
        LiquidGlassMenuCard(cornerRadius: 22) {
            VStack(spacing: 0) {
                // 顶行：<  December 2026  >
                HStack {
                    CalendarChevronButton(systemName: "chevron.left") {
                        state.shiftMonth(by: -1)
                    }

                    Spacer()

                    Button {
                        state.jumpToToday()
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if L10n.isChinese {
                                Text(monthHeaderParts.year)
                                    .font(.custom("PingFang SC", size: 13.5).weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.primary.opacity(0.52))
                                Text(monthHeaderParts.month)
                                    .font(.custom("PingFang SC", size: 16.5).weight(.semibold))
                                    .foregroundStyle(Color.primary.opacity(0.94))
                            } else {
                                Text(monthHeaderParts.month)
                                    .font(.custom("PingFang SC", size: 16.5).weight(.semibold))
                                    .foregroundStyle(Color.primary.opacity(0.94))
                                Text(monthHeaderParts.year)
                                    .font(.custom("PingFang SC", size: 13.5).weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.primary.opacity(0.52))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("点击回到今天", "Jump to today"))

                    Spacer()

                    CalendarChevronButton(systemName: "chevron.right") {
                        state.shiftMonth(by: 1)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 13)
                .padding(.bottom, 9)

                // 星期表头
                LazyVGrid(columns: columns, spacing: 4) {
                    ForEach(Array(weekdays.enumerated()), id: \.offset) { _, wd in
                        Text(wd)
                            .font(.custom("PingFang SC", size: 11.5).weight(.semibold))
                            .foregroundStyle(Color.primary.opacity(0.46))
                            .frame(height: 20)
                    }
                }
                .padding(.horizontal, 16)

                Rectangle()
                    .fill(Color.primary.opacity(0.07))
                    .frame(height: 0.5)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)

                // 极简小圆点日期网格（扁平平铺在玻璃层，选中柔和高亮）
                LazyVGrid(columns: columns, spacing: 7) {
                    ForEach(Array(monthDays.enumerated()), id: \.offset) { _, dateOpt in
                        if let date = dateOpt {
                            let key = CalendarStatsEngine.dateKey(from: date)
                            let summary = state.statsByDay[key] ?? DayTaskSummary()
                            let isClicked = state.clickedDate.map { Calendar.current.isDate(date, inSameDayAs: $0) } ?? false
                            CalendarDayCell(
                                date: date,
                                summary: summary,
                                isSelected: isClicked,
                                isToday: Calendar.current.isDateInToday(date)
                            ) {
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.80)) {
                                    if isClicked {
                                        state.clickedDate = nil
                                    } else {
                                        state.clickedDate = date
                                    }
                                    state.filterTab = .all
                                    state.expandedNoteIDs.removeAll()
                                }
                            }
                            .contextMenu {
                                let shortLabel = Self.shortDateLabel(date)
                                Button {
                                    onDismiss()
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                                        session.editorController.applyDueDate(date: key, time: "")
                                    }
                                } label: {
                                    Label(
                                        L10n.t("给当前任务加上日期（\(shortLabel)）", "Assign \(shortLabel) to Current Task"),
                                        systemImage: "calendar.badge.clock"
                                    )
                                }
                                Button {
                                    onDismiss()
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                                        session.editorController.createScheduledTask(date: key, time: "")
                                    }
                                } label: {
                                    Label(
                                        L10n.t("新建 \(shortLabel) 的定时任务", "New Task Due on \(shortLabel)"),
                                        systemImage: "plus.circle"
                                    )
                                }
                            }
                        } else {
                            Color.clear.frame(height: 38)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.horizontal, 12)

                // 选中日期的统计胶囊（可点击筛选）与明细列表
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 5) {
                        Text(selectedDateLabel)
                            .font(.custom("PingFang SC", size: 12.5).weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)

                        Spacer(minLength: 4)

                        // 当天笔记统计（点击可筛选）
                        CalendarStatPill(
                            color: Color(red: 0.90, green: 0.52, blue: 0.10),
                            text: L10n.t("笔记 \(selectedSummary.notes.count)", "Notes \(selectedSummary.notes.count)"),
                            isSelected: state.filterTab == .notes
                        ) {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                state.filterTab = (state.filterTab == .notes) ? .all : .notes
                            }
                        }

                        // 新增统计（含到期计数提示，点击可筛选）
                        CalendarStatPill(
                            color: Color(red: 0.09, green: 0.45, blue: 0.94),
                            text: selectedSummary.due.isEmpty
                                ? L10n.t("新增 \(selectedSummary.added.count)", "Added \(selectedSummary.added.count)")
                                : L10n.t("新增 \(selectedSummary.added.count)·到期 \(selectedSummary.due.count)", "Add \(selectedSummary.added.count)·Due \(selectedSummary.due.count)"),
                            isSelected: state.filterTab == .added
                        ) {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                state.filterTab = (state.filterTab == .added) ? .all : .added
                            }
                        }

                        // 完成统计（点击可筛选）
                        CalendarStatPill(
                            color: Color(red: 0.14, green: 0.72, blue: 0.42),
                            text: L10n.t("完成 \(selectedSummary.completed.count)", "Done \(selectedSummary.completed.count)"),
                            isSelected: state.filterTab == .completed
                        ) {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                state.filterTab = (state.filterTab == .completed) ? .all : .completed
                            }
                        }
                    }

                    if totalVisibleRows == 0 {
                        Text(selectedSummary.hasAny
                             ? L10n.t("该分类下暂无记录", "No items in this filter")
                             : L10n.t("当天暂无笔记或任务记录", "No notes or tasks recorded on this day"))
                            .font(.custom("PingFang SC", size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 3)
                    } else {
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(visibleNotes) { note in
                                    CalendarNotePreviewRow(
                                        item: note,
                                        isExpanded: state.expandedNoteIDs.contains(note.id),
                                        onToggleExpand: {
                                            state.toggleNoteExpanded(note.id)
                                        },
                                        onTapNote: {
                                            openFromCalendar(url: note.sourceURL, targetTask: nil, targetLine: nil)
                                        },
                                        onTapChange: { change in
                                            openFromCalendar(url: change.sourceURL, targetTask: nil, targetLine: change)
                                        }
                                    )
                                }
                                ForEach(visibleItems) { item in
                                    CalendarTaskPreviewRow(item: item) {
                                        openFromCalendar(url: item.sourceURL, targetTask: item, targetLine: nil)
                                    }
                                }
                            }
                        }
                        .frame(height: min(CGFloat(totalVisibleRows) * 30, 224))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .frame(maxWidth: 344)
        }
        .onAppear {
            state.reload(store: store)
        }
    }

    private static func shortDateLabel(_ date: Date) -> String {
        let fmt = DateFormatter()
        if L10n.isChinese {
            fmt.dateFormat = "M月d日"
        } else {
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "MMM d"
        }
        return fmt.string(from: date)
    }

    private func openFromCalendar(
        url: URL,
        targetTask: CalendarTaskItem?,
        targetLine: CalendarNoteChangeItem?
    ) {
        session.openFromCalendar(url: url, targetTask: targetTask, targetLine: targetLine)
        onDismiss()
    }
}

private struct CalendarChevronButton: View {
    let systemName: String
    let action: () -> Void
    @StateObject private var hover = LocalState(false)

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(hover.value ? 0.92 : 0.62))
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(hover.value ? Color.primary.opacity(0.08) : Color.clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                hover.value = hovering
            }
        }
    }
}

private struct CalendarStatPill: View {
    let color: Color
    let text: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Circle()
                    .fill(color)
                    .frame(width: 5.5, height: 5.5)
                Text(text)
                    .font(.custom("PingFang SC", size: 11).weight(.medium))
                    .foregroundStyle(isSelected ? Color.white : color)
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(
                Capsule().fill(isSelected ? color : color.opacity(0.11))
            )
        }
        .buttonStyle(.plain)
    }
}

private struct CalendarDayCell: View {
    let date: Date
    let summary: DayTaskSummary
    let isSelected: Bool
    let isToday: Bool
    let action: () -> Void
    @StateObject private var hover = LocalState(false)

    private var dayNumber: String {
        "\(Calendar.current.component(.day, from: date))"
    }

    private var isPast: Bool {
        let startOfToday = Calendar.current.startOfDay(for: Date())
        return date < startOfToday
    }

    private var addedTotal: Int {
        summary.added.count + summary.due.count
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                VStack(spacing: 4) {
                    Text(dayNumber)
                        .font(.custom("PingFang SC", size: 14.5).weight(isToday || isSelected ? .semibold : .regular))
                        .foregroundStyle(
                            isSelected
                                ? Color.accentColor
                                : (isToday ? Color.primary : (isPast && !summary.hasAny ? Color.secondary.opacity(0.60) : Color.primary.opacity(0.88)))
                        )

                    // 极简小圆点指示：橙点 = 有笔记，蓝点 = 有新增/到期，绿点 = 有完成
                    HStack(spacing: 3) {
                        if summary.hasNotes {
                            Circle()
                                .fill(Color(red: 0.90, green: 0.52, blue: 0.10))
                                .frame(width: 4.5, height: 4.5)
                        }
                        if summary.hasAddedOrDue {
                            Circle()
                                .fill(Color(red: 0.14, green: 0.50, blue: 0.96))
                                .frame(width: 4.5, height: 4.5)
                        }
                        if summary.hasCompleted {
                            Circle()
                                .fill(Color(red: 0.15, green: 0.74, blue: 0.43))
                                .frame(width: 4.5, height: 4.5)
                        }
                    }
                    .frame(height: 5)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(cellBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.accentColor.opacity(0.45) : Color.clear,
                            lineWidth: 1.0
                        )
                )

                // 左上角柔和新增数字角标（默认关闭，仅点击选中且 > 0 时轻盈弹出）
                if isSelected && addedTotal > 0 {
                    DayCornerBadge(
                        count: addedTotal,
                        textColor: Color.calendarAddedBadgeText,
                        fillColor: Color.calendarAddedBadgeFill
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .offset(x: -4, y: -5)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
                }

                // 右上角柔和完成数字角标（默认关闭，仅点击选中且 > 0 时轻盈弹出）
                if isSelected && summary.completed.count > 0 {
                    DayCornerBadge(
                        count: summary.completed.count,
                        textColor: Color.calendarDoneBadgeText,
                        fillColor: Color.calendarDoneBadgeFill
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .offset(x: 4, y: -5)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .zIndex(isSelected ? 10 : 0)
        .onHover { hover.value = $0 }
    }

    private var cellBackground: Color {
        if isSelected {
            return Color.accentColor.opacity(0.14)
        }
        if isToday {
            return Color.primary.opacity(0.075)
        }
        if hover.value {
            return Color.primary.opacity(0.055)
        }
        return Color.clear
    }
}

private struct DayCornerBadge: View {
    let count: Int
    let textColor: Color
    let fillColor: Color

    var body: some View {
        Text("\(count)")
            .font(.custom("PingFang SC", size: 9.5).weight(.semibold))
            .foregroundStyle(textColor)
            .frame(minWidth: 15, minHeight: 15)
            .padding(.horizontal, count >= 10 ? 3 : 0)
            .background(
                Capsule()
                    .fill(fillColor)
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.calendarBadgeBorder, lineWidth: 1.0)
            )
            .shadow(color: Color.black.opacity(0.09), radius: 2, x: 0, y: 1)
    }
}

private struct CalendarNotePreviewRow: View {
    let item: CalendarNoteItem
    let isExpanded: Bool
    let onToggleExpand: () -> Void
    let onTapNote: () -> Void
    let onTapChange: (CalendarNoteChangeItem) -> Void
    @StateObject private var hover = LocalState(false)
    @StateObject private var toggleHover = LocalState(false)

    private var timeLabel: String {
        guard item.activityDate != .distantPast else { return "" }
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        return fmt.string(from: item.activityDate)
    }

    private var hasChanges: Bool {
        !item.changes.isEmpty
    }

    var body: some View {
        let badgeColor = Color(red: 0.90, green: 0.52, blue: 0.10)

        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Button(action: onTapNote) {
                    HStack(spacing: 7) {
                        Text(L10n.t("笔记", "Note"))
                            .font(.custom("PingFang SC", size: 10).weight(.semibold))
                            .foregroundStyle(badgeColor)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                    .fill(badgeColor.opacity(0.13))
                            )

                        Text(item.title)
                            .font(.custom("PingFang SC", size: 12.5).weight(.medium))
                            .foregroundStyle(Color.primary.opacity(0.92))
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if !hasChanges && !item.preview.isEmpty {
                            Text(item.preview)
                                .font(.custom("PingFang SC", size: 11.5))
                                .foregroundStyle(.secondary.opacity(0.82))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        Spacer(minLength: 2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if hasChanges {
                    Button(action: onToggleExpand) {
                        HStack(spacing: 3) {
                            Text(L10n.t("\(item.changes.count) 条改动", "\(item.changes.count) edits"))
                                .font(.custom("PingFang SC", size: 10).weight(.medium))
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8, weight: .semibold))
                        }
                        .foregroundStyle(badgeColor.opacity(isExpanded || toggleHover.value ? 0.98 : 0.85))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(badgeColor.opacity(isExpanded ? 0.16 : (toggleHover.value ? 0.14 : 0.09)))
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .onHover { toggleHover.value = $0 }
                }

                if !timeLabel.isEmpty {
                    Text(timeLabel)
                        .font(.custom("PingFang SC", size: 10.5))
                        .foregroundStyle(.secondary.opacity(0.75))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(hover.value ? Color.primary.opacity(0.06) : Color.clear)
            )
            .onHover { hover.value = $0 }

            if hasChanges && isExpanded {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(item.changes) { change in
                        CalendarNoteChangeSubRow(change: change) {
                            onTapChange(change)
                        }
                    }
                }
                .padding(.leading, 14)
                .overlay(
                    Rectangle()
                        .fill(Color.primary.opacity(0.09))
                        .frame(width: 1)
                        .padding(.vertical, 3),
                    alignment: .leading
                )
                .padding(.leading, 10)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

private struct CalendarNoteChangeSubRow: View {
    let change: CalendarNoteChangeItem
    let onTap: () -> Void
    @StateObject private var hover = LocalState(false)

    private var badgeInfo: (text: String, color: Color) {
        switch change.kind {
        case .added:
            return (L10n.t("新增", "Add"), Color(red: 0.09, green: 0.45, blue: 0.94))
        case .modified:
            return (L10n.t("更改", "Edit"), Color(red: 0.90, green: 0.52, blue: 0.10))
        }
    }

    var body: some View {
        let badge = badgeInfo

        Button(action: onTap) {
            HStack(spacing: 6) {
                Text(badge.text)
                    .font(.custom("PingFang SC", size: 9.5).weight(.semibold))
                    .foregroundStyle(badge.color)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(badge.color.opacity(0.11))
                    )

                Text(change.text)
                    .font(.custom("PingFang SC", size: 11.5))
                    .foregroundStyle(Color.primary.opacity(0.84))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 2)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3.5)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hover.value ? Color.primary.opacity(0.06) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { hover.value = $0 }
    }
}

private struct CalendarTaskPreviewRow: View {
    let item: CalendarTaskItem
    let onTap: () -> Void
    @StateObject private var hover = LocalState(false)

    private var badgeInfo: (text: String, color: Color) {
        switch item.kind {
        case .completed:
            return (L10n.t("完成", "Done"), Color(red: 0.14, green: 0.72, blue: 0.42))
        case .added:
            return item.isCompleted
                ? (L10n.t("已完", "Done"), Color(red: 0.14, green: 0.72, blue: 0.42))
                : (L10n.t("新增", "Added"), Color(red: 0.09, green: 0.45, blue: 0.94))
        case .due:
            if item.isCompleted {
                let shortDate = item.completedDate.map { String($0.suffix(5)) } ?? ""
                return (shortDate.isEmpty ? L10n.t("已完", "Done") : L10n.t("已完 \(shortDate)", "Done \(shortDate)"), Color(red: 0.14, green: 0.72, blue: 0.42))
            }
            if let dueTime = item.dueTime, !dueTime.isEmpty {
                return (dueTime, Color(red: 0.90, green: 0.52, blue: 0.10))
            }
            return (L10n.t("到期", "Due"), Color(red: 0.90, green: 0.52, blue: 0.10))
        }
    }

    var body: some View {
        let badge = badgeInfo

        Button(action: onTap) {
            HStack(spacing: 7) {
                Text(badge.text)
                    .font(.custom("PingFang SC", size: 10).weight(.semibold))
                    .foregroundStyle(badge.color)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(badge.color.opacity(0.12))
                    )

                Text(item.text)
                    .font(.custom("PingFang SC", size: 12.5))
                    .foregroundStyle(item.isCompleted ? Color.secondary : Color.primary.opacity(0.90))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Text(item.sourceTitle)
                    .font(.custom("PingFang SC", size: 10.5))
                    .foregroundStyle(.secondary.opacity(0.85))
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4.5)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(hover.value ? Color.primary.opacity(0.06) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { hover.value = $0 }
    }
}

// MARK: - 快捷键录制器

@MainActor
private final class HotkeyMonitorBox: ObservableObject {
    nonisolated(unsafe) var monitor: Any?
    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}

struct HotkeyRecorderButton: View {
    @Binding var config: HotkeyConfig
    @Binding var isRecording: Bool
    @ObservedObject private var store = PinnedNotesStore.shared
    @StateObject private var monitorBox = HotkeyMonitorBox()
    @StateObject private var invalidHint = LocalState(false)

    var body: some View {
        HStack(spacing: 6) {
            if !isRecording && store.hotkeyRegistrationFailed {
                Text(L10n.t("已被占用", "Conflict"))
                    .font(.custom("PingFang SC", size: 10.5).weight(.medium))
                    .foregroundStyle(Color(red: 0.90, green: 0.32, blue: 0.24))
            } else if isRecording && invalidHint.value {
                Text(L10n.t("需含 ⌘/⌥/⌃", "Use ⌘/⌥/⌃"))
                    .font(.custom("PingFang SC", size: 10.5).weight(.medium))
                    .foregroundStyle(Color(red: 0.90, green: 0.50, blue: 0.12))
            }

            Button {
                if isRecording {
                    cancelRecording()
                } else {
                    startRecording()
                }
            } label: {
                Text(isRecording ? L10n.t("请按组合键…", "Press shortcut…") : config.displayString)
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundStyle(isRecording ? Color.accentColor : Color.primary.opacity(0.84))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(
                        Capsule()
                            .fill(
                                isRecording
                                    ? Color.accentColor.opacity(0.16)
                                    : (store.hotkeyRegistrationFailed ? Color(red: 0.90, green: 0.32, blue: 0.24).opacity(0.12) : Color.primary.opacity(0.065))
                            )
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isRecording
                                    ? Color.accentColor.opacity(0.75)
                                    : (store.hotkeyRegistrationFailed ? Color(red: 0.90, green: 0.32, blue: 0.24).opacity(0.65) : Color.clear),
                                lineWidth: 0.85
                            )
                    )
            }
            .buttonStyle(.plain)
        }
        .onDisappear { cancelRecording() }
    }

    private func startRecording() {
        isRecording = true
        invalidHint.value = false
        // 临时挂起当前全局热键，防止用户按下原快捷键时直接隐藏窗口
        HotkeyManager.shared.suspend()
        monitorBox.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                cancelRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let hasPrimaryModifier = flags.contains(.command) || flags.contains(.option) || flags.contains(.control)
            guard hasPrimaryModifier else {
                // 禁止单 Shift + 字母导致全系统无法输入大写字母
                invalidHint.value = true
                return nil
            }
            var carbonMods: UInt32 = 0
            if flags.contains(.command) { carbonMods |= UInt32(cmdKey) }
            if flags.contains(.option) { carbonMods |= UInt32(optionKey) }
            if flags.contains(.control) { carbonMods |= UInt32(controlKey) }
            if flags.contains(.shift) { carbonMods |= UInt32(shiftKey) }

            let nextConfig = HotkeyConfig(keyCode: UInt32(event.keyCode), modifiers: carbonMods)
            stopMonitorOnly()
            if nextConfig == config {
                store.hotkeyRegistrationFailed = !HotkeyManager.shared.resume()
            } else {
                config = nextConfig
            }
            return nil
        }
    }

    private func cancelRecording() {
        let wasRecording = isRecording
        stopMonitorOnly()
        if wasRecording {
            store.hotkeyRegistrationFailed = !HotkeyManager.shared.resume()
        }
    }

    private func stopMonitorOnly() {
        isRecording = false
        invalidHint.value = false
        if let monitor = monitorBox.monitor {
            NSEvent.removeMonitor(monitor)
            monitorBox.monitor = nil
        }
    }
}

// MARK: - 插入链接原生 Liquid Glass 弹卡

private struct LinkInsertSheet: View {
    @StateObject private var urlState: LocalState<String>
    let onConfirm: (String) -> Void
    let onCancel: () -> Void

    init(initialURL: String, onConfirm: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        _urlState = StateObject(wrappedValue: LocalState(initialURL))
        self.onConfirm = onConfirm
        self.onCancel = onCancel
    }

    var body: some View {
        LiquidGlassMenuCard(cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 7) {
                    Image(systemName: "link")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(L10n.t("插入链接", "Insert Link"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                }

                AutoFocusSearchField(
                    placeholder: "https://example.com",
                    text: $urlState.value,
                    onMoveUp: {},
                    onMoveDown: {},
                    onSubmit: submit,
                    onCancel: onCancel
                )
                .frame(height: 22)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                )

                HStack(spacing: 8) {
                    Spacer()
                    Button(action: onCancel) {
                        Text(L10n.t("取消", "Cancel"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.72))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button(action: submit) {
                        Text(L10n.t("确定", "Insert"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.accentColor))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
            .frame(width: 312)
        }
    }

    private func submit() {
        let trimmed = urlState.value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            onConfirm("")
        } else if trimmed.contains("://") {
            onConfirm(trimmed)
        } else {
            onConfirm("https://\(trimmed)")
        }
    }
}

// MARK: - 重命名笔记原生 Liquid Glass 弹卡（同步更新 Obsidian 仓库双链）

private struct RenameNoteSheet: View {
    @StateObject private var titleState: LocalState<String>
    let errorMessage: String?
    let onConfirm: (String) -> Void
    let onCancel: () -> Void

    init(initialTitle: String, errorMessage: String?, onConfirm: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        _titleState = StateObject(wrappedValue: LocalState(initialTitle))
        self.errorMessage = errorMessage
        self.onConfirm = onConfirm
        self.onCancel = onCancel
    }

    var body: some View {
        LiquidGlassMenuCard(cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 7) {
                    Image(systemName: "pencil")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(L10n.t("重命名笔记", "Rename Note"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                }

                Text(L10n.t("将同步重命名本地 Markdown 文件，并自动更新 Obsidian 仓库中的双链引用。", "Renames the Markdown file and updates wikilinks across your Obsidian vault."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.primary.opacity(0.56))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)

                AutoFocusSearchField(
                    placeholder: L10n.t("输入新文件名", "Enter new note name"),
                    text: $titleState.value,
                    onMoveUp: {},
                    onMoveDown: {},
                    onSubmit: { onConfirm(titleState.value) },
                    onCancel: onCancel
                )
                .frame(height: 22)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                )

                if let errorMessage, !errorMessage.isEmpty {
                    Text(errorMessage)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color(red: 0.88, green: 0.25, blue: 0.22))
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Spacer()
                    Button(action: onCancel) {
                        Text(L10n.t("取消", "Cancel"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.72))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        onConfirm(titleState.value)
                    } label: {
                        Text(L10n.t("重命名", "Rename"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.accentColor))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
            .frame(width: 326)
        }
    }
}

// MARK: - 原生 Liquid Glass「软件自动更新」卡片（完整中文更新说明 + 一键下载安装）

private struct UpdateOverlayPanel: View {
    @ObservedObject var updater: UpdateManager
    let onDismiss: () -> Void

    var body: some View {
        LiquidGlassMenuCard(cornerRadius: 22) {
            VStack(alignment: .leading, spacing: 0) {
                // 顶部标题栏
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.accentColor.opacity(0.14))
                            .frame(width: 30, height: 30)
                        Image(systemName: headerSymbol)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(headerIconColor)
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        Text(headerTitle)
                            .font(.custom("PingFang SC", size: 14.5).weight(.semibold))
                            .foregroundStyle(.primary)
                        if let subtitle = headerSubtitle {
                            Text(subtitle)
                                .font(.custom("PingFang SC", size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer(minLength: 8)

                    Button {
                        if case .available = updater.phase {
                            updater.remindLater()
                        }
                        onDismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color.primary.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("关闭", "Close"))
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 12)

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.horizontal, 10)

                contentBody
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.horizontal, 10)

                // 底部自动检查开关 + 版本号
                HStack {
                    Toggle(isOn: $updater.autoCheckEnabled) {
                        Text(L10n.t("自动检查 GitHub 新版本", "Automatically check for updates"))
                            .font(.custom("PingFang SC", size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .toggleStyle(.checkbox)
                    .controlSize(.small)

                    Spacer()

                    Text("v\(updater.currentVersion)")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary.opacity(0.8))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
            }
            .frame(maxWidth: 356)
        }
    }

    private var headerSymbol: String {
        switch updater.phase {
        case .upToDate:
            return "checkmark.circle.fill"
        case .failed:
            return "exclamationmark.triangle.fill"
        default:
            return "arrow.down.circle.fill"
        }
    }

    private var headerIconColor: Color {
        switch updater.phase {
        case .upToDate:
            return Color(red: 0.14, green: 0.72, blue: 0.42)
        case .failed:
            return Color(red: 0.90, green: 0.45, blue: 0.14)
        default:
            return Color.accentColor
        }
    }

    private var headerTitle: String {
        switch updater.phase {
        case .checking:
            return L10n.t("正在检查更新", "Checking for Updates")
        case .upToDate:
            return L10n.t("已是最新版本", "You're Up to Date")
        case .available, .downloading, .installing:
            return L10n.t("发现新版本", "Update Available")
        case .failed:
            return L10n.t("检查更新遇到问题", "Update Check Failed")
        case .idle:
            return L10n.t("软件更新", "Software Update")
        }
    }

    private var headerSubtitle: String? {
        if let release = updater.phase.release ?? updater.availableRelease {
            var parts: [String] = []
            if let date = release.formattedPublishedDate {
                parts.append(date)
            }
            if let size = release.formattedFileSize {
                parts.append(size)
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        return nil
    }

    @ViewBuilder
    private var contentBody: some View {
        switch updater.phase {
        case .idle, .checking:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.t("正在从 GitHub 获取最新版本信息…", "Fetching latest release from GitHub…"))
                    .font(.custom("PingFang SC", size: 13))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)

        case .upToDate:
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.t(
                    "当前安装的 Obsidian Notes v\(updater.currentVersion) 已经是 GitHub 上的最新版本。",
                    "Obsidian Notes v\(updater.currentVersion) is currently the latest version available."
                ))
                .font(.custom("PingFang SC", size: 13))
                .foregroundStyle(.primary.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button {
                        updater.openReleasePage()
                    } label: {
                        Text(L10n.t("查看发布历史", "View Releases"))
                            .font(.custom("PingFang SC", size: 12.5).weight(.medium))
                            .foregroundStyle(.primary.opacity(0.82))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        onDismiss()
                    } label: {
                        Text(L10n.t("知道了", "Done"))
                            .font(.custom("PingFang SC", size: 12.5).weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor))
                    }
                    .buttonStyle(.plain)
                }
            }

        case .failed(let message):
            VStack(alignment: .leading, spacing: 12) {
                Text(message)
                    .font(.custom("PingFang SC", size: 13))
                    .foregroundStyle(.primary.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button {
                        updater.openReleasePage()
                    } label: {
                        Text(L10n.t("前往 GitHub", "Open GitHub"))
                            .font(.custom("PingFang SC", size: 12.5).weight(.medium))
                            .foregroundStyle(.primary.opacity(0.82))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        updater.checkForUpdates(userInitiated: true)
                    } label: {
                        Text(L10n.t("重试", "Retry"))
                            .font(.custom("PingFang SC", size: 12.5).weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor))
                    }
                    .buttonStyle(.plain)
                }
            }

        case .available(let release):
            releaseDetailsView(release: release, progressInfo: nil, installStatus: nil)

        case .downloading(let release, let progress, let received, let total):
            releaseDetailsView(release: release, progressInfo: (progress, received, total), installStatus: nil)

        case .installing(let release, let statusText):
            releaseDetailsView(release: release, progressInfo: nil, installStatus: statusText)
        }
    }

    @ViewBuilder
    private func releaseDetailsView(
        release: AppReleaseInfo,
        progressInfo: (progress: Double, received: Int64, total: Int64)?,
        installStatus: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            // 版本对比胶囊：当前 v0.6.5 → 最新 v0.7.0
            HStack(spacing: 7) {
                Text("v\(updater.currentVersion)")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))

                Image(systemName: "arrow.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Text("v\(release.version)")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.accentColor.opacity(0.13)))

                Spacer()
            }

            // 完整中文更新日志区（支持 Markdown 标题/列表/加粗/代码，可滚动）
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("更新内容", "What's New"))
                    .font(.custom("PingFang SC", size: 12).weight(.semibold))
                    .foregroundStyle(.secondary)

                ScrollView(.vertical, showsIndicators: true) {
                    UpdateReleaseNotesView(markdown: release.localizedNotes)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(11)
                }
                .frame(maxHeight: 224)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.primary.opacity(0.045))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.7)
                )
            }

            // 下载进度或安装状态
            if let info = progressInfo {
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(value: info.progress)
                        .progressViewStyle(.linear)
                        .tint(Color.accentColor)

                    HStack {
                        let pct = Int(round(info.progress * 100))
                        Text(L10n.t("正在下载更新包… \(pct)%", "Downloading update… \(pct)%"))
                            .font(.custom("PingFang SC", size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if info.total > 0 {
                            let recvMB = Double(info.received) / (1024.0 * 1024.0)
                            let totMB = Double(info.total) / (1024.0 * 1024.0)
                            Text(String(format: "%.1f / %.1f MB", recvMB, totMB))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.top, 2)
            } else if let status = installStatus {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(status)
                        .font(.custom("PingFang SC", size: 12))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }

            // 底部按钮组
            if progressInfo != nil {
                HStack {
                    Button {
                        updater.openReleasePage()
                    } label: {
                        Text(L10n.t("查看 GitHub", "View GitHub"))
                            .font(.custom("PingFang SC", size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        updater.cancelDownloadIfNeeded()
                    } label: {
                        Text(L10n.t("取消下载", "Cancel"))
                            .font(.custom("PingFang SC", size: 12.5).weight(.medium))
                            .foregroundStyle(.primary.opacity(0.85))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                }
            } else if installStatus == nil {
                VStack(spacing: 8) {
                    Button {
                        updater.startDownloadAndInstall()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: release.dmgDownloadURL != nil ? "arrow.down.circle.fill" : "safari")
                                .font(.system(size: 13, weight: .semibold))
                            Text(
                                release.dmgDownloadURL != nil
                                    ? L10n.t("立即更新并重启", "Update & Restart")
                                    : L10n.t("前往 GitHub 下载新版", "Download on GitHub")
                            )
                            .font(.custom("PingFang SC", size: 13).weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor))
                    }
                    .buttonStyle(.plain)

                    HStack(spacing: 0) {
                        Button {
                            updater.openReleasePage()
                        } label: {
                            Text(L10n.t("查看 GitHub", "GitHub"))
                                .font(.custom("PingFang SC", size: 11.5).weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 3)
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        Button {
                            updater.skipCurrentAvailableVersion()
                            onDismiss()
                        } label: {
                            Text(L10n.t("跳过此版本", "Skip Version"))
                                .font(.custom("PingFang SC", size: 11.5))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 3)
                        }
                        .buttonStyle(.plain)

                        Text("·")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary.opacity(0.5))
                            .padding(.horizontal, 8)

                        Button {
                            updater.remindLater()
                            onDismiss()
                        } label: {
                            Text(L10n.t("稍后提醒", "Remind Later"))
                                .font(.custom("PingFang SC", size: 11.5).weight(.medium))
                                .foregroundStyle(.primary.opacity(0.78))
                                .padding(.vertical, 3)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 2)
                }
            }
        }
    }
}

/// 轻量中文 Markdown 更新日志渲染器（支持标题、列表、加粗、行内代码、分割线）
private struct UpdateReleaseNotesView: View {
    let markdown: String

    private enum Block: Identifiable {
        case heading(id: Int, level: Int, text: String)
        case bullet(id: Int, text: String)
        case divider(id: Int)
        case paragraph(id: Int, text: String)

        var id: Int {
            switch self {
            case .heading(let id, _, _), .bullet(let id, _), .divider(let id), .paragraph(let id, _):
                return id
            }
        }
    }

    private var blocks: [Block] {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return [
                .paragraph(
                    id: 0,
                    text: L10n.t("本次版本包含功能优化与体验改进，详细记录可点击下方「查看 GitHub」。", "This release includes improvements and bug fixes. See GitHub for full details.")
                )
            ]
        }

        let lines = trimmed.components(separatedBy: .newlines)
        var result: [Block] = []
        for (idx, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line == "---" || line == "***" {
                result.append(.divider(id: idx))
            } else if line.hasPrefix("### ") {
                result.append(.heading(id: idx, level: 3, text: String(line.dropFirst(4))))
            } else if line.hasPrefix("## ") {
                result.append(.heading(id: idx, level: 2, text: String(line.dropFirst(3))))
            } else if line.hasPrefix("# ") {
                result.append(.heading(id: idx, level: 1, text: String(line.dropFirst(2))))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                result.append(.bullet(id: idx, text: String(line.dropFirst(2))))
            } else {
                result.append(.paragraph(id: idx, text: line))
            }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(blocks) { block in
                switch block {
                case .heading(_, let level, let text):
                    Text(inlineMarkdown(text))
                        .font(.custom("PingFang SC", size: level <= 2 ? 13.5 : 12.5).weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.top, 3)

                case .bullet(_, let text):
                    HStack(alignment: .top, spacing: 7) {
                        Circle()
                            .fill(Color.accentColor.opacity(0.85))
                            .frame(width: 4.5, height: 4.5)
                            .padding(.top, 6)
                        Text(inlineMarkdown(text))
                            .font(.custom("PingFang SC", size: 12.5))
                            .foregroundStyle(.primary.opacity(0.88))
                            .lineSpacing(2.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                case .divider:
                    Divider().opacity(0.35).padding(.vertical, 2)

                case .paragraph(_, let text):
                    Text(inlineMarkdown(text))
                        .font(.custom("PingFang SC", size: 12.5))
                        .foregroundStyle(.primary.opacity(0.86))
                        .lineSpacing(2.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func inlineMarkdown(_ text: String) -> AttributedString {
        if let parsed = try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return parsed
        }
        return AttributedString(text)
    }
}

// MARK: - ⌘F 页内悬浮液态玻璃查找栏（1:1 对标 Raycast Notes 胶囊视觉与交互）

private struct FindBarTextField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let focusToken: Int
    var onSubmit: () -> Void
    var onShiftSubmit: (() -> Void)? = nil
    var onTab: (() -> Void)? = nil
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.placeholderString = placeholder
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 13.8, weight: .regular)
        field.textColor = .labelColor
        field.lineBreakMode = .byTruncatingHead
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        field.stringValue = text
        context.coordinator.lastFocusToken = focusToken
        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
            if !field.stringValue.isEmpty {
                field.selectText(nil)
            }
        }
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.placeholderString != placeholder {
            nsView.placeholderString = placeholder
        }
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
                if !nsView.stringValue.isEmpty {
                    nsView.selectText(nil)
                }
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: FindBarTextField
        var lastFocusToken: Int = -1

        init(parent: FindBarTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if textView.hasMarkedText() {
                return false
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                let isShift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
                if isShift, let onShiftSubmit = parent.onShiftSubmit {
                    onShiftSubmit()
                } else {
                    parent.onSubmit()
                }
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onCancel()
                return true
            }
            if (commandSelector == #selector(NSResponder.insertTab(_:)) ||
                commandSelector == #selector(NSResponder.insertBacktab(_:))),
               let onTab = parent.onTab {
                onTab()
                return true
            }
            return false
        }
    }
}

private struct FindBarCircleButton: View {
    let systemName: String
    let isDisabled: Bool
    let helpText: String
    let action: () -> Void
    @StateObject private var hover = LocalState(false)

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16.5, weight: .regular))
                .foregroundStyle(
                    Color.primary.opacity(
                        isDisabled ? 0.24 : (hover.value ? 0.86 : 0.58)
                    )
                )
                .frame(width: 22, height: 22)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.11)) {
                hover.value = hovering
            }
        }
        .help(helpText)
    }
}

private struct FindBarTextActionButton: View {
    let title: String
    let isDisabled: Bool
    let action: () -> Void
    @StateObject private var hover = LocalState(false)

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.custom("PingFang SC", size: 11.5).weight(.medium))
                .foregroundStyle(Color.primary.opacity(isDisabled ? 0.30 : (hover.value ? 0.96 : 0.78)))
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(
                    Capsule()
                        .fill(Color.primary.opacity(isDisabled ? 0.04 : (hover.value ? 0.13 : 0.075)))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.11)) {
                hover.value = hovering
            }
        }
    }
}

private struct EditorFindBarView: View {
    @Binding var query: String
    @Binding var replaceText: String
    @Binding var isReplaceExpanded: Bool
    let findFocusToken: Int
    let replaceFocusToken: Int
    let findState: EditorFindState
    let onQueryChanged: (String) -> Void
    let onFindPrevious: () -> Void
    let onFindNext: () -> Void
    let onReplaceCurrent: () -> Void
    let onReplaceAll: () -> Void
    let onFocusFind: () -> Void
    let onFocusReplace: () -> Void
    let onClose: () -> Void

    @StateObject private var chevronHover = LocalState(false)

    private var hasMatches: Bool {
        findState.totalMatches > 0
    }

    var body: some View {
        VStack(spacing: 0) {
            // 第一行：> 展开按钮 + 查找输入框 + 1/138 计数 + 圆形 ←/→ + 分隔线 + 圆形 ×
            HStack(spacing: 6) {
                Button {
                    withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
                        isReplaceExpanded.toggle()
                    }
                    if isReplaceExpanded {
                        onFocusReplace()
                    } else {
                        onFocusFind()
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(chevronHover.value ? 0.82 : 0.50))
                        .rotationEffect(.degrees(isReplaceExpanded ? 90 : 0))
                        .frame(width: 24, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    withAnimation(.easeOut(duration: 0.11)) {
                        chevronHover.value = hovering
                    }
                }
                .help(L10n.t("展开 / 收起替换", "Toggle Replace"))

                FindBarTextField(
                    placeholder: L10n.t("查找…", "Find…"),
                    text: $query,
                    focusToken: findFocusToken,
                    onSubmit: {
                        if hasMatches { onFindNext() }
                    },
                    onShiftSubmit: {
                        if hasMatches { onFindPrevious() }
                    },
                    onTab: isReplaceExpanded ? { onFocusReplace() } : nil,
                    onCancel: onClose
                )
                .frame(maxWidth: .infinity)
                .frame(height: 18)
                .onChange(of: query) { _, newValue in
                    onQueryChanged(newValue)
                }

                if !query.isEmpty {
                    Text(findState.displayText)
                        .font(.system(size: 13, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(Color.primary.opacity(hasMatches ? 0.58 : 0.34))
                        .fixedSize()
                        .padding(.trailing, 2)
                }

                HStack(spacing: 3) {
                    FindBarCircleButton(
                        systemName: "arrow.left.circle.fill",
                        isDisabled: !hasMatches,
                        helpText: L10n.t("上一处匹配", "Previous Match"),
                        action: onFindPrevious
                    )

                    FindBarCircleButton(
                        systemName: "arrow.right.circle.fill",
                        isDisabled: !hasMatches,
                        helpText: L10n.t("下一处匹配", "Next Match"),
                        action: onFindNext
                    )
                }

                Rectangle()
                    .fill(Color.primary.opacity(0.14))
                    .frame(width: 1, height: 15)
                    .padding(.horizontal, 2)

                FindBarCircleButton(
                    systemName: "xmark.circle.fill",
                    isDisabled: false,
                    helpText: L10n.t("关闭查找 (Esc)", "Close Find (Esc)"),
                    action: onClose
                )
            }
            .padding(.leading, 8)
            .padding(.trailing, 10)
            .frame(height: 40)

            // 第二行（可选展开）：替换输入框 + 替换 / 全部 胶囊按钮
            if isReplaceExpanded {
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.75)
                    .padding(.horizontal, 12)

                HStack(spacing: 6) {
                    Image(systemName: "arrow.2.squarepath")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.38))
                        .frame(width: 24, height: 28)

                    FindBarTextField(
                        placeholder: L10n.t("替换为…", "Replace with…"),
                        text: $replaceText,
                        focusToken: replaceFocusToken,
                        onSubmit: {
                            if hasMatches { onReplaceCurrent() }
                        },
                        onTab: { onFocusFind() },
                        onCancel: onClose
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: 18)

                    HStack(spacing: 5) {
                        FindBarTextActionButton(
                            title: L10n.t("替换", "Replace"),
                            isDisabled: !hasMatches,
                            action: onReplaceCurrent
                        )
                        FindBarTextActionButton(
                            title: L10n.t("全部", "All"),
                            isDisabled: !hasMatches,
                            action: onReplaceAll
                        )
                    }
                }
                .padding(.leading, 8)
                .padding(.trailing, 10)
                .frame(height: 38)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .modifier(FindBarGlassSurface(cornerRadius: 20))
    }
}
