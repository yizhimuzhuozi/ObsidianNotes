import AppKit
import Carbon
import SwiftUI
import WebKit

extension Notification.Name {
    static let obsidianNoteWindowLiveResizeChanged = Notification.Name("ObsidianNotes.WindowLiveResizeChanged")
}

// MARK: - 窗口边缘缩放方向与原生热区视图

private enum WindowResizeEdge: Equatable {
    case none
    case left, right, top, bottom
    case topLeft, topRight, bottomLeft, bottomRight

    @MainActor
    var cursor: NSCursor {
        if #available(macOS 15.0, *) {
            switch self {
            case .left:
                return .frameResize(position: .left, directions: .all)
            case .right:
                return .frameResize(position: .right, directions: .all)
            case .top:
                return .frameResize(position: .top, directions: .all)
            case .bottom:
                return .frameResize(position: .bottom, directions: .all)
            case .topLeft:
                return .frameResize(position: .topLeft, directions: .all)
            case .topRight:
                return .frameResize(position: .topRight, directions: .all)
            case .bottomLeft:
                return .frameResize(position: .bottomLeft, directions: .all)
            case .bottomRight:
                return .frameResize(position: .bottomRight, directions: .all)
            case .none:
                return .arrow
            }
        } else {
            switch self {
            case .left, .right:
                return .resizeLeftRight
            case .top, .bottom:
                return .resizeUpDown
            case .topLeft, .bottomRight:
                return Self.diagonalNWSECursor
            case .topRight, .bottomLeft:
                return Self.diagonalNESWCursor
            case .none:
                return .arrow
            }
        }
    }

    @MainActor private static let diagonalNWSECursor: NSCursor = makeDiagonalCursor(nwse: true)
    @MainActor private static let diagonalNESWCursor: NSCursor = makeDiagonalCursor(nwse: false)

    private static func makeDiagonalCursor(nwse: Bool) -> NSCursor {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { rect in
            NSGraphicsContext.saveGraphicsState()
            let transform = NSAffineTransform()
            transform.translateX(by: rect.midX, yBy: rect.midY)
            transform.rotate(byDegrees: nwse ? -45 : 45)
            transform.concat()

            let path = NSBezierPath()
            // 水平双箭头（旋转 45° 后成为斜向双箭头）
            path.move(to: NSPoint(x: -7, y: 0))
            path.line(to: NSPoint(x: -3.2, y: 3.4))
            path.line(to: NSPoint(x: -3.2, y: 1.3))
            path.line(to: NSPoint(x: 3.2, y: 1.3))
            path.line(to: NSPoint(x: 3.2, y: 3.4))
            path.line(to: NSPoint(x: 7, y: 0))
            path.line(to: NSPoint(x: 3.2, y: -3.4))
            path.line(to: NSPoint(x: 3.2, y: -1.3))
            path.line(to: NSPoint(x: -3.2, y: -1.3))
            path.line(to: NSPoint(x: -3.2, y: -3.4))
            path.close()

            NSColor.white.setStroke()
            path.lineWidth = 2.0
            path.lineJoinStyle = .round
            path.stroke()

            NSColor.black.setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        return NSCursor(image: img, hotSpot: NSPoint(x: 9, y: 9))
    }
}

// MARK: - 底部外悬 Auto-size 胶囊视图与面板（既可单击自适应高度，又可按住上下拖拽）

@MainActor
private final class AutoSizePillInteractiveView: NSView {
    var onAutoSizeClick: (() -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragHeightDelta: ((CGFloat) -> Void)?
    var onDragEnded: (() -> Void)?
    var onHoverChanged: ((Bool) -> Void)?

    private let visualEffect = NSVisualEffectView()
    private let tintLayer = CALayer()
    private let borderLayer = CALayer()
    private let stackView = NSStackView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "Auto-size")

    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false
    private var didDrag = false
    private var dragStartMouseY: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var mouseDownCanMoveWindow: Bool { false }

    private func setupUI() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        let pillFrame = bounds.insetBy(dx: 8, dy: 8)
        visualEffect.frame = pillFrame
        visualEffect.autoresizingMask = [.width, .height]
        visualEffect.material = .popover
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.wantsLayer = true
        visualEffect.layer?.cornerRadius = pillFrame.height / 2
        visualEffect.layer?.cornerCurve = .continuous
        visualEffect.layer?.masksToBounds = true
        visualEffect.maskImage = Self.makeCapsuleMask(height: pillFrame.height)

        tintLayer.frame = visualEffect.bounds
        tintLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        tintLayer.cornerRadius = pillFrame.height / 2
        visualEffect.layer?.addSublayer(tintLayer)

        borderLayer.frame = visualEffect.bounds
        borderLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        borderLayer.cornerRadius = pillFrame.height / 2
        borderLayer.borderWidth = 0.75
        visualEffect.layer?.addSublayer(borderLayer)

