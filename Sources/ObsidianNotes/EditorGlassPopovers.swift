import AppKit
import Carbon
import SwiftUI

// MARK: - 通用原生 Liquid Glass 材质辅助（macOS 26+ 原生 .glassEffect；macOS 14–15 高透毛玻璃降级）

private struct NativeGlassFallbackBlur: NSViewRepresentable {
    var cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .withinWindow
        view.state = .active
        view.isEmphasized = false
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.layer?.cornerRadius = cornerRadius
        nsView.layer?.cornerCurve = .continuous
    }
}

private struct EditorGlassCapsuleModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: .capsule)
                .background(
                    FloatingCardOuterShadow(
                        isCapsule: true,
                        ambientOpacity: 0.16,
                        ambientRadius: 14,
                        ambientOffsetY: 5,
                        contactOpacity: 0.06,
                        contactRadius: 2.5,
                        contactOffsetY: 1
                    )
                    .allowsHitTesting(false)
                )
        } else {
            content
                .background(
                    ZStack {
                        NativeGlassFallbackBlur(cornerRadius: 20)
                        Capsule()
                            .fill(Color(nsColor: NSColor(name: nil) { appearance in
                                if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                                    return NSColor(calibratedRed: 0.16, green: 0.16, blue: 0.18, alpha: 0.50)
                                } else {
                                    return NSColor(calibratedRed: 0.98, green: 0.985, blue: 0.995, alpha: 0.44)
                                }
                            }))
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
                    .overlay(Capsule().strokeBorder(Color.raycastCapsuleBorder, lineWidth: 0.65))
                    .shadow(color: Color.black.opacity(0.14), radius: 14, x: 0, y: 5)
                    .shadow(color: Color.black.opacity(0.05), radius: 2, x: 0, y: 1)
                )
        }
    }
}

private struct EditorGlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 18

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius, style: .continuous))
                .background(
                    FloatingCardOuterShadow(
                        cornerRadius: cornerRadius,
                        ambientOpacity: 0.20,
                        ambientRadius: 22,
                        ambientOffsetY: 9,
                        contactOpacity: 0.07,
                        contactRadius: 4,
                        contactOffsetY: 2
                    )
                    .allowsHitTesting(false)
                )
        } else {
            content
                .background(
                    ZStack {
                        NativeGlassFallbackBlur(cornerRadius: cornerRadius)
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(Color(nsColor: NSColor(name: nil) { appearance in
                                if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                                    return NSColor(calibratedRed: 0.16, green: 0.16, blue: 0.18, alpha: 0.56)
                                } else {
                                    return NSColor(calibratedRed: 0.98, green: 0.985, blue: 0.995, alpha: 0.54)
                                }
                            }))
                    }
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
                                lineWidth: 0.95
                            )
                            .padding(0.5)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(Color.raycastCapsuleBorder, lineWidth: 0.65)
                    )
                    .shadow(color: Color.black.opacity(0.16), radius: 22, x: 0, y: 10)
                    .shadow(color: Color.black.opacity(0.05), radius: 3, x: 0, y: 1)
                )
        }
    }
}

private extension View {
    func editorLiquidGlassCapsule() -> some View {
        modifier(EditorGlassCapsuleModifier())
    }

    func editorLiquidGlassCard(cornerRadius: CGFloat = 18) -> some View {
        modifier(EditorGlassCardModifier(cornerRadius: cornerRadius))
    }
}

// MARK: - 通用交互小控件（悬停胶囊底托 / 断链图标 / 原生输入框）

private struct GlassHoverCapsuleButton<Label: View>: View {
    var isActive: Bool = false
    var isDanger: Bool = false
    var horizontalPadding: CGFloat = 9
    var verticalPadding: CGFloat = 5
    var action: () -> Void
    @ViewBuilder let label: () -> Label
    @StateObject private var hovered = LocalState(false)

    var body: some View {
        Button(action: action) {
            label()
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .background(
                    Capsule()
                        .fill(backgroundColor)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                hovered.value = hovering
            }
        }
    }

    private var backgroundColor: Color {
        if isActive {
            return Color(nsColor: NSColor(name: nil) { appearance in
                if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                    return NSColor(calibratedRed: 0.23, green: 0.58, blue: 1.0, alpha: 0.26)
                } else {
                    return NSColor(calibratedRed: 0.06, green: 0.43, blue: 0.94, alpha: 0.14)
                }
            })
        }
        if isDanger && hovered.value {
            return Color.red.opacity(0.15)
        }
        if hovered.value {
            return Color.primary.opacity(0.075)
        }
        return .clear
    }
}

private struct GlassHoverCircleIconButton<Icon: View>: View {
    var size: CGFloat = 26
    var isDanger: Bool = false
    var helpText: String = ""
    var action: () -> Void
    @ViewBuilder let icon: () -> Icon
    @StateObject private var hovered = LocalState(false)

    var body: some View {
        Button(action: action) {
            icon()
                .foregroundStyle(foregroundColor)
                .frame(width: size, height: size)
                .background(
                    Circle()
                        .fill(backgroundColor)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(helpText)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                hovered.value = hovering
            }
        }
    }

    private var foregroundColor: Color {
        if isDanger && hovered.value {
            return Color(nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(calibratedRed: 1.0, green: 0.42, blue: 0.39, alpha: 1.0)
                    : NSColor(calibratedRed: 0.85, green: 0.19, blue: 0.15, alpha: 1.0)
            })
        }
        return hovered.value ? Color.primary.opacity(0.95) : Color.primary.opacity(0.68)
    }

    private var backgroundColor: Color {
        if isDanger && hovered.value {
            return Color.red.opacity(0.14)
        }
        return hovered.value ? Color.primary.opacity(0.08) : .clear
    }
}

private struct UnlinkGlyph: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let s = min(w, h) / 16.0
            var path = Path()
            path.move(to: CGPoint(x: 8.8 * s, y: 10.6 * s))
            path.addLine(to: CGPoint(x: 7.3 * s, y: 12.1 * s))
            path.addCurve(
                to: CGPoint(x: 3.1 * s, y: 12.1 * s),
                control1: CGPoint(x: 6.14 * s, y: 13.26 * s),
                control2: CGPoint(x: 4.26 * s, y: 13.26 * s)
            )
            path.addCurve(
                to: CGPoint(x: 3.1 * s, y: 7.9 * s),
                control1: CGPoint(x: 1.94 * s, y: 10.94 * s),
                control2: CGPoint(x: 1.94 * s, y: 9.06 * s)
            )
            path.addLine(to: CGPoint(x: 4.6 * s, y: 6.4 * s))

            path.move(to: CGPoint(x: 7.2 * s, y: 5.4 * s))
            path.addLine(to: CGPoint(x: 8.7 * s, y: 3.9 * s))
            path.addCurve(
                to: CGPoint(x: 12.9 * s, y: 3.9 * s),
                control1: CGPoint(x: 9.86 * s, y: 2.74 * s),
                control2: CGPoint(x: 11.74 * s, y: 2.74 * s)
            )
            path.addCurve(
                to: CGPoint(x: 12.9 * s, y: 8.1 * s),
                control1: CGPoint(x: 14.06 * s, y: 5.06 * s),
                control2: CGPoint(x: 14.06 * s, y: 6.94 * s)
            )
            path.addLine(to: CGPoint(x: 11.4 * s, y: 9.6 * s))

            path.move(to: CGPoint(x: 2.8 * s, y: 2.8 * s))
            path.addLine(to: CGPoint(x: 13.2 * s, y: 13.2 * s))
            ctx.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 13.5, height: 13.5)
    }
}

private struct PopoverVerticalDivider: View {
    var height: CGFloat = 14
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.14))
            .frame(width: 0.75, height: height)
            .padding(.horizontal, 3)
    }
}

/// 链接/双链重命名单行原生输入框（自动聚焦全选，支持 IME、Enter、Esc）
private struct InlineGlassTextField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    var selectAllOnFocus: Bool = true
    var focusToken: Int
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
        field.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        field.textColor = .labelColor
        field.lineBreakMode = .byTruncatingHead
        field.usesSingleLineMode = true
        field.delegate = context.coordinator
        field.stringValue = text
        context.coordinator.lastFocusToken = focusToken

        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
            if selectAllOnFocus {
                field.currentEditor()?.selectAll(nil)
            }
        }
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        nsView.placeholderString = placeholder
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
                if selectAllOnFocus {
                    nsView.currentEditor()?.selectAll(nil)
                }
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: InlineGlassTextField
        var lastFocusToken: Int = -1

        init(parent: InlineGlassTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if textView.hasMarkedText() { return false }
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

/// 注释编辑原生多行输入框（自动聚焦到末尾，Enter 提交，Shift+Enter 换行，Esc 取消，完整兼容中文 IME）
private struct CommentGlassTextView: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    var focusToken: Int
    var onSubmit: () -> Void
    var onCancel: () -> Void

    final class CustomTextView: NSTextView {
        var placeholderText: String = ""
        var onEnterSubmit: (() -> Void)?
        var onEscapeCancel: (() -> Void)?

        override func keyDown(with event: NSEvent) {
            if hasMarkedText() {
                super.keyDown(with: event)
                return
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let code = Int(event.keyCode)
            if code == kVK_Escape {
                onEscapeCancel?()
                return
            }
            if code == kVK_Return || code == kVK_ANSI_KeypadEnter {
                if !flags.contains(.shift) || flags.contains(.command) || flags.contains(.control) {
                    onEnterSubmit?()
                    return
                }
            }
            super.keyDown(with: event)
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            if string.isEmpty && !placeholderText.isEmpty {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font ?? NSFont.systemFont(ofSize: 13.5),
                    .foregroundColor: NSColor.placeholderTextColor
                ]
                let inset = textContainerInset
                let padding = textContainer?.lineFragmentPadding ?? 5
                let rect = NSRect(
                    x: inset.width + padding,
                    y: inset.height,
                    width: bounds.width - (inset.width + padding) * 2,
                    height: bounds.height - inset.height * 2
                )
                placeholderText.draw(in: rect, withAttributes: attrs)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .noBorder

        let tv = CustomTextView()
        tv.isRichText = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.drawsBackground = false
        tv.font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        tv.textColor = .labelColor
        tv.insertionPointColor = .controlAccentColor
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.placeholderText = placeholder
        tv.string = text
        tv.delegate = context.coordinator
        tv.onEnterSubmit = { context.coordinator.parent.onSubmit() }
        tv.onEscapeCancel = { context.coordinator.parent.onCancel() }

        scrollView.documentView = tv
        context.coordinator.textView = tv
        context.coordinator.lastFocusToken = focusToken

        DispatchQueue.main.async {
            tv.window?.makeFirstResponder(tv)
            let len = (tv.string as NSString).length
            tv.setSelectedRange(NSRange(location: len, length: 0))
        }
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = context.coordinator.textView else { return }
        tv.placeholderText = placeholder
        if tv.string != text {
            tv.string = text
            tv.needsDisplay = true
        }
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                tv.window?.makeFirstResponder(tv)
                let len = (tv.string as NSString).length
                tv.setSelectedRange(NSRange(location: len, length: 0))
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CommentGlassTextView
        weak var textView: CustomTextView?
        var lastFocusToken: Int = -1

        init(parent: CommentGlassTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            tv.needsDisplay = true
        }
    }
}

/// 双链选择菜单专用原生搜索框（支持 ↑↓、→ 钻取、← 返回、#/^ 快捷钻取、Enter/Tab、Esc、⌘L 与中文 IME）
private struct WikiMentionSearchField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    var syncToken: Int
    var onMoveUp: () -> Void
    var onMoveDown: () -> Void
    var onArrowRightAtEnd: () -> Bool
    var onArrowLeft: () -> Bool
    var onShortcutHash: () -> Bool
    var onShortcutCaret: () -> Bool
    var onSubmit: () -> Void
    var onCancel: () -> Void

    final class CustomSearchField: NSTextField {
        var onKeyEvent: ((NSEvent) -> Bool)?

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if let onKeyEvent, onKeyEvent(event) {
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> CustomSearchField {
        let field = CustomSearchField()
        field.placeholderString = placeholder
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        field.textColor = .labelColor
        field.usesSingleLineMode = true
        field.delegate = context.coordinator
        field.stringValue = text
        field.onKeyEvent = { [weak coord = context.coordinator] event in
            guard let coord else { return false }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .command && Int(event.keyCode) == kVK_ANSI_L {
                coord.parent.onCancel()
                return true
            }
            return false
        }
        context.coordinator.lastSyncToken = syncToken

        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
        }
        return field
    }

    func updateNSView(_ nsView: CustomSearchField, context: Context) {
        context.coordinator.parent = self
        nsView.placeholderString = placeholder
        if context.coordinator.lastSyncToken != syncToken {
            context.coordinator.lastSyncToken = syncToken
            if nsView.stringValue != text {
                nsView.stringValue = text
            }
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
                if let editor = nsView.currentEditor() {
                    let len = (nsView.stringValue as NSString).length
                    editor.selectedRange = NSRange(location: len, length: 0)
                }
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: WikiMentionSearchField
        var lastSyncToken: Int = -1

        init(parent: WikiMentionSearchField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let value = field.stringValue
            // 检查是否刚输入了末尾的 # 或 ^（且无 IME 组合态）
            if let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText() {
                if value.hasSuffix("#") && !parent.text.contains("#") && !parent.text.contains("^") {
                    if parent.onShortcutHash() {
                        return
                    }
                }
                if value.hasSuffix("^") && !parent.text.contains("^") {
                    if parent.onShortcutCaret() {
                        return
                    }
                }
            }
            parent.text = value
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if textView.hasMarkedText() { return false }
            if commandSelector == #selector(NSResponder.moveUp(_:)) {
                parent.onMoveUp()
                return true
            }
            if commandSelector == #selector(NSResponder.moveDown(_:)) {
                parent.onMoveDown()
                return true
            }
            if commandSelector == #selector(NSResponder.moveRight(_:)) {
                let len = (textView.string as NSString).length
                let range = textView.selectedRange()
                if range.location == len && range.length == 0 {
                    return parent.onArrowRightAtEnd()
                }
                return false
            }
            if commandSelector == #selector(NSResponder.moveLeft(_:)) {
                let range = textView.selectedRange()
                if range.length == 0 {
                    return parent.onArrowLeft()
                }
                return false
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:))
                || commandSelector == #selector(NSResponder.insertTab(_:)) {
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

// MARK: - 1. 任务完成时间原生 Liquid Glass 胶囊浮层

@MainActor
private final class DoneDateTooltipAnimState: ObservableObject {
    @Published var isMounted = false
    @Published var shown = false
    @Published var animatePosition = false
    @Published var date = ""
    @Published var anchorX: CGFloat = 0
    @Published var anchorY: CGFloat = 0
    var pendingWork: DispatchWorkItem?
}

struct DoneDateGlassTooltipLayer: View {
    let tooltip: DoneDateTooltipState
    let containerSize: CGSize
    @StateObject private var anim = DoneDateTooltipAnimState()
    @StateObject private var measuredSize = LocalState(CGSize(width: 108, height: 25))

    var body: some View {
        Group {
            if anim.isMounted, !anim.date.isEmpty {
                let popW = max(measuredSize.value.width, 96)
                let popH = max(measuredSize.value.height, 24)
                let margin: CGFloat = 12
                let clampedLeft = min(
                    max(anim.anchorX - popW * 0.5, margin),
                    max(margin, containerSize.width - popW - margin)
                )
                let flipBelow = anim.anchorY < 76
                let targetTop = flipBelow ? (anim.anchorY + 11) : (anim.anchorY - popH - 11)

                tooltipPill
                    .background(
                        GeometryReader { g in
                            Color.clear
                                .onAppear {
                                    if g.size.width > 10 { measuredSize.value = g.size }
                                }
                                .onChange(of: g.size) { _, newSize in
                                    if newSize.width > 10 { measuredSize.value = newSize }
                                }
                        }
                    )
                    .scaleEffect(anim.shown ? 1.0 : 0.89, anchor: flipBelow ? .top : .bottom)
                    .offset(y: anim.shown ? 0 : (flipBelow ? -5 : 5))
                    .opacity(anim.shown ? 1.0 : 0.0)
                    .padding(.leading, max(0, clampedLeft))
                    .padding(.top, max(0, targetTop))
                    .animation(
                        anim.animatePosition ? .spring(response: 0.24, dampingFraction: 0.84) : nil,
                        value: CGPoint(x: clampedLeft, y: targetTop)
                    )
            }
        }
        .allowsHitTesting(false)
        .onChange(of: tooltip) { _, newVal in
            let state = anim
            state.pendingWork?.cancel()
            state.pendingWork = nil

            if newVal.visible, !newVal.date.isEmpty {
                if !state.shown {
                    state.animatePosition = false
                    state.date = newVal.date
                    state.anchorX = newVal.anchorX
                    state.anchorY = newVal.anchorY
                    state.isMounted = true
                    let work = DispatchWorkItem { [weak state] in
                        guard let state else { return }
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) {
                            state.shown = true
                        }
                    }
                    state.pendingWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: work)
                } else {
                    state.animatePosition = true
                    state.date = newVal.date
                    state.anchorX = newVal.anchorX
                    state.anchorY = newVal.anchorY
                }
            } else if state.isMounted {
                state.animatePosition = false
                withAnimation(.easeOut(duration: 0.14)) {
                    state.shown = false
                }
                let work = DispatchWorkItem { [weak state] in
                    guard let state, !state.shown else { return }
                    state.isMounted = false
                }
                state.pendingWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.17, execute: work)
            }
        }
    }

    private var tooltipPill: some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(Color(nsColor: NSColor(name: nil) { appearance in
                    if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                        return NSColor(calibratedRed: 0.243, green: 0.820, blue: 0.478, alpha: 1.0)
                    } else {
                        return NSColor(calibratedRed: 0.165, green: 0.675, blue: 0.376, alpha: 1.0)
                    }
                }))

            Text(anim.date)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color.primary.opacity(0.92))
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .fixedSize()
        .editorLiquidGlassCapsule()
    }
}

// MARK: - 2. 链接 & 双链悬停/粘贴/重命名原生 Liquid Glass 浮条

@MainActor
private final class LinkPopoverAnimState: ObservableObject {
    @Published var isMounted = false
    @Published var shown = false
    @Published var animatePosition = false
    @Published var snapshot = LinkPopoverState()
    @Published var renameText = ""
    @Published var measuredSize = CGSize(width: 224, height: 34)
    var pendingWork: DispatchWorkItem?
}

struct LinkGlassPopoverLayer: View {
    let popover: LinkPopoverState
    let containerSize: CGSize
    let onHoverChanged: (Bool) -> Void
    let onAction: (String, String) -> Void
    let onRestoreFocus: () -> Void
    @StateObject private var anim = LinkPopoverAnimState()