        // 柔和立体投影
        let shadowHost = NSView(frame: pillFrame)
        shadowHost.autoresizingMask = [.width, .height]
        shadowHost.wantsLayer = true
        shadowHost.layer?.cornerRadius = pillFrame.height / 2
        shadowHost.layer?.shadowColor = NSColor.black.cgColor
        shadowHost.layer?.shadowOpacity = 0.14
        shadowHost.layer?.shadowRadius = 6
        shadowHost.layer?.shadowOffset = CGSize(width: 0, height: -2)
        shadowHost.layer?.backgroundColor = NSColor.clear.cgColor
        shadowHost.addSubview(visualEffect)
        visualEffect.frame = shadowHost.bounds
        addSubview(shadowHost)

        let symConfig = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: "arrow.up.and.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(symConfig)
        iconView.contentTintColor = .secondaryLabelColor

        titleLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.lineBreakMode = .byClipping

        stackView.orientation = .horizontal
        stackView.alignment = .centerY
        stackView.spacing = 4.5
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(iconView)
        stackView.addArrangedSubview(titleLabel)

        visualEffect.addSubview(stackView)
        NSLayoutConstraint.activate([
            stackView.centerXAnchor.constraint(equalTo: visualEffect.centerXAnchor),
            stackView.centerYAnchor.constraint(equalTo: visualEffect.centerYAnchor)
        ])

        updateAppearanceColors()
    }

    private static func makeCapsuleMask(height: CGFloat) -> NSImage {
        let radius = height / 2
        let edge = height + 2
        let size = NSSize(width: edge, height: height)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: 0, left: radius, bottom: 0, right: radius)
        image.resizingMode = .stretch
        return image
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceColors()
    }

    private func updateAppearanceColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if isDark {
            let alpha: CGFloat = isPressed ? 0.78 : (isHovered ? 0.68 : 0.56)
            tintLayer.backgroundColor = NSColor(calibratedRed: 0.19, green: 0.19, blue: 0.21, alpha: alpha).cgColor
            borderLayer.borderColor = NSColor.white.withAlphaComponent(isHovered ? 0.22 : 0.13).cgColor
            iconView.contentTintColor = isHovered ? .labelColor : .secondaryLabelColor
            titleLabel.textColor = isHovered ? .labelColor : .secondaryLabelColor
        } else {
            let alpha: CGFloat = isPressed ? 0.88 : (isHovered ? 0.80 : 0.68)
            tintLayer.backgroundColor = NSColor(calibratedRed: 0.96, green: 0.965, blue: 0.975, alpha: alpha).cgColor
            borderLayer.borderColor = NSColor.black.withAlphaComponent(isHovered ? 0.13 : 0.08).cgColor
            iconView.contentTintColor = isHovered ? .labelColor : .secondaryLabelColor
            titleLabel.textColor = isHovered ? .labelColor : .secondaryLabelColor
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds.insetBy(dx: 6, dy: 6),
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearanceColors()
        NSCursor.resizeUpDown.set()
        onHoverChanged?(true)
    }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.resizeUpDown.set()
    }

    override func mouseExited(with event: NSEvent) {
        guard !isPressed else { return }
        isHovered = false
        updateAppearanceColors()
        NSCursor.arrow.set()
        onHoverChanged?(false)
    }

    override func mouseDown(with event: NSEvent) {
        guard let panel = window else { return }
        isPressed = true
        didDrag = false
        dragStartMouseY = NSEvent.mouseLocation.y
        updateAppearanceColors()
        NSCursor.resizeUpDown.set()

        // 使用原生 eventTracking 独占循环，确保向上/向下快速拖拽移出胶囊边界时 100% 跟手不丢事件
        panel.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: NSEvent.foreverDuration, mode: .eventTracking) { [weak self] trackedEvent, stop in
            guard let self, let trackedEvent else {
                stop.pointee = true
                return
            }
            switch trackedEvent.type {
            case .leftMouseDragged:
                let deltaY = NSEvent.mouseLocation.y - self.dragStartMouseY
                if !self.didDrag && abs(deltaY) > 3.0 {
                    self.didDrag = true
                    self.onDragBegan?()
                }
                if self.didDrag {
                    NSCursor.resizeUpDown.set()
                    self.onDragHeightDelta?(deltaY)
                }
            case .leftMouseUp:
                stop.pointee = true
            default:
                break
            }
        }

        let wasDrag = didDrag
        isPressed = false
        didDrag = false
        updateAppearanceColors()

        if wasDrag {
            onDragEnded?()
        } else {
            onAutoSizeClick?()
        }

        let screenPt = NSEvent.mouseLocation
        let winPt = panel.convertPoint(fromScreen: screenPt)
        let local = convert(winPt, from: nil)
        if !bounds.insetBy(dx: 6, dy: 6).contains(local) {
            isHovered = false
            updateAppearanceColors()
            NSCursor.arrow.set()
            onHoverChanged?(false)
        }
    }
}