    var body: some View {
        Group {
            if anim.isMounted {
                let s = anim.snapshot
                let popW = max(anim.measuredSize.width, 120)
                let popH = max(anim.measuredSize.height, 34)
                let margin: CGFloat = 12
                let topSafe: CGFloat = 56
                let bottomSafe: CGFloat = 74
                let gap: CGFloat = 5
                let clampedLeft = min(
                    max(s.anchor.midX - popW * 0.5, margin),
                    max(margin, containerSize.width - popW - margin)
                )

                let rawTop: CGFloat = {
                    if s.preferBelow {
                        let below = s.anchor.bottom + gap
                        if below + popH <= containerSize.height - bottomSafe {
                            return below
                        }
                        let above = s.anchor.top - popH - gap
                        return above >= topSafe ? above : below
                    } else {
                        let above = s.anchor.top - popH - gap
                        if above >= topSafe {
                            return above
                        }
                        return s.anchor.bottom + gap
                    }
                }()
                let clampedTop = min(max(rawTop, topSafe), max(topSafe, containerSize.height - popH - 14))
                let isBelow = clampedTop >= s.anchor.midY
                let hoverBridgePad: CGFloat = 5

                ZStack(alignment: .topLeading) {
                    if s.kind == "rename" {
                        Color.black.opacity(0.001)
                            .frame(width: containerSize.width, height: containerSize.height)
                            .onTapGesture {
                                onAction("cancelRename", "")
                                onRestoreFocus()
                            }
                    }

                    popoverContent(for: s)
                        .background(
                            GeometryReader { pillGeo in
                                Color.clear
                                    .onAppear {
                                        if pillGeo.size.width > 10 {
                                            anim.measuredSize = pillGeo.size
                                        }
                                    }
                                    .onChange(of: pillGeo.size) { _, newSize in
                                        if newSize.width > 10 {
                                            anim.measuredSize = newSize
                                        }
                                    }
                            }
                        )
                        .padding(.vertical, hoverBridgePad)
                        .contentShape(Rectangle())
                        .onHover { hovering in
                            onHoverChanged(hovering)
                        }
                        .onDisappear {
                            onHoverChanged(false)
                        }
                        .scaleEffect(anim.shown ? 1.0 : 0.90, anchor: isBelow ? .top : .bottom)
                        .offset(y: anim.shown ? 0 : (isBelow ? -5 : 5))
                        .opacity(anim.shown ? 1.0 : 0.0)
                        .allowsHitTesting(anim.shown)
                        .padding(.leading, max(0, clampedLeft))
                        .padding(.top, max(topSafe - hoverBridgePad, clampedTop - hoverBridgePad))
                        .animation(
                            anim.animatePosition ? .spring(response: 0.22, dampingFraction: 0.86) : nil,
                            value: CGPoint(x: clampedLeft, y: clampedTop)
                        )
                }
            }
        }
        .onChange(of: popover) { _, newVal in
            let state = anim
            state.pendingWork?.cancel()
            state.pendingWork = nil

            if newVal.visible {
                if newVal.kind == "rename" && (state.snapshot.kind != "rename" || state.snapshot.sessionToken != newVal.sessionToken) {
                    state.renameText = newVal.renameInitialValue
                }
                if !state.shown {
                    state.animatePosition = false
                    state.snapshot = newVal
                    state.isMounted = true
                    let work = DispatchWorkItem { [weak state] in
                        guard let state else { return }
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) {
                            state.shown = true
                        }
                    }
                    state.pendingWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: work)
                } else {
                    state.animatePosition = true
                    state.snapshot = newVal
                }
            } else if state.isMounted {
                state.animatePosition = false
                withAnimation(.easeOut(duration: 0.14)) {
                    state.shown = false
                }
                let work = DispatchWorkItem { [weak state] in
                    guard let state, !state.shown else { return }
                    state.isMounted = false
                }
                state.pendingWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.17, execute: work)
            }
        }
    }

    @ViewBuilder
    private func popoverContent(for state: LinkPopoverState) -> some View {
        HStack(spacing: 2) {
            if state.kind == "rename" {
                InlineGlassTextField(
                    placeholder: state.renamePlaceholder,
                    text: Binding(
                        get: { anim.renameText },
                        set: { anim.renameText = $0 }
                    ),
                    selectAllOnFocus: true,
                    focusToken: state.sessionToken,
                    onSubmit: {
                        let val = anim.renameText
                        onAction("submitRename", val)
                        onRestoreFocus()
                    },
                    onCancel: {
                        onAction("cancelRename", "")
                        onRestoreFocus()
                    }
                )
                .frame(width: 178, height: 24)
                .padding(.leading, 8)
                .padding(.trailing, 4)

                GlassHoverCapsuleButton(
                    isActive: true,
                    horizontalPadding: 11,
                    verticalPadding: 5,
                    action: {
                        let val = anim.renameText
                        onAction("submitRename", val)
                        onRestoreFocus()
                    }
                ) {
                    Text(L10n.t("确定", "Save"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            } else if state.kind == "wikilink" {
                GlassHoverCapsuleButton(
                    horizontalPadding: 10,
                    verticalPadding: 5,
                    action: { onAction("wikiOpenObsidian", "") }
                ) {
                    Text(L10n.t("在 Obsidian 打开", "Open in Obsidian"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.88))
                }

                PopoverVerticalDivider()

                GlassHoverCircleIconButton(
                    helpText: L10n.t("修改双链显示名", "Rename display text"),
                    action: { onAction("wikiStartRenameAlias", "") }
                ) {
                    Image(systemName: "pencil")
                        .font(.system(size: 12, weight: .medium))
                }

                GlassHoverCircleIconButton(
                    helpText: L10n.t("编辑双链目标", "Edit WikiLink target"),
                    action: { onAction("wikiStartEditTarget", "") }
                ) {
                    Image(systemName: "link")
                        .font(.system(size: 12, weight: .medium))
                }

                GlassHoverCircleIconButton(
                    helpText: L10n.t("复制双链", "Copy WikiLink"),
                    action: { onAction("wikiCopy", "") }
                ) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11.5, weight: .medium))
                }

                GlassHoverCircleIconButton(
                    helpText: L10n.t("取消双链（保留文字）", "Unlink (keep text)"),
                    action: { onAction("wikiUnlink", "") }
                ) {
                    UnlinkGlyph()
                }

                GlassHoverCircleIconButton(
                    isDanger: true,
                    helpText: L10n.t("删除双链", "Delete WikiLink"),
                    action: { onAction("wikiDelete", "") }
                ) {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5, weight: .medium))
                }
            } else if state.kind == "image" {
                imageAlignButton(key: "left", label: L10n.t("左对齐", "Left"), activeMode: state.activeMode)
                imageAlignButton(key: "center", label: L10n.t("居中", "Center"), activeMode: state.activeMode)
                imageAlignButton(key: "right", label: L10n.t("右对齐", "Right"), activeMode: state.activeMode)
                imageAlignButton(key: "full", label: L10n.t("铺满", "Full"), activeMode: state.activeMode)
            } else {
                if state.isFromPaste {
                    Text(L10n.t("显示为", "Paste as"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.46))
                        .padding(.leading, 8)
                        .padding(.trailing, 3)
                }

                modeButton(key: "url", label: L10n.t("网址", "URL"), activeMode: state.activeMode)
                modeButton(key: "mention", label: L10n.t("提及", "Mention"), activeMode: state.activeMode)
                modeButton(key: "bookmark", label: L10n.t("书签", "Bookmark"), activeMode: state.activeMode)

                PopoverVerticalDivider()

                GlassHoverCircleIconButton(
                    helpText: L10n.t("修改名称", "Rename"),
                    action: { onAction("linkStartRename", "") }
                ) {
                    Image(systemName: "pencil")
                        .font(.system(size: 12, weight: .medium))
                }

                GlassHoverCircleIconButton(
                    helpText: L10n.t("复制网址", "Copy URL"),
                    action: { onAction("linkCopy", "") }
                ) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11.5, weight: .medium))
                }
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .fixedSize()
        .editorLiquidGlassCapsule()
    }

    private func modeButton(key: String, label: String, activeMode: String) -> some View {
        let isActive = activeMode == key
        return GlassHoverCapsuleButton(
            isActive: isActive,
            horizontalPadding: 10,
            verticalPadding: 5,
            action: { onAction("convertMode", key) }
        ) {
            Text(label)
                .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? Color.accentColor : Color.primary.opacity(0.84))
        }
    }

    private func imageAlignButton(key: String, label: String, activeMode: String) -> some View {
        let isActive = activeMode == key
        return GlassHoverCapsuleButton(
            isActive: isActive,
            horizontalPadding: 10,
            verticalPadding: 5,
            action: { onAction("imageAlign", key) }
        ) {
            Text(label)
                .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? Color.accentColor : Color.primary.opacity(0.84))
        }
    }
}

// MARK: - 3. 划词迷你双图标原生 Liquid Glass 胶囊（注释 + 双链）

@MainActor
private final class SelectionPillAnimState: ObservableObject {
    @Published var isMounted = false
    @Published var shown = false
    @Published var animatePosition = false
    @Published var anchor = EditorAnchorRect()
    var pendingWork: DispatchWorkItem?
}

struct SelectionActionGlassPillLayer: View {
    let pill: SelectionPillState
    let containerSize: CGSize
    let onAction: (String) -> Void
    @StateObject private var anim = SelectionPillAnimState()

    var body: some View {
        Group {
            if anim.isMounted {
                let pillW: CGFloat = 66
                let pillH: CGFloat = 30
                let margin: CGFloat = 12
                let clampedLeft = min(
                    max(anim.anchor.midX - pillW * 0.5, margin),
                    max(margin, containerSize.width - pillW - margin)
                )
                let aboveTop = anim.anchor.top - pillH - 8
                let rawTop = aboveTop < 54 ? (anim.anchor.bottom + 8) : aboveTop
                let clampedTop = min(max(rawTop, 10), max(10, containerSize.height - pillH - 10))
                let isBelow = clampedTop >= anim.anchor.midY

                HStack(spacing: 2) {
                    GlassHoverCircleIconButton(
                        size: 24,
                        helpText: L10n.t("为选中文字添加注释 (⌘⇧M)", "Add comment to selection (⌘⇧M)"),
                        action: { onAction("comment") }
                    ) {
                        Image(systemName: "text.bubble")
                            .font(.system(size: 12, weight: .medium))
                    }

                    PopoverVerticalDivider(height: 12)

                    GlassHoverCircleIconButton(
                        size: 24,
                        helpText: L10n.t("将选中文字设为笔记双链 (⌘L)", "Link selection to a note or line (⌘L)"),
                        action: { onAction("wikilink") }
                    ) {
                        Image(systemName: "link")
                            .font(.system(size: 12, weight: .medium))
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 3)
                .fixedSize()
                .editorLiquidGlassCapsule()
                .scaleEffect(anim.shown ? 1.0 : 0.88, anchor: isBelow ? .top : .bottom)
                .offset(y: anim.shown ? 0 : (isBelow ? -5 : 5))
                .opacity(anim.shown ? 1.0 : 0.0)
                .allowsHitTesting(anim.shown)
                .padding(.leading, max(0, clampedLeft))
                .padding(.top, max(0, clampedTop))
                .animation(
                    anim.animatePosition ? .spring(response: 0.22, dampingFraction: 0.86) : nil,
                    value: CGPoint(x: clampedLeft, y: clampedTop)
                )
            }
        }
        .onChange(of: pill) { _, newVal in
            let state = anim
            state.pendingWork?.cancel()
            state.pendingWork = nil

            if newVal.visible {
                if !state.shown {
                    state.animatePosition = false
                    state.anchor = newVal.anchor
                    state.isMounted = true
                    let work = DispatchWorkItem { [weak state] in
                        guard let state else { return }
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) {
                            state.shown = true
                        }
                    }
                    state.pendingWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: work)
                } else {
                    state.animatePosition = true
                    state.anchor = newVal.anchor
                }
            } else if state.isMounted {
                state.animatePosition = false
                withAnimation(.easeOut(duration: 0.13)) {
                    state.shown = false
                }
                let work = DispatchWorkItem { [weak state] in
                    guard let state, !state.shown else { return }
                    state.isMounted = false
                }
                state.pendingWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
            }
        }
    }
}