/// 独立无焦点透明子窗口，用于承载底部外悬 Auto-size 胶囊（不抢主窗口焦点、不被 26pt 圆角裁切）
@MainActor
private final class AutoSizePillPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 自定义无边框 26pt 大圆角浮窗：支持键鼠聚焦、四边/四角丝滑缩放、全套面板快捷键
@MainActor
final class ObsidianNoteWindow: NSWindow {
    var shortcutHandler: ((NoteWindowShortcut) -> Bool)?
    var closeHandler: (() -> Void)?
    var onLiveResizeChanged: ((Bool) -> Void)?
    var onFrameDragged: ((NSRect) -> Void)?

    private let resizeEdgeThickness: CGFloat = 9.0
    private let resizeCornerZone: CGFloat = 18.0
    private var hoveredResizeEdge: WindowResizeEdge = .none
    private var activeResizeEdge: WindowResizeEdge = .none

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    private func resizeEdge(at windowPoint: NSPoint) -> WindowResizeEdge {
        let w = frame.width
        let h = frame.height
        guard w > resizeCornerZone * 2 && h > resizeCornerZone * 2 else { return .none }

        let x = windowPoint.x
        let y = windowPoint.y
        guard x >= -3 && x <= w + 3 && y >= -3 && y <= h + 3 else { return .none }

        if x < resizeCornerZone && y < resizeCornerZone { return .bottomLeft }
        if x > w - resizeCornerZone && y < resizeCornerZone { return .bottomRight }
        if x < resizeCornerZone && y > h - resizeCornerZone { return .topLeft }
        if x > w - resizeCornerZone && y > h - resizeCornerZone { return .topRight }

        if x < resizeEdgeThickness { return .left }
        if x > w - resizeEdgeThickness { return .right }
        if y < resizeEdgeThickness { return .bottom }
        if y > h - resizeEdgeThickness { return .top }
        return .none
    }

    /// 同步更新边缘缩放光标，返回是否处于边缘热区（供外部事件监测防止 WKWebView 覆盖光标）
    @discardableResult
    func updateResizeCursor(atScreenPoint screenPoint: NSPoint) -> Bool {
        guard isVisible, activeResizeEdge == .none else { return activeResizeEdge != .none }
        let local = convertPoint(fromScreen: screenPoint)
        let next = resizeEdge(at: local)
        if next != hoveredResizeEdge {
            hoveredResizeEdge = next
            if next == .none {
                NSCursor.arrow.set()
            } else {
                next.cursor.set()
            }
        } else if next != .none {
            next.cursor.set()
        }
        return next != .none
    }

    private func computeResizedFrame(
        startFrame: NSRect,
        edge: WindowResizeEdge,
        dx: CGFloat,
        dy: CGFloat
    ) -> NSRect {
        let minW = max(minSize.width, 320)
        let minH = max(minSize.height, 300)

        var newX = startFrame.origin.x
        var newY = startFrame.origin.y
        var newW = startFrame.size.width
        var newH = startFrame.size.height

        switch edge {
        case .left, .topLeft, .bottomLeft:
            newW = max(minW, startFrame.width - dx)
            newX = startFrame.maxX - newW
        case .right, .topRight, .bottomRight:
            newW = max(minW, startFrame.width + dx)
        default:
            break
        }

        switch edge {
        case .bottom, .bottomLeft, .bottomRight:
            newH = max(minH, startFrame.height - dy)
            newY = startFrame.maxY - newH
        case .top, .topLeft, .topRight:
            newH = max(minH, startFrame.height + dy)
        default:
            break
        }

        return NSRect(x: round(newX), y: round(newY), width: round(newW), height: round(newH))
    }

    private func beginInteractiveResize(edge targetEdge: WindowResizeEdge) {
        activeResizeEdge = targetEdge
        let startMouse = NSEvent.mouseLocation
        let startFrame = frame
        targetEdge.cursor.set()
        onLiveResizeChanged?(true)

        // 使用原生 eventTracking 循环，确保向上/向下/左右快速拖出窗口边界时 100% 持续跟手
        trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: NSEvent.foreverDuration, mode: .eventTracking) { [weak self] event, stop in
            guard let self, let event else {
                stop.pointee = true
                return
            }
            switch event.type {
            case .leftMouseDragged:
                let current = NSEvent.mouseLocation
                let nextFrame = self.computeResizedFrame(
                    startFrame: startFrame,
                    edge: targetEdge,
                    dx: current.x - startMouse.x,
                    dy: current.y - startMouse.y
                )
                self.setFrame(nextFrame, display: true, animate: false)
                targetEdge.cursor.set()
                self.onFrameDragged?(nextFrame)
            case .leftMouseUp:
                stop.pointee = true
            default:
                break
            }
        }