// MARK: - 4. 注释查看 & 编辑原生 Liquid Glass 浮窗

@MainActor
private final class CommentPopoverAnimState: ObservableObject {
    @Published var isMounted = false
    @Published var shown = false
    @Published var animatePosition = false
    @Published var snapshot = CommentPopoverState()
    @Published var draftText = ""
    @Published var measuredHeight: CGFloat = 96
    var pendingWork: DispatchWorkItem?
}

struct CommentGlassPopoverLayer: View {
    let popover: CommentPopoverState
    let containerSize: CGSize
    let onHoverChanged: (Bool) -> Void
    let onAction: (String, String) -> Void
    let onRestoreFocus: () -> Void
    @StateObject private var anim = CommentPopoverAnimState()

    var body: some View {
        Group {
            if anim.isMounted {
                let s = anim.snapshot
                let cardW: CGFloat = 278
                let cardH = max(anim.measuredHeight, s.isEditing ? 132 : 76)
                let margin: CGFloat = 12
                let clampedLeft = min(
                    max(s.anchor.midX - cardW * 0.5, margin),
                    max(margin, containerSize.width - cardW - margin)
                )

                let rawTop: CGFloat = {
                    let below = s.anchor.bottom + 8
                    if below + cardH <= containerSize.height - 72 {
                        return below
                    }
                    let above = s.anchor.top - cardH - 8
                    if above >= 54 {
                        return above
                    }
                    return min(containerSize.height - cardH - 16, max(54, below))
                }()
                let clampedTop = min(max(rawTop, 50), max(50, containerSize.height - cardH - 14))
                let isBelow = clampedTop >= s.anchor.midY

                ZStack(alignment: .topLeading) {
                    if s.isEditing {
                        Color.black.opacity(0.001)
                            .frame(width: containerSize.width, height: containerSize.height)
                            .onTapGesture {
                                onAction("close", "")
                                onRestoreFocus()
                            }
                    }

                    cardContent(for: s)
                        .frame(width: cardW)
                        .background(
                            GeometryReader { cardGeo in
                                Color.clear
                                    .onAppear {
                                        if cardGeo.size.height > 20 {
                                            anim.measuredHeight = cardGeo.size.height
                                        }
                                    }
                                    .onChange(of: cardGeo.size.height) { _, newH in
                                        if newH > 20 {
                                            anim.measuredHeight = newH
                                        }
                                    }
                            }
                        )
                        .onHover { hovering in
                            onHoverChanged(hovering)
                        }
                        .onDisappear {
                            onHoverChanged(false)
                        }
                        .scaleEffect(anim.shown ? 1.0 : 0.91, anchor: isBelow ? .top : .bottom)
                        .offset(y: anim.shown ? 0 : (isBelow ? -6 : 6))
                        .opacity(anim.shown ? 1.0 : 0.0)
                        .allowsHitTesting(anim.shown)
                        .padding(.leading, max(0, clampedLeft))
                        .padding(.top, max(0, clampedTop))
                        .animation(
                            anim.animatePosition ? .spring(response: 0.24, dampingFraction: 0.86) : nil,
                            value: CGPoint(x: clampedLeft, y: clampedTop)
                        )
                }
            }
        }
        .onChange(of: popover) { _, newVal in
            let state = anim
            state.pendingWork?.cancel()
            state.pendingWork = nil

            if newVal.visible {
                if newVal.isEditing && (!state.snapshot.isEditing || state.snapshot.sessionToken != newVal.sessionToken) {
                    state.draftText = newVal.comment
                }
                if !state.shown {
                    state.animatePosition = false
                    state.snapshot = newVal
                    state.isMounted = true
                    let work = DispatchWorkItem { [weak state] in
                        guard let state else { return }
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.80)) {
                            state.shown = true
                        }
                    }
                    state.pendingWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: work)
                } else {
                    state.animatePosition = true
                    state.snapshot = newVal
                }
            } else if state.isMounted {
                state.animatePosition = false
                withAnimation(.easeOut(duration: 0.14)) {
                    state.shown = false
                }
                let work = DispatchWorkItem { [weak state] in
                    guard let state, !state.shown else { return }
                    state.isMounted = false
                }
                state.pendingWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.17, execute: work)
            }
        }
    }

    @ViewBuilder
    private func cardContent(for state: CommentPopoverState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.58))

                Text(
                    state.isEditing
                        ? (state.isEditExisting ? L10n.t("编辑注释", "Edit Comment") : L10n.t("添加注释", "Add Comment"))
                        : L10n.t("注释", "Comment")
                )
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.62))

                Spacer(minLength: 0)

                if !state.isEditing {
                    HStack(spacing: 2) {
                        GlassHoverCircleIconButton(
                            size: 24,
                            helpText: L10n.t("编辑注释", "Edit comment"),
                            action: { onAction("startEdit", "") }
                        ) {
                            Image(systemName: "pencil")
                                .font(.system(size: 11.5, weight: .medium))
                        }

                        GlassHoverCircleIconButton(
                            size: 24,
                            isDanger: true,
                            helpText: L10n.t("删除注释", "Delete comment"),
                            action: { onAction("delete", "") }
                        ) {
                            Image(systemName: "trash")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                    }
                }
            }

            if state.isEditing {
                CommentGlassTextView(
                    placeholder: L10n.t("输入注释内容（写入 ==文字==%% 注释 %%）…", "Write a comment (==text==%% comment %%)…"),
                    text: Binding(
                        get: { anim.draftText },
                        set: { anim.draftText = $0 }
                    ),
                    focusToken: state.sessionToken,
                    onSubmit: {
                        let text = anim.draftText
                        onAction("save", text)
                        onRestoreFocus()
                    },
                    onCancel: {
                        onAction("close", "")
                        onRestoreFocus()
                    }
                )
                .frame(minHeight: 62, maxHeight: 112)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: NSColor(name: nil) { appearance in
                            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                                return NSColor(calibratedWhite: 1.0, alpha: 0.08)
                            } else {
                                return NSColor(calibratedWhite: 0.0, alpha: 0.045)
                            }
                        }))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                )

                HStack(spacing: 6) {
                    if state.isEditExisting {
                        GlassHoverCapsuleButton(
                            isDanger: true,
                            horizontalPadding: 9,
                            verticalPadding: 4,
                            action: {
                                onAction("delete", "")
                                onRestoreFocus()
                            }
                        ) {
                            Text(L10n.t("删除", "Delete"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.red.opacity(0.88))
                        }
                    } else {
                        Text(L10n.t("Enter 保存", "Enter to save"))
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(Color.primary.opacity(0.42))
                    }

                    Spacer(minLength: 0)

                    GlassHoverCapsuleButton(
                        horizontalPadding: 9,
                        verticalPadding: 4,
                        action: {
                            onAction("close", "")
                            onRestoreFocus()
                        }
                    ) {
                        Text(L10n.t("取消", "Cancel"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.70))
                    }

                    Button {
                        let text = anim.draftText
                        onAction("save", text)
                        onRestoreFocus()
                    } label: {
                        Text(L10n.t("保存", "Save"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4.5)
                            .background(Capsule().fill(Color.accentColor))
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Text(state.comment)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(Color.primary.opacity(0.92))
                    .lineSpacing(3.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onAction("startEdit", "")
                    }
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .editorLiquidGlassCard(cornerRadius: 18)
    }
}

// MARK: - 5. `@` / `[[` / `⌘L` 双链选择原生 Liquid Glass 菜单

@MainActor
private final class WikiMentionAnimState: ObservableObject {
    @Published var isMounted = false
    @Published var shown = false
    @Published var animatePosition = false
    @Published var snapshot = WikiMentionMenuState()
    @Published var localSearchText = ""
    @Published var measuredHeight: CGFloat = 200
    @Published var listContentHeight: CGFloat = 120
    var pendingWork: DispatchWorkItem?
}

struct WikiMentionGlassMenuLayer: View {
    let menu: WikiMentionMenuState
    let containerSize: CGSize
    let onSearchChanged: (String) -> Void
    let onAction: (String, Int) -> Void
    let onRestoreFocus: () -> Void
    @StateObject private var anim = WikiMentionAnimState()

    var body: some View {
        Group {
            if anim.isMounted {
                let s = anim.snapshot
                let menuW: CGFloat = 278
                let margin: CGFloat = 12
                let topSafe: CGFloat = 54
                let bottomSafe: CGFloat = 76
                let gap: CGFloat = 8

                let clampedLeft = min(max(s.anchor.left, margin), max(margin, containerSize.width - menuW - margin))

                let spaceBelow = containerSize.height - bottomSafe - (s.anchor.bottom + gap)
                let spaceAbove = s.anchor.top - gap - topSafe
                let maxAllowedH: CGFloat = {
                    if spaceBelow >= 220 { return min(332, spaceBelow) }
                    if spaceAbove >= 220 { return min(332, spaceAbove) }
                    return max(150, min(332, max(spaceBelow, spaceAbove)))
                }()

                let effectiveH = min(max(anim.measuredHeight, 92), maxAllowedH)
                let rawTop: CGFloat = {
                    if effectiveH <= spaceBelow {
                        return s.anchor.bottom + gap
                    } else if effectiveH <= spaceAbove {
                        return s.anchor.top - effectiveH - gap
                    } else if spaceAbove >= spaceBelow {
                        return max(topSafe, s.anchor.top - effectiveH - gap)
                    } else {
                        return min(containerSize.height - bottomSafe - effectiveH, s.anchor.bottom + gap)
                    }
                }()
                let clampedTop = min(max(rawTop, topSafe), max(topSafe, containerSize.height - bottomSafe - effectiveH))

                ZStack(alignment: .topLeading) {
                    if s.showSearchInput {
                        Color.black.opacity(0.001)
                            .frame(width: containerSize.width, height: containerSize.height)
                            .onTapGesture {
                                onAction("closeRestoreFocus", -1)
                                onRestoreFocus()
                            }
                    }

                    menuContent(for: s, maxHeight: maxAllowedH)
                        .frame(width: menuW)
                        .background(
                            GeometryReader { cardGeo in
                                Color.clear
                                    .onAppear {
                                        if cardGeo.size.height > 20 {
                                            anim.measuredHeight = cardGeo.size.height
                                        }
                                    }
                                    .onChange(of: cardGeo.size.height) { _, newH in
                                        if newH > 20 {
                                            anim.measuredHeight = newH
                                        }
                                    }
                            }
                        )
                        .scaleEffect(anim.shown ? 1.0 : 0.94, anchor: .center)
                        .opacity(anim.shown ? 1.0 : 0.0)
                        .animation(
                            anim.shown
                                ? .spring(response: 0.20, dampingFraction: 0.86)
                                : .easeOut(duration: 0.12),
                            value: anim.shown
                        )
                        .allowsHitTesting(anim.shown)
                        .padding(.leading, max(0, clampedLeft))
                        .padding(.top, max(0, clampedTop))
                        .animation(
                            anim.animatePosition ? .spring(response: 0.22, dampingFraction: 0.86) : nil,
                            value: CGPoint(x: clampedLeft, y: clampedTop)
                        )
                }
            }
        }
        .onChange(of: menu) { _, newVal in
            let state = anim
            state.pendingWork?.cancel()
            state.pendingWork = nil

            if newVal.visible {
                if state.snapshot.searchSyncToken != newVal.searchSyncToken || !state.shown {
                    state.localSearchText = newVal.searchText
                }
                if !state.shown {
                    state.animatePosition = false
                    state.snapshot = newVal
                    state.isMounted = true
                    let work = DispatchWorkItem { [weak state] in
                        state?.shown = true
                    }
                    state.pendingWork = work
                    DispatchQueue.main.async(execute: work)
                } else {
                    state.animatePosition = true
                    state.snapshot = newVal
                }
            } else if state.isMounted {
                state.animatePosition = false
                state.shown = false
                let work = DispatchWorkItem { [weak state] in
                    guard let state, !state.shown else { return }
                    state.isMounted = false
                }
                state.pendingWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
            }
        }
    }

    @ViewBuilder
    private func menuContent(for state: WikiMentionMenuState, maxHeight: CGFloat) -> some View {
        let chromeHeight: CGFloat = (state.showSearchInput ? 38 : 0) + (state.stage != "note" ? 28 : 0) + 32
        let listMaxH = max(72, min(232, maxHeight - chromeHeight))

        VStack(alignment: .leading, spacing: 0) {
            if state.showSearchInput {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.45))

                    WikiMentionSearchField(
                        placeholder: L10n.t("搜笔记、#标题 或 ^内容行…", "Search note, #heading or ^line…"),
                        text: Binding(
                            get: { anim.localSearchText },
                            set: { next in
                                anim.localSearchText = next
                                onSearchChanged(next)
                            }
                        ),
                        syncToken: state.searchSyncToken,
                        onMoveUp: { onAction("moveUp", -1) },
                        onMoveDown: { onAction("moveDown", -1) },
                        onArrowRightAtEnd: {
                            onAction("advanceForward", -1)
                            return true
                        },
                        onArrowLeft: {
                            if state.stage != "note" {
                                onAction("stepBackward", -1)
                                return true
                            }
                            return false
                        },
                        onShortcutHash: {
                            if state.stage == "note" && !state.items.isEmpty {
                                onAction("enterHeading", -1)
                                return true
                            }
                            return false
                        },
                        onShortcutCaret: {
                            if (state.stage == "note" || state.stage == "heading") && (!state.items.isEmpty || state.stage == "heading") {
                                onAction("enterBlock", -1)
                                return true
                            }
                            return false
                        },
                        onSubmit: {
                            onAction("confirmSelected", -1)
                            onRestoreFocus()
                        },
                        onCancel: {
                            onAction("closeRestoreFocus", -1)
                            onRestoreFocus()
                        }
                    )
                    .frame(height: 22)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.75)
                    .padding(.horizontal, 4)
                    .padding(.bottom, 4)
            }

            if state.stage != "note" {
                HStack(spacing: 6) {
                    GlassHoverCapsuleButton(
                        horizontalPadding: 7,
                        verticalPadding: 2.5,
                        action: { onAction("returnNotes", -1) }
                    ) {
                        Text(L10n.t("← 笔记", "← Notes"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.68))
                    }

                    Text(state.contextTitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.56))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 5)
                .padding(.bottom, 4)
            }

            if state.items.isEmpty {
                Text(state.emptyText)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(Color.primary.opacity(0.48))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 2) {
                            ForEach(state.items) { item in
                                let isActive = item.id == state.selectedIndex
                                Button {
                                    onAction("selectIndex", item.id)
                                    onRestoreFocus()
                                } label: {
                                    HStack(spacing: 8) {
                                        itemIcon(item)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(item.title)
                                                .font(.system(size: 12.8, weight: isActive ? .semibold : .medium))
                                                .foregroundStyle(Color.primary.opacity(isActive ? 0.96 : 0.86))
                                                .lineLimit(1)
                                                .truncationMode(.tail)
                                            if !item.subtitle.isEmpty {
                                                Text(item.subtitle)
                                                    .font(.system(size: 10.5, weight: .regular))
                                                    .foregroundStyle(Color.primary.opacity(0.48))
                                                    .lineLimit(1)
                                                    .truncationMode(.tail)
                                            }
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .fill(isActive ? Color.raycastPanelHighlightRow : Color.clear)
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .id(item.id)
                                .onHover { hovering in
                                    if hovering && item.id != state.selectedIndex {
                                        onAction("hoverIndex", item.id)
                                    }
                                }
                            }
                        }
                        .background(
                            GeometryReader { contentGeo in
                                Color.clear
                                    .onAppear {
                                        if contentGeo.size.height > 10 {
                                            anim.listContentHeight = contentGeo.size.height
                                        }
                                    }
                                    .onChange(of: contentGeo.size.height) { _, newH in
                                        if newH > 10 {
                                            anim.listContentHeight = newH
                                        }
                                    }
                            }
                        )
                    }
                    .frame(height: min(max(anim.listContentHeight, 36), listMaxH))
                    .onChange(of: state.scrollSelectionToken) { _, _ in
                        withAnimation(.easeOut(duration: 0.10)) {
                            proxy.scrollTo(state.selectedIndex)
                        }
                    }
                }
            }

            Rectangle()
                .fill(Color.primary.opacity(0.07))
                .frame(height: 0.75)
                .padding(.horizontal, 4)
                .padding(.top, 4)

            guideBar(stage: state.stage)
                .padding(.horizontal, 7)
                .padding(.top, 5)
                .padding(.bottom, 2)
        }
        .padding(7)
        .editorLiquidGlassCard(cornerRadius: 18)
    }

    @ViewBuilder
    private func itemIcon(_ item: WikiMentionMenuItem) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .frame(width: 22, height: 22)

            if item.iconKind == "note" {
                Image(systemName: "doc.text")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.62))
            } else {
                Text(item.badgeText)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.primary.opacity(0.65))
            }
        }
    }

    @ViewBuilder
    private func guideBar(stage: String) -> some View {
        HStack(spacing: 4) {
            if stage == "note" {
                Text(L10n.t("↩ 插入", "↩ Link"))
                Text("·").opacity(0.55)
                guideButton(L10n.t("→ 标题", "→ Heading")) { onAction("advanceForward", -1) }
                Text("·").opacity(0.55)
                guideButton(L10n.t("^ 内容行", "^ Line")) { onAction("enterBlock", -1) }
            } else if stage == "heading" {
                Text(L10n.t("↩ 插入", "↩ Link"))
                Text("·").opacity(0.55)
                guideButton(L10n.t("→ 内容行", "→ Lines")) { onAction("advanceForward", -1) }
                Text("·").opacity(0.55)
                guideButton(L10n.t("← 返回", "← Back")) { onAction("stepBackward", -1) }
            } else {
                Text(L10n.t("↩ / → 插入", "↩ / → Link"))
                Text("·").opacity(0.55)
                guideButton(L10n.t("← 返回标题", "← Headings")) { onAction("stepBackward", -1) }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(Color.primary.opacity(0.48))
    }

    private func guideButton(_ title: String, action: @escaping () -> Void) -> some View {
        GlassHoverCapsuleButton(horizontalPadding: 5, verticalPadding: 1.5, action: action) {
            Text(title)
        }
    }
}

// MARK: - 6. `/` 与 `⌘/` 行内操作原生 Liquid Glass 命令菜单

private struct SlashMenuSearchField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    var syncToken: Int
    var onMoveUp: () -> Void
    var onMoveDown: () -> Void
    var onSubmit: () -> Void
    var onCancel: () -> Void

    final class CustomField: NSTextField {
        var onKeyEvent: ((NSEvent) -> Bool)?

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if let onKeyEvent, onKeyEvent(event) {
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> CustomField {
        let field = CustomField()
        field.placeholderString = placeholder
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        field.textColor = .labelColor
        field.usesSingleLineMode = true
        field.delegate = context.coordinator
        field.stringValue = text
        field.onKeyEvent = { [weak coord = context.coordinator] event in
            guard let coord else { return false }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .command && Int(event.keyCode) == kVK_ANSI_Slash {
                coord.parent.onCancel()
                return true
            }
            return false
        }
        context.coordinator.lastSyncToken = syncToken

        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
        }
        return field
    }

    func updateNSView(_ nsView: CustomField, context: Context) {
        context.coordinator.parent = self
        nsView.placeholderString = placeholder
        if context.coordinator.lastSyncToken != syncToken {
            context.coordinator.lastSyncToken = syncToken
            if nsView.stringValue != text {
                nsView.stringValue = text
            }
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
                if let editor = nsView.currentEditor() {
                    let len = (nsView.stringValue as NSString).length
                    editor.selectedRange = NSRange(location: len, length: 0)
                }
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SlashMenuSearchField
        var lastSyncToken: Int = -1

        init(parent: SlashMenuSearchField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if textView.hasMarkedText() { return false }
            if commandSelector == #selector(NSResponder.moveUp(_:)) {
                parent.onMoveUp()
                return true
            }
            if commandSelector == #selector(NSResponder.moveDown(_:)) {
                parent.onMoveDown()
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:))
                || commandSelector == #selector(NSResponder.insertTab(_:)) {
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

@MainActor
private final class SlashMenuAnimState: ObservableObject {
    @Published var isMounted = false
    @Published var shown = false
    @Published var animatePosition = false
    @Published var snapshot = SlashMenuState()
    @Published var localSearchText = ""
    @Published var measuredHeight: CGFloat = 240
    @Published var listContentHeight: CGFloat = 220
    var pendingWork: DispatchWorkItem?
}

struct SlashCommandGlassMenuLayer: View {
    let menu: SlashMenuState
    let containerSize: CGSize
    let onSearchChanged: (String) -> Void
    let onAction: (String, Int) -> Void
    let onRestoreFocus: () -> Void
    @StateObject private var anim = SlashMenuAnimState()

    var body: some View {
        Group {
            if anim.isMounted {
                let s = anim.snapshot
                let menuW: CGFloat = 252
                let margin: CGFloat = 12
                let topSafe: CGFloat = 54
                let bottomSafe: CGFloat = 74
                let gap: CGFloat = 6

                let clampedLeft = min(max(s.anchor.left, margin), max(margin, containerSize.width - menuW - margin))
                let spaceBelow = containerSize.height - bottomSafe - (s.anchor.bottom + gap)
                let spaceAbove = s.anchor.top - gap - topSafe
                let maxAllowedH: CGFloat = {
                    if spaceBelow >= 220 { return min(326, spaceBelow) }
                    if spaceAbove >= 220 { return min(326, spaceAbove) }
                    return max(150, min(326, max(spaceBelow, spaceAbove)))
                }()

                let effectiveH = min(max(anim.measuredHeight, 84), maxAllowedH)
                let rawTop: CGFloat = {
                    if effectiveH <= spaceBelow {
                        return s.anchor.bottom + gap
                    } else if effectiveH <= spaceAbove {
                        return s.anchor.top - effectiveH - gap
                    } else if spaceAbove >= spaceBelow {
                        return max(topSafe, s.anchor.top - effectiveH - gap)
                    } else {
                        return min(containerSize.height - bottomSafe - effectiveH, s.anchor.bottom + gap)
                    }
                }()
                let clampedTop = min(max(rawTop, topSafe), max(topSafe, containerSize.height - bottomSafe - effectiveH))

                ZStack(alignment: .topLeading) {
                    if s.showSearchInput {
                        Color.black.opacity(0.001)
                            .frame(width: containerSize.width, height: containerSize.height)
                            .onTapGesture {
                                onAction("closeRestoreFocus", -1)
                                onRestoreFocus()
                            }
                    }

                    menuContent(for: s, maxHeight: maxAllowedH)
                        .frame(width: menuW)
                        .background(
                            GeometryReader { cardGeo in
                                Color.clear
                                    .onAppear {
                                        if cardGeo.size.height > 20 {
                                            anim.measuredHeight = cardGeo.size.height
                                        }
                                    }
                                    .onChange(of: cardGeo.size.height) { _, newH in
                                        if newH > 20 {
                                            anim.measuredHeight = newH
                                        }
                                    }
                            }
                        )
                        .scaleEffect(anim.shown ? 1.0 : 0.94, anchor: .center)
                        .opacity(anim.shown ? 1.0 : 0.0)
                        .animation(
                            anim.shown
                                ? .spring(response: 0.20, dampingFraction: 0.86)
                                : .easeOut(duration: 0.12),
                            value: anim.shown
                        )
                        .allowsHitTesting(anim.shown)
                        .padding(.leading, max(0, clampedLeft))
                        .padding(.top, max(0, clampedTop))
                        .animation(
                            anim.animatePosition ? .spring(response: 0.22, dampingFraction: 0.86) : nil,
                            value: CGPoint(x: clampedLeft, y: clampedTop)
                        )
                }
            }
        }
        .onChange(of: menu) { _, newVal in
            let state = anim
            state.pendingWork?.cancel()
            state.pendingWork = nil

            if newVal.visible {
                if state.snapshot.searchSyncToken != newVal.searchSyncToken || !state.shown {
                    state.localSearchText = newVal.searchText
                }
                if !state.shown {
                    state.animatePosition = false
                    state.snapshot = newVal
                    state.isMounted = true
                    let work = DispatchWorkItem { [weak state] in
                        state?.shown = true
                    }
                    state.pendingWork = work
                    DispatchQueue.main.async(execute: work)
                } else {
                    state.animatePosition = true
                    state.snapshot = newVal
                }
            } else if state.isMounted {
                state.animatePosition = false
                state.shown = false
                let work = DispatchWorkItem { [weak state] in
                    guard let state, !state.shown else { return }
                    state.isMounted = false
                }
                state.pendingWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
            }
        }
    }

    @ViewBuilder
    private func menuContent(for state: SlashMenuState, maxHeight: CGFloat) -> some View {
        let chromeHeight: CGFloat = state.showSearchInput ? 44 : 14
        let listMaxH = max(84, min(286, maxHeight - chromeHeight))

        VStack(alignment: .leading, spacing: 0) {
            if state.showSearchInput {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.45))

                    SlashMenuSearchField(
                        placeholder: L10n.t("筛选当前行操作…", "Filter line actions…"),
                        text: Binding(
                            get: { anim.localSearchText },
                            set: { next in
                                anim.localSearchText = next
                                onSearchChanged(next)
                            }
                        ),
                        syncToken: state.searchSyncToken,
                        onMoveUp: { onAction("moveUp", -1) },
                        onMoveDown: { onAction("moveDown", -1) },
                        onSubmit: {
                            onAction("confirmSelected", -1)
                            onRestoreFocus()
                        },
                        onCancel: {
                            onAction("closeRestoreFocus", -1)
                            onRestoreFocus()
                        }
                    )
                    .frame(height: 22)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.horizontal, 4)
                    .padding(.bottom, 4)
            }

            if state.items.isEmpty {
                Text(state.emptyText)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(Color.primary.opacity(0.48))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(state.items) { item in
                                let isFirstDanger = item.isDanger && (item.id == 0 || !state.items[item.id - 1].isDanger)
                                if isFirstDanger && item.id > 0 {
                                    Rectangle()
                                        .fill(Color.primary.opacity(0.08))
                                        .frame(height: 0.5)
                                        .padding(.top, 7)
                                        .padding(.bottom, 5)
                                        .padding(.horizontal, 6)
                                } else {
                                    let showGroupHeader = item.id == 0 || state.items[item.id - 1].group != item.group
                                    if showGroupHeader && !item.groupTitle.isEmpty {
                                        Text(item.groupTitle)
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(Color.primary.opacity(0.42))
                                            .padding(.horizontal, 9)
                                            .padding(.top, item.id == 0 ? 3 : 8)
                                            .padding(.bottom, 2)
                                    }
                                }

                                let isActive = item.id == state.selectedIndex
                                Button {
                                    onAction("selectIndex", item.id)
                                    onRestoreFocus()
                                } label: {
                                    HStack(spacing: 8) {
                                        slashIconView(item: item, isActive: isActive)
                                        Text(item.label)
                                            .font(.system(size: 13, weight: isActive ? .semibold : .medium))
                                            .foregroundStyle(rowTitleColor(item: item, isActive: isActive))
                                            .lineLimit(1)
                                        Spacer(minLength: 6)
                                        if !item.hint.isEmpty {
                                            Text(item.hint)
                                                .font(.system(size: 11, weight: .medium, design: .rounded))
                                                .foregroundStyle(Color.primary.opacity(isActive ? 0.56 : 0.36))
                                                .fixedSize()
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .fill(rowBackgroundColor(item: item, isActive: isActive))
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .id(item.id)
                                .onHover { hovering in
                                    if hovering && item.id != state.selectedIndex {
                                        onAction("hoverIndex", item.id)
                                    }
                                }
                            }
                        }
                        .background(
                            GeometryReader { contentGeo in
                                Color.clear
                                    .onAppear {
                                        if contentGeo.size.height > 10 {
                                            anim.listContentHeight = contentGeo.size.height
                                        }
                                    }
                                    .onChange(of: contentGeo.size.height) { _, newH in
                                        if newH > 10 {
                                            anim.listContentHeight = newH
                                        }
                                    }
                            }
                        )
                    }
                    .frame(height: min(max(anim.listContentHeight, 36), listMaxH))
                    .onChange(of: state.scrollSelectionToken) { _, _ in
                        withAnimation(.easeOut(duration: 0.10)) {
                            proxy.scrollTo(state.selectedIndex)
                        }
                    }
                }
            }
        }
        .padding(7)
        .editorLiquidGlassCard(cornerRadius: 18)
    }

    private func rowTitleColor(item: SlashMenuItem, isActive: Bool) -> Color {
        if item.isDanger {
            return Color(nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(calibratedRed: 1.0, green: 0.44, blue: 0.40, alpha: 1.0)
                    : NSColor(calibratedRed: 0.84, green: 0.19, blue: 0.15, alpha: 1.0)
            })
        }
        return Color.primary.opacity(isActive ? 0.96 : 0.86)
    }

    private func rowBackgroundColor(item: SlashMenuItem, isActive: Bool) -> Color {
        guard isActive else { return .clear }
        if item.isDanger {
            return Color.red.opacity(0.13)
        }
        return Color.raycastPanelHighlightRow
    }

    @ViewBuilder
    private func slashIconView(item: SlashMenuItem, isActive: Bool) -> some View {
        let iconColor: Color = item.isDanger
            ? rowTitleColor(item: item, isActive: isActive)
            : Color.primary.opacity(isActive ? 0.88 : 0.62)

        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(item.isDanger ? Color.red.opacity(0.10) : Color.primary.opacity(0.06))
                .frame(width: 22, height: 22)

            if let symbol = slashSymbolName(for: item.commandId) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(iconColor)
            } else {
                Text(item.iconText)
                    .font(.system(size: item.iconText.count > 1 ? 10 : 12, weight: .bold, design: .rounded))
                    .foregroundStyle(iconColor)
            }
        }
    }

    private func slashSymbolName(for commandId: String) -> String? {
        switch commandId {
        case "taskList": return "checkmark.square"
        case "bulletList": return "list.bullet"
        case "orderedList": return "list.number"
        case "blockquote": return "text.quote"
        case "codeBlock": return "chevron.left.forwardslash.chevron.right"
        case "divider": return "minus"
        case "image": return "photo"
        case "table": return "tablecells"
        case "dueDate": return "calendar.badge.clock"
        case "date": return "calendar"
        case "comment": return "text.bubble"
        case "duplicateLine": return "doc.on.doc"
        case "deleteLine": return "trash"
        default: return nil
        }
    }
}

// MARK: - 定时任务日历小图标：悬停原生 Liquid Glass 胶囊提示

@MainActor
private final class DueDateTooltipAnimState: ObservableObject {
    @Published var isMounted = false
    @Published var shown = false
    @Published var animatePosition = false
    @Published var date = ""
    @Published var time = ""
    @Published var urgency = "future"
    @Published var anchorX: CGFloat = 0
    @Published var anchorY: CGFloat = 0
    var pendingWork: DispatchWorkItem?
}

struct DueDateGlassTooltipLayer: View {
    let tooltip: DueDateTooltipState
    let containerSize: CGSize
    @StateObject private var anim = DueDateTooltipAnimState()
    @StateObject private var measuredSize = LocalState(CGSize(width: 140, height: 26))

    var body: some View {
        Group {
            if anim.isMounted, !anim.date.isEmpty {
                let popW = max(measuredSize.value.width, 112)
                let popH = max(measuredSize.value.height, 25)
                let margin: CGFloat = 12
                let clampedLeft = min(
                    max(anim.anchorX - popW * 0.5, margin),
                    max(margin, containerSize.width - popW - margin)
                )
                let flipBelow = anim.anchorY < 76
                let targetTop = flipBelow ? (anim.anchorY + 12) : (anim.anchorY - popH - 12)

                tooltipPill
                    .background(
                        GeometryReader { g in
                            Color.clear
                                .onAppear {
                                    if g.size.width > 10 { measuredSize.value = g.size }
                                }
                                .onChange(of: g.size) { _, newSize in
                                    if newSize.width > 10 { measuredSize.value = newSize }
                                }
                        }
                    )
                    .scaleEffect(anim.shown ? 1.0 : 0.89, anchor: flipBelow ? .top : .bottom)
                    .offset(y: anim.shown ? 0 : (flipBelow ? -5 : 5))
                    .opacity(anim.shown ? 1.0 : 0.0)
                    .padding(.leading, max(0, clampedLeft))
                    .padding(.top, max(0, targetTop))
                    .animation(
                        anim.animatePosition ? .spring(response: 0.24, dampingFraction: 0.84) : nil,
                        value: CGPoint(x: clampedLeft, y: targetTop)
                    )
            }
        }
        .allowsHitTesting(false)
        .onChange(of: tooltip) { _, newVal in
            let state = anim
            state.pendingWork?.cancel()
            state.pendingWork = nil

            if newVal.visible, !newVal.date.isEmpty {
                if !state.shown {
                    state.animatePosition = false
                    state.date = newVal.date
                    state.time = newVal.time
                    state.urgency = newVal.urgency
                    state.anchorX = newVal.anchorX
                    state.anchorY = newVal.anchorY
                    state.isMounted = true
                    let work = DispatchWorkItem { [weak state] in
                        guard let state else { return }
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) {
                            state.shown = true
                        }
                    }
                    state.pendingWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: work)
                } else {
                    state.animatePosition = true
                    state.date = newVal.date
                    state.time = newVal.time
                    state.urgency = newVal.urgency
                    state.anchorX = newVal.anchorX
                    state.anchorY = newVal.anchorY
                }
            } else if state.isMounted {
                state.animatePosition = false
                withAnimation(.easeOut(duration: 0.14)) {
                    state.shown = false
                }
                let work = DispatchWorkItem { [weak state] in
                    guard let state, !state.shown else { return }
                    state.isMounted = false
                }
                state.pendingWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.17, execute: work)
            }
        }
    }

    private var accentColor: Color {
        switch anim.urgency {
        case "overdue":
            return Color(nsColor: NSColor(name: nil) { app in
                app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(calibratedRed: 1.0, green: 0.37, blue: 0.34, alpha: 1.0)
                    : NSColor(calibratedRed: 0.89, green: 0.22, blue: 0.21, alpha: 1.0)
            })
        case "today":
            return Color(nsColor: NSColor(name: nil) { app in
                app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(calibratedRed: 1.0, green: 0.64, blue: 0.23, alpha: 1.0)
                    : NSColor(calibratedRed: 0.90, green: 0.49, blue: 0.13, alpha: 1.0)
            })
        default:
            return Color(nsColor: NSColor(name: nil) { app in
                app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(calibratedRed: 0.36, green: 0.55, blue: 1.0, alpha: 1.0)
                    : NSColor(calibratedRed: 0.16, green: 0.35, blue: 0.94, alpha: 1.0)
            })
        }
    }

    private var relativeLabel: String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        guard let targetDate = fmt.date(from: anim.date) else { return anim.date }
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())
        let targetStart = cal.startOfDay(for: targetDate)
        let diff = cal.dateComponents([.day], from: todayStart, to: targetStart).day ?? 0

        if diff == 0 {
            return anim.time.isEmpty ? L10n.t("今天到期", "Due Today") : L10n.t("今天 \(anim.time)", "Today \(anim.time)")
        } else if diff == 1 {
            return anim.time.isEmpty ? L10n.t("明天", "Tomorrow") : L10n.t("明天 \(anim.time)", "Tomorrow \(anim.time)")
        } else if diff == 2 {
            return anim.time.isEmpty ? L10n.t("后天", "In 2 days") : L10n.t("后天 \(anim.time)", "In 2d \(anim.time)")
        } else if diff == -1 {
            return anim.time.isEmpty ? L10n.t("昨天逾期", "Overdue 1d") : L10n.t("昨天 \(anim.time)", "Yesterday \(anim.time)")
        } else if diff < -1 {
            return L10n.t("逾期 \(-diff) 天", "Overdue \(-diff)d")
        } else {
            return anim.time.isEmpty ? anim.date : "\(anim.date) \(anim.time)"
        }
    }

    private var secondaryDateText: String? {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        guard let targetDate = fmt.date(from: anim.date) else { return nil }
        let cal = Calendar.current
        let diff = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: targetDate)).day ?? 0
        if diff <= 2 {
            return anim.date
        }
        return nil
    }

    private var tooltipPill: some View {
        HStack(spacing: 5.5) {
            Image(systemName: anim.time.isEmpty ? "calendar" : "calendar.badge.clock")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(accentColor)
            Text(relativeLabel)
                .font(.custom("PingFang SC", size: 11.5).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(anim.urgency == "overdue" ? accentColor : Color.primary.opacity(0.92))
            if let secondary = secondaryDateText {
                Text("· \(secondary)")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.primary.opacity(0.52))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(Color(nsColor: NSColor(name: nil) { app in
                    app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                        ? NSColor(calibratedRed: 0.16, green: 0.16, blue: 0.18, alpha: 0.76)
                        : NSColor(calibratedRed: 0.99, green: 0.99, blue: 1.0, alpha: 0.80)
                }))
        )
        .editorLiquidGlassCapsule()
    }
}