        activeResizeEdge = .none
        onLiveResizeChanged?(false)
        if !frameAutosaveName.isEmpty {
            saveFrame(usingName: frameAutosaveName)
        }
        updateResizeCursor(atScreenPoint: NSEvent.mouseLocation)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .mouseMoved:
            if activeResizeEdge == .none {
                let next = resizeEdge(at: event.locationInWindow)
                if next != .none {
                    hoveredResizeEdge = next
                    next.cursor.set()
                    // 阻断传给下层 WKWebView，避免其将缩放光标覆盖回箭头或 I-beam
                    return
                } else if hoveredResizeEdge != .none {
                    hoveredResizeEdge = .none
                    NSCursor.arrow.set()
                }
            }
            super.sendEvent(event)

        case .cursorUpdate:
            if activeResizeEdge != .none {
                activeResizeEdge.cursor.set()
                return
            }
            let next = resizeEdge(at: event.locationInWindow)
            if next != .none {
                hoveredResizeEdge = next
                next.cursor.set()
                return
            }
            super.sendEvent(event)

        case .mouseExited:
            if activeResizeEdge == .none && hoveredResizeEdge != .none {
                hoveredResizeEdge = .none
                NSCursor.arrow.set()
            }
            super.sendEvent(event)

        case .leftMouseDown:
            let targetEdge = resizeEdge(at: event.locationInWindow)
            if targetEdge != .none {
                beginInteractiveResize(edge: targetEdge)
                return
            }
            super.sendEvent(event)