// MARK: - 定时任务原生 Liquid Glass 日期与时间选择浮层（`/` 或单击行尾日历图标触发）

@MainActor
private final class DueDatePickerModel: ObservableObject {
    @Published var displayedMonth: Date = Date()
    @Published var selectedDate: Date = Date()
    @Published var enableTime: Bool = false
    @Published var selectedHour: Int = 9
    @Published var selectedMinute: Int = 0
    @Published var lastSessionToken: Int = -1

    func configure(from state: DueDatePickerState) {
        guard state.sessionToken != lastSessionToken else { return }
        lastSessionToken = state.sessionToken
        let cal = Calendar.current
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        if !state.date.isEmpty, let parsed = fmt.date(from: state.date) {
            selectedDate = parsed
            displayedMonth = parsed
        } else {
            // 默认预选明天（最常见定时场景），用户点「今天」或月历一步可改
            let tomorrow = cal.date(byAdding: .day, value: 1, to: Date()) ?? Date()
            selectedDate = tomorrow
            displayedMonth = tomorrow
        }
        if !state.time.isEmpty {
            let parts = state.time.split(separator: ":")
            if parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) {
                enableTime = true
                selectedHour = min(max(h, 0), 23)
                selectedMinute = min(max(m, 0), 59)
            } else {
                enableTime = false
            }
        } else {
            enableTime = false
            selectedHour = 9
            selectedMinute = 0
        }
    }

    var formattedDate: String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: selectedDate)
    }

    var formattedTime: String {
        guard enableTime else { return "" }
        return String(format: "%02d:%02d", selectedHour, selectedMinute)
    }

    func shiftMonth(by delta: Int) {
        if let next = Calendar.current.date(byAdding: .month, value: delta, to: displayedMonth) {
            displayedMonth = next
        }
    }

    func selectOffsetDays(_ days: Int) {
        let cal = Calendar.current
        if let target = cal.date(byAdding: .day, value: days, to: cal.startOfDay(for: Date())) {
            selectedDate = target
            displayedMonth = target
        }
    }

    func selectNextMonday() {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let weekday = cal.component(.weekday, from: today) // 1=Sun, 2=Mon
        let daysUntilNextMonday = ((9 - weekday) % 7) == 0 ? 7 : ((9 - weekday) % 7)
        if let target = cal.date(byAdding: .day, value: daysUntilNextMonday, to: today) {
            selectedDate = target
            displayedMonth = target
        }
    }
}