        default:
            super.sendEvent(event)
        }
    }

    override func performClose(_ sender: Any?) {
        if let closeHandler {
            closeHandler()
        } else {
            orderOut(nil)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let keyCode = Int(event.keyCode)

            if flags == .command && keyCode == kVK_ANSI_W {
                performClose(nil)
                return true
            }
            if flags == .command && keyCode == kVK_ANSI_F {
                if shortcutHandler?(.find) == true { return true }
            }
            if flags == .command && keyCode == kVK_ANSI_K {
                if shortcutHandler?(.toggleCommandPalette) == true { return true }
            }
            if flags == .command && keyCode == kVK_ANSI_P {
                if shortcutHandler?(.toggleNotesList) == true { return true }
            }
            if flags == [.command, .shift] && keyCode == kVK_ANSI_P {
                if shortcutHandler?(.togglePinWindow) == true { return true }
            }
            if flags == .command && keyCode == kVK_ANSI_O {
                if shortcutHandler?(.pinFile) == true { return true }
            }
            if flags == .command && keyCode == kVK_ANSI_N {
                if shortcutHandler?(.newNote) == true { return true }
            }
            if flags == [.command, .shift] && keyCode == kVK_ANSI_N {
                if shortcutHandler?(.openInNewWindow) == true { return true }
            }
            if flags == [.command, .shift] && keyCode == kVK_ANSI_O {
                if shortcutHandler?(.openInObsidian) == true { return true }
            }
            if flags == [.command, .option] && keyCode == kVK_ANSI_R {
                if shortcutHandler?(.revealInFinder) == true { return true }
            }
            if flags == [.command, .shift] && keyCode == kVK_ANSI_C {
                if shortcutHandler?(.copyMarkdown) == true { return true }
            }
            if flags == [.command, .shift] && keyCode == kVK_ANSI_D {
                if shortcutHandler?(.copyPath) == true { return true }
            }
            if flags == .command && keyCode == kVK_ANSI_Slash {
                if shortcutHandler?(.toggleSlashMenu) == true { return true }
            }
            if flags == .command && keyCode == kVK_ANSI_L {
                if shortcutHandler?(.toggleWikiLinkMenu) == true { return true }
            }
            if flags == .command && keyCode == kVK_ANSI_LeftBracket {
                if shortcutHandler?(.navigateBack) == true { return true }
            }
            if flags == .command && keyCode == kVK_ANSI_RightBracket {
                if shortcutHandler?(.navigateForward) == true { return true }
            }
            if flags.isEmpty && keyCode == kVK_Escape {
                if shortcutHandler?(.escape) == true { return true }
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class NoteWindowController: NSWindowController, NSWindowDelegate {
    let session: NoteWindowSession
    let isPrimary: Bool
    var onCloseAuxiliary: ((NoteWindowController) -> Void)?
    private var visibilityToken: UInt64 = 0
    private(set) var isEffectivelyVisible: Bool = false

    // 底部外悬 Auto-size 胶囊子窗口与悬停监测
    private var autoSizePillPanel: AutoSizePillPanel?
    private var autoSizePillVisible: Bool = false
    private var isDraggingAutoSizePill: Bool = false
    private var isHoveringAutoSizePill: Bool = false
    private var pillDragStartFrame: NSRect = .zero
    private var autoSizeHideWorkItem: DispatchWorkItem?
    private nonisolated(unsafe) var localMouseMonitor: Any?
    private nonisolated(unsafe) var globalMouseMonitor: Any?

    private let pillPanelSize = NSSize(width: 114, height: 44)
    private static let defaultWindowSize = NSSize(width: 440, height: 640)

    init(session: NoteWindowSession, isPrimary: Bool, frame: NSRect? = nil) {
        self.session = session
        self.isPrimary = isPrimary

        let defaultSize = Self.defaultWindowSize
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: screenFrame.maxX - defaultSize.width - 42,
            y: screenFrame.midY - defaultSize.height / 2 + 20
        )
        let initialRect = frame ?? NSRect(origin: origin, size: defaultSize)

        // 使用 borderless + resizable + fullSizeContentView，精准掌控 26pt 超椭圆大圆角与原生窗口阴影
        let window = ObsidianNoteWindow(
            contentRect: initialRect,
            styleMask: [.borderless, .resizable, .miniaturizable, .closable],
            backing: .buffered,
            defer: false
        )

        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 340, height: 340)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true

        window.shortcutHandler = { [weak session] shortcut in
            session?.onWindowShortcut?(shortcut) ?? false
        }

        super.init(window: window)
        window.delegate = self

        // 绑定交通灯与 ⌘W 窗口动作回调（点红点/⌘W 平滑淡出隐藏，绝不退出 App）
        let handleHideOrClose: @MainActor () -> Void = { [weak self] in
            guard let self, let win = self.window else { return }
            self.hideAutoSizePill(immediate: true)
            if self.isPrimary {
                self.hideAnimated()
            } else {
                self.visibilityToken &+= 1
                self.isEffectivelyVisible = false
                self.onCloseAuxiliary?(self)
                win.orderOut(nil)
                win.close()
            }
        }
        session.onWindowClose = handleHideOrClose
        window.closeHandler = handleHideOrClose
        session.onWindowMinimize = { [weak self] in
            self?.hideAutoSizePill(immediate: true)
            self?.window?.miniaturize(nil)
        }
        session.onWindowZoom = { [weak self] in
            self?.window?.zoom(nil)
        }

        let rootView = NoteView(session: session)
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.sizingOptions = []
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        window.contentView = hostingView
        window.acceptsMouseMovedEvents = true
        window.onLiveResizeChanged = { [weak self] isResizing in
            self?.notifyLiveResize(isResizing)
        }
        window.onFrameDragged = { [weak self] _ in
            self?.repositionAutoSizePill()
        }

        applyAlwaysOnTop(session.isAlwaysOnTop)
        session.onAlwaysOnTopChanged = { [weak self] alwaysOnTop in
            self?.applyAlwaysOnTop(alwaysOnTop)
        }

        if isPrimary {
            window.setFrameAutosaveName("ObsidianNotes.PrimaryWindowFrame")
        }

        setupAutoSizePill()
        installBottomEdgeHoverMonitors()
    }

    deinit {
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
        }
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func notifyLiveResize(_ isResizing: Bool) {
        guard let window else { return }
        NotificationCenter.default.post(
            name: .obsidianNoteWindowLiveResizeChanged,
            object: window,
            userInfo: ["isResizing": isResizing]
        )
    }

    // MARK: - 底部外悬 Auto-size 胶囊（单击自适应高度 + 按住上下拖拽缩放）

    private func setupAutoSizePill() {
        let panel = AutoSizePillPanel(
            contentRect: NSRect(origin: .zero, size: pillPanelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.alphaValue = 0

        let pillView = AutoSizePillInteractiveView(frame: NSRect(origin: .zero, size: pillPanelSize))
        pillView.autoresizingMask = [.width, .height]
        pillView.onHoverChanged = { [weak self] hovering in
            guard let self else { return }
            self.isHoveringAutoSizePill = hovering
            if hovering {
                self.autoSizeHideWorkItem?.cancel()
            } else if !self.isDraggingAutoSizePill {
                self.scheduleHideAutoSizePill()
            }
        }
        pillView.onAutoSizeClick = { [weak self] in
            self?.performAutoSize()
        }
        pillView.onDragBegan = { [weak self] in
            guard let self, let win = self.window else { return }
            self.isDraggingAutoSizePill = true
            self.autoSizeHideWorkItem?.cancel()
            self.pillDragStartFrame = win.frame
            self.notifyLiveResize(true)
        }
        pillView.onDragHeightDelta = { [weak self] deltaY in
            guard let self, let win = self.window else { return }
            let minH = max(win.minSize.height, 340)
            let proposedH = self.pillDragStartFrame.height - deltaY
            let newH = max(minH, round(proposedH))
            let newY = self.pillDragStartFrame.maxY - newH
            let nextFrame = NSRect(
                x: self.pillDragStartFrame.origin.x,
                y: newY,
                width: self.pillDragStartFrame.width,
                height: newH
            )
            win.setFrame(nextFrame, display: true, animate: false)
            self.repositionAutoSizePill()
        }
        pillView.onDragEnded = { [weak self] in
            guard let self, let win = self.window else { return }
            self.isDraggingAutoSizePill = false
            self.notifyLiveResize(false)
            if !win.frameAutosaveName.isEmpty {
                win.saveFrame(usingName: win.frameAutosaveName)
            }
            self.evaluateBottomEdgeHover(at: NSEvent.mouseLocation)
        }

        panel.contentView = pillView
        self.autoSizePillPanel = panel
    }

    private func installBottomEdgeHoverMonitors() {
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                let pt = NSEvent.mouseLocation
                self.evaluateBottomEdgeHover(at: pt)
                if !self.isHoveringAutoSizePill && !self.isDraggingAutoSizePill {
                    (self.window as? ObsidianNoteWindow)?.updateResizeCursor(atScreenPoint: pt)
                }
            }
            return event
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let pt = NSEvent.mouseLocation
                self.evaluateBottomEdgeHover(at: pt)
                if !self.isHoveringAutoSizePill && !self.isDraggingAutoSizePill {
                    (self.window as? ObsidianNoteWindow)?.updateResizeCursor(atScreenPoint: pt)
                }
            }
        }
    }

    private func evaluateBottomEdgeHover(at screenPoint: NSPoint) {
        guard let window, window.isVisible, isEffectivelyVisible, debugBackdropWindow == nil else {
            if autoSizePillVisible {
                hideAutoSizePill(immediate: true)
            }
            return
        }
        if isDraggingAutoSizePill {
            showAutoSizePill()
            return
        }

        let frame = window.frame
        // 底边触发带：水平留出四角 18pt，垂直覆盖底边内侧 12pt 到外侧 44pt
        let bottomEdgeZone = NSRect(
            x: frame.minX + 18,
            y: frame.minY - 44,
            width: max(0, frame.width - 36),
            height: 56
        )
        let inPillZone: Bool
        if let panel = autoSizePillPanel, autoSizePillVisible {
            inPillZone = panel.frame.insetBy(dx: -6, dy: -6).contains(screenPoint)
        } else {
            inPillZone = false
        }

        if bottomEdgeZone.contains(screenPoint) || inPillZone || isHoveringAutoSizePill {
            showAutoSizePill()
        } else if autoSizePillVisible {
            scheduleHideAutoSizePill()
        }
    }

    private func pillTargetFrame(for windowFrame: NSRect) -> NSRect {
        let x = round(windowFrame.midX - pillPanelSize.width / 2)
        // panel 顶部内有 8pt 阴影留白，故 panel.maxY == windowFrame.minY 时胶囊视觉距底边刚好 8pt
        var y = round(windowFrame.minY - pillPanelSize.height)
        if let visible = window?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame {
            // 若主窗口贴近屏幕底边导致胶囊超出屏幕，自动向上轻贴屏幕底边
            if y + 6 < visible.minY {
                y = visible.minY - 4
            }
        }
        return NSRect(origin: NSPoint(x: x, y: y), size: pillPanelSize)
    }

    private func repositionAutoSizePill() {
        guard let window, let panel = autoSizePillPanel, autoSizePillVisible else { return }
        panel.setFrame(pillTargetFrame(for: window.frame), display: true, animate: false)
    }

    private func showAutoSizePill() {
        guard let window, let panel = autoSizePillPanel else { return }
        autoSizeHideWorkItem?.cancel()
        autoSizeHideWorkItem = nil

        let targetFrame = pillTargetFrame(for: window.frame)
        if !autoSizePillVisible {
            autoSizePillVisible = true
            panel.level = NSWindow.Level(rawValue: window.level.rawValue + 1)
            panel.setFrame(targetFrame.offsetBy(dx: 0, dy: 4), display: false)
            panel.alphaValue = 0
            if panel.parent !== window {
                window.addChildWindow(panel, ordered: .above)
            }
            panel.orderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1.0
                panel.animator().setFrame(targetFrame, display: true)
            }
        } else {
            panel.setFrame(targetFrame, display: true, animate: false)
            if panel.alphaValue < 0.99 {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.12
                    panel.animator().alphaValue = 1.0
                }
            }
        }
    }

    private func scheduleHideAutoSizePill() {
        autoSizeHideWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isDraggingAutoSizePill, !self.isHoveringAutoSizePill else { return }
                self.hideAutoSizePill(immediate: false)
            }
        }
        autoSizeHideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: item)
    }

    private func hideAutoSizePill(immediate: Bool) {
        autoSizeHideWorkItem?.cancel()
        autoSizeHideWorkItem = nil
        guard let panel = autoSizePillPanel, autoSizePillVisible || panel.isVisible else { return }
        autoSizePillVisible = false
        isHoveringAutoSizePill = false

        if immediate {
            if let window, panel.parent === window {
                window.removeChildWindow(panel)
            }
            panel.orderOut(nil)
            panel.alphaValue = 0
            return
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.autoSizePillVisible, let panel = self.autoSizePillPanel else { return }
                if let window = self.window, panel.parent === window {
                    window.removeChildWindow(panel)
                }
                panel.orderOut(nil)
            }
        })
    }

    /// 单击 Auto-size：自适应当前文档真实高度；若已处于自适应高度，再次点击平滑恢复默认大小（440×640）
    private func performAutoSize() {
        guard let window else { return }
        session.editorController.measureIdealContentHeight { [weak self, weak window] measuredHeight in
            guard let self, let window else { return }
            let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let minH = max(window.minSize.height, 340)
            let maxH = max(minH, floor(visible.height * 0.86))
            let currentFrame = window.frame

            let autoH = round(min(max(measuredHeight ?? Self.defaultWindowSize.height, minH), maxH))
            let alreadyAtAutoHeight = abs(currentFrame.height - autoH) <= 4.0

            let targetW: CGFloat
            let targetH: CGFloat
            if alreadyAtAutoHeight {
                // 已贴合内容高度时，再次点击恢复默认尺寸（440×640）
                targetW = Self.defaultWindowSize.width
                targetH = min(Self.defaultWindowSize.height, maxH)
            } else {
                targetW = currentFrame.width
                targetH = autoH
            }

            // 水平以当前中心微调并确保不跑出屏幕；垂直优先保持顶边不动向下伸缩
            var newX = round(currentFrame.midX - targetW / 2)
            newX = min(max(newX, visible.minX + 8), max(visible.minX + 8, visible.maxX - targetW - 8))

            var newY = currentFrame.maxY - targetH
            let minAllowedY = visible.minY + 12
            if newY < minAllowedY {
                newY = minAllowedY
            }
            if newY + targetH > visible.maxY - 8 {
                newY = max(minAllowedY, visible.maxY - 8 - targetH)
            }

            let targetFrame = NSRect(
                x: round(newX),
                y: round(newY),
                width: round(targetW),
                height: round(targetH)
            )
            guard abs(targetFrame.width - currentFrame.width) > 1.5
                    || abs(targetFrame.height - currentFrame.height) > 1.5
                    || abs(targetFrame.origin.x - currentFrame.origin.x) > 1.5
                    || abs(targetFrame.origin.y - currentFrame.origin.y) > 1.5 else {
                return
            }

            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().setFrame(targetFrame, display: true)
                if self.autoSizePillVisible, let panel = self.autoSizePillPanel {
                    panel.animator().setFrame(self.pillTargetFrame(for: targetFrame), display: true)
                }
            }, completionHandler: { [weak window] in
                Task { @MainActor in
                    if let window, !window.frameAutosaveName.isEmpty {
                        window.saveFrame(usingName: window.frameAutosaveName)
                    }
                }
            })
        }
    }

    func applyAlwaysOnTop(_ enabled: Bool) {
        let targetLevel = enabled ? NSWindow.Level(rawValue: 8) : .normal
        window?.level = targetLevel
        autoSizePillPanel?.level = NSWindow.Level(rawValue: targetLevel.rawValue + 1)
    }

    func showAndFocus(focusEnd: Bool = false) {
        guard let window else { return }
        visibilityToken &+= 1
        let wasVisible = window.isVisible && isEffectivelyVisible
        isEffectivelyVisible = true

        NSApp.activate(ignoringOtherApps: true)
        if !wasVisible {
            if !window.isVisible {
                window.alphaValue = 0
            }
            window.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                window.animator().alphaValue = 1.0
            }
        } else {
            window.alphaValue = 1.0
            window.makeKeyAndOrderFront(nil)
        }
        session.isWindowFocused = true
        session.editorController.focus(toEnd: focusEnd)
    }

    func showWithoutStealingFocus() {
        guard let window else { return }
        visibilityToken &+= 1
        let wasVisible = window.isVisible && isEffectivelyVisible
        isEffectivelyVisible = true

        if !wasVisible {
            if !window.isVisible {
                window.alphaValue = 0
            }
            window.orderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                window.animator().alphaValue = 1.0
            }
        } else {
            window.alphaValue = 1.0
            window.orderFront(nil)
        }
    }

    func hideAnimated() {
        guard let window, window.isVisible || isEffectivelyVisible else { return }
        hideAutoSizePill(immediate: true)
        visibilityToken &+= 1
        let token = visibilityToken
        isEffectivelyVisible = false

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.visibilityToken == token else { return }
                window.orderOut(nil)
                window.alphaValue = 1.0
            }
        })
    }

    func windowDidMove(_ notification: Notification) {
        repositionAutoSizePill()
    }

    func windowDidResize(_ notification: Notification) {
        repositionAutoSizePill()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        session.isWindowFocused = true
        session.syncManager.refreshIfChangedOnDisk()
    }

    func windowDidResignKey(_ notification: Notification) {
        session.isWindowFocused = false
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hideAutoSizePill(immediate: true)
        visibilityToken &+= 1
        isEffectivelyVisible = false
        if isPrimary {
            sender.orderOut(nil)
            return false
        } else {
            onCloseAuxiliary?(self)
            return true
        }
    }

    private var debugBackdropWindow: NSWindow?

    /// 调试自拍舞台：在主浮窗下方铺设指定背景图窗口，以便真实捕获 Liquid Glass 实时折射与系统投影
    func installDebugBackdrop(imageURL: URL, windowSize: NSSize = NSSize(width: 460, height: 740), padding: CGFloat = 52) {
        guard let window, let screen = NSScreen.main, let bgImage = NSImage(contentsOf: imageURL) else { return }

        // 固定标准展示尺寸并居中到主屏幕
        let visible = screen.visibleFrame
        let winOrigin = NSPoint(
            x: floor(visible.midX - windowSize.width / 2),
            y: floor(visible.midY - windowSize.height / 2)
        )
        let winFrame = NSRect(origin: winOrigin, size: windowSize)
        window.setFrame(winFrame, display: true)

        let stageFrame = winFrame.insetBy(dx: -padding, dy: -padding)
        let backdrop = NSWindow(
            contentRect: stageFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        backdrop.isOpaque = true
        backdrop.backgroundColor = .black
        backdrop.hasShadow = false
        backdrop.ignoresMouseEvents = true
        backdrop.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backdrop.level = NSWindow.Level(rawValue: window.level.rawValue - 1)

        let stageView = NSView(frame: NSRect(origin: .zero, size: stageFrame.size))
        stageView.wantsLayer = true
        if let cg = bgImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            stageView.layer?.contents = cg
            stageView.layer?.contentsGravity = .resizeAspectFill
            stageView.layer?.masksToBounds = true
        }
        stageView.autoresizingMask = [.width, .height]
        backdrop.contentView = stageView

        backdrop.orderFront(nil)
        window.orderFrontRegardless()
        debugBackdropWindow = backdrop
    }

    func removeDebugBackdrop() {
        debugBackdropWindow?.orderOut(nil)
        debugBackdropWindow = nil
    }

    /// 调试自拍：优先使用真实屏幕合成捕获（保留 Liquid Glass 折射与壁纸背景），无舞台时退回离屏渲染
    func captureDebugSnapshot(to url: URL, completion: @escaping @MainActor () -> Void) {
        guard let window, let contentView = window.contentView else {
            completion()
            return
        }

        if let backdrop = debugBackdropWindow, let screen = NSScreen.screens.first {
            let stageFrame = backdrop.frame
            // AppKit 左下角坐标系 -> screencapture 左上角坐标系（以主屏高度为基准）
            let primaryHeight = screen.frame.height
            let x = Int(round(stageFrame.minX))
            let y = Int(round(primaryHeight - stageFrame.maxY))
            let w = Int(round(stageFrame.width))
            let h = Int(round(stageFrame.height))

            let rawURL = url.deletingPathExtension().appendingPathExtension("raw.png")
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            proc.arguments = ["-x", "-R", "\(x),\(y),\(w),\(h)", rawURL.path]
            try? proc.run()
            proc.waitUntilExit()

            if let rawImg = NSImage(contentsOf: rawURL),
               let cg = rawImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                // 为外层背景图裁剪优雅的连续圆角（展示卡片质感）
                let pxW = cg.width
                let pxH = cg.height
                let scale = CGFloat(pxW) / max(1, stageFrame.width)
                let cornerPx = 24.0 * scale

                if let rep = NSBitmapImageRep(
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
                ) {
                    NSGraphicsContext.saveGraphicsState()
                    if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                        NSGraphicsContext.current = ctx
                        let rect = NSRect(x: 0, y: 0, width: pxW, height: pxH)
                        NSColor.clear.setFill()
                        rect.fill()
                        let clip = NSBezierPath(roundedRect: rect, xRadius: cornerPx, yRadius: cornerPx)
                        clip.addClip()
                        ctx.cgContext.draw(cg, in: rect)
                    }
                    NSGraphicsContext.restoreGraphicsState()
                    if let png = rep.representation(using: .png, properties: [:]) {
                        try? png.write(to: url)
                    }
                }
            }
            try? FileManager.default.removeItem(at: rawURL)
            completion()
            return
        }

        let bounds = contentView.bounds
        guard let baseRep = contentView.bitmapImageRepForCachingDisplay(in: bounds) else {
            completion()
            return
        }
        contentView.cacheDisplay(in: bounds, to: baseRep)

        let finalImage = NSImage(size: bounds.size)
        finalImage.lockFocus()
        NSColor(calibratedRed: 0.14, green: 0.19, blue: 0.27, alpha: 1.0).setFill()
        bounds.fill()
        let clip = NSBezierPath(roundedRect: bounds, xRadius: 26, yRadius: 26)
        clip.addClip()
        NSColor(calibratedRed: 0.87, green: 0.89, blue: 0.92, alpha: 0.94).setFill()
        bounds.fill()
        baseRep.draw(in: bounds)
        finalImage.unlockFocus()

        if let tiff = finalImage.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
        completion()
    }
}