struct DueDateGlassPickerLayer: View {
    let state: DueDatePickerState
    let containerSize: CGSize
    let onApply: (String, String) -> Void
    let onClear: () -> Void
    let onDismiss: () -> Void

    @StateObject private var model = DueDatePickerModel()

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 7)

    private var weekdays: [String] {
        L10n.isChinese
            ? ["一", "二", "三", "四", "五", "六", "日"]
            : ["M", "T", "W", "T", "F", "S", "S"]
    }

    private var monthHeaderText: String {
        let fmt = DateFormatter()
        if L10n.isChinese {
            fmt.dateFormat = "yyyy年 M月"
        } else {
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "MMM yyyy"
        }
        return fmt.string(from: model.displayedMonth)
    }

    private var monthDays: [Date?] {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month], from: model.displayedMonth)
        guard let firstDay = cal.date(from: comps),
              let range = cal.range(of: .day, in: .month, for: firstDay) else {
            return []
        }
        let weekday = cal.component(.weekday, from: firstDay) // 1=Sun..7=Sat
        let leadingEmpty = (weekday + 5) % 7 // 周一为第 0 列
        var cells: [Date?] = Array(repeating: nil, count: leadingEmpty)
        for day in range {
            if let d = cal.date(byAdding: .day, value: day - 1, to: firstDay) {
                cells.append(d)
            }
        }
        return cells
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if state.visible {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onDismiss()
                    }

                let cardW: CGFloat = 274
                let cardH: CGFloat = model.enableTime ? 344 : 292
                let margin: CGFloat = 12
                let clampedLeft = min(
                    max(state.anchor.midX - cardW * 0.5, margin),
                    max(margin, containerSize.width - cardW - margin)
                )
                let spaceBelow = containerSize.height - state.anchor.bottom - 16
                let showAbove = spaceBelow < cardH && state.anchor.top > cardH + 20
                let rawTop = showAbove ? (state.anchor.top - cardH - 10) : (state.anchor.bottom + 8)
                let clampedTop = min(max(rawTop, 56), max(56, containerSize.height - cardH - 14))

                pickerCard
                    .frame(width: cardW)
                    .padding(.leading, max(0, clampedLeft))
                    .padding(.top, max(0, clampedTop))
                    .transition(.scale(scale: 0.94, anchor: showAbove ? .bottom : .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.82), value: state.visible)
        .onAppear {
            if state.visible { model.configure(from: state) }
        }
        .onChange(of: state) { _, newVal in
            if newVal.visible {
                model.configure(from: newVal)
            }
        }
    }

    private var pickerCard: some View {
        VStack(spacing: 10) {
            // 1. 顶部快捷日期胶囊
            HStack(spacing: 5) {
                quickDatePill(L10n.t("今天", "Today"), offset: 0)
                quickDatePill(L10n.t("明天", "Tomorrow"), offset: 1)
                quickDatePill(L10n.t("后天", "+2d"), offset: 2)
                Button {
                    model.selectNextMonday()
                } label: {
                    Text(L10n.t("下周一", "Next Mon"))
                        .font(.custom("PingFang SC", size: 11).weight(.medium))
                        .foregroundStyle(Color.primary.opacity(0.84))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4.5)
                        .background(Capsule().fill(Color.primary.opacity(0.065)))
                }
                .buttonStyle(.plain)
            }

            // 2. 月份切换栏
            HStack {
                Button {
                    model.shiftMonth(by: -1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.66))
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)

                Spacer()

                Text(monthHeaderText)
                    .font(.custom("PingFang SC", size: 12.5).weight(.semibold))
                    .foregroundStyle(Color.primary.opacity(0.90))

                Spacer()

                Button {
                    model.shiftMonth(by: 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.66))
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
            }

            // 3. 迷你日历网格
            VStack(spacing: 4) {
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(Array(weekdays.enumerated()), id: \.offset) { _, wd in
                        Text(wd)
                            .font(.custom("PingFang SC", size: 10.5).weight(.medium))
                            .foregroundStyle(Color.primary.opacity(0.42))
                            .frame(height: 16)
                    }
                }

                LazyVGrid(columns: columns, spacing: 3) {
                    ForEach(Array(monthDays.enumerated()), id: \.offset) { _, dateOpt in
                        if let date = dateOpt {
                            let isSelected = Calendar.current.isDate(date, inSameDayAs: model.selectedDate)
                            let isToday = Calendar.current.isDateInToday(date)
                            Button {
                                model.selectedDate = date
                            } label: {
                                Text("\(Calendar.current.component(.day, from: date))")
                                    .font(.system(size: 12, weight: isSelected || isToday ? .semibold : .regular, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(
                                        isSelected
                                            ? Color.white
                                            : (isToday ? Color.accentColor : Color.primary.opacity(0.86))
                                    )
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 24)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(
                                                isSelected
                                                    ? Color.accentColor
                                                    : (isToday ? Color.accentColor.opacity(0.12) : Color.clear)
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                        } else {
                            Color.clear.frame(height: 24)
                        }
                    }
                }
            }

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)

            // 4. 可选具体提醒时间（HH:mm）
            VStack(spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "bell")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(model.enableTime ? Color.accentColor : Color.secondary)
                    Text(L10n.t("精确提醒时间", "Exact Reminder Time"))
                        .font(.custom("PingFang SC", size: 11.5).weight(.medium))
                        .foregroundStyle(Color.primary.opacity(0.84))
                    Spacer()
                    Toggle("", isOn: $model.enableTime)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }

                if model.enableTime {
                    HStack(spacing: 5) {
                        timePresetPill("09:00", hour: 9, minute: 0)
                        timePresetPill("14:00", hour: 14, minute: 0)
                        timePresetPill("18:00", hour: 18, minute: 0)
                        Spacer(minLength: 4)
                        HStack(spacing: 3) {
                            Menu {
                                ForEach(0..<24, id: \.self) { h in
                                    Button(String(format: "%02d 时", h)) { model.selectedHour = h }
                                }
                            } label: {
                                Text(String(format: "%02d", model.selectedHour))
                                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.primary.opacity(0.88))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3.5)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.08)))
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()

                            Text(":")
                                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                .foregroundStyle(Color.primary.opacity(0.55))

                            Menu {
                                ForEach(Array(stride(from: 0, to: 60, by: 5)), id: \.self) { m in
                                    Button(String(format: "%02d 分", m)) { model.selectedMinute = m }
                                }
                            } label: {
                                Text(String(format: "%02d", model.selectedMinute))
                                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.primary.opacity(0.88))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3.5)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.08)))
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                        }
                    }
                }
            }

            // 5. 底部操作栏（清除 / 取消 / 确定）
            HStack(spacing: 6) {
                if state.hasExisting {
                    Button {
                        onClear()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "trash")
                                .font(.system(size: 10.5, weight: .medium))
                            Text(L10n.t("移除", "Clear"))
                                .font(.custom("PingFang SC", size: 11.5).weight(.medium))
                        }
                        .foregroundStyle(Color.red.opacity(0.86))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.red.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                Button {
                    onDismiss()
                } label: {
                    Text(L10n.t("取消", "Cancel"))
                        .font(.custom("PingFang SC", size: 11.5).weight(.medium))
                        .foregroundStyle(Color.primary.opacity(0.68))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)

                Button {
                    onApply(model.formattedDate, model.formattedTime)
                } label: {
                    Text(L10n.t("确定", "Set"))
                        .font(.custom("PingFang SC", size: 11.5).weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.accentColor))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(nsColor: NSColor(name: nil) { app in
                    app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                        ? NSColor(calibratedRed: 0.14, green: 0.14, blue: 0.16, alpha: 0.84)
                        : NSColor(calibratedRed: 0.985, green: 0.988, blue: 0.995, alpha: 0.86)
                }))
        )
        .editorLiquidGlassCard(cornerRadius: 18)
    }

    private func quickDatePill(_ title: String, offset: Int) -> some View {
        let target = Calendar.current.date(byAdding: .day, value: offset, to: Calendar.current.startOfDay(for: Date()))
        let active = target.map { Calendar.current.isDate($0, inSameDayAs: model.selectedDate) } ?? false
        return Button {
            model.selectOffsetDays(offset)
        } label: {
            Text(title)
                .font(.custom("PingFang SC", size: 11).weight(.medium))
                .foregroundStyle(active ? Color.white : Color.primary.opacity(0.84))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4.5)
                .background(Capsule().fill(active ? Color.accentColor : Color.primary.opacity(0.065)))
        }
        .buttonStyle(.plain)
    }

    private func timePresetPill(_ title: String, hour: Int, minute: Int) -> some View {
        let active = model.selectedHour == hour && model.selectedMinute == minute
        return Button {
            model.selectedHour = hour
            model.selectedMinute = minute
        } label: {
            Text(title)
                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(active ? Color.white : Color.primary.opacity(0.76))
                .padding(.horizontal, 6.5)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(active ? Color.accentColor : Color.primary.opacity(0.065)))
        }
        .buttonStyle(.plain)
    }
}
