import AppKit
import Carbon
import SwiftUI
import WebKit

/// 自定义无边框 26pt 大圆角浮窗：支持键鼠聚焦、四边缩放、全套面板快捷键
@MainActor
final class ObsidianNoteWindow: NSWindow {
    var shortcutHandler: ((NoteWindowShortcut) -> Bool)?
    var closeHandler: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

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

    init(session: NoteWindowSession, isPrimary: Bool, frame: NSRect? = nil) {
        self.session = session
        self.isPrimary = isPrimary

        let defaultSize = NSSize(width: 440, height: 640)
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
            self?.window?.miniaturize(nil)
        }
        session.onWindowZoom = { [weak self] in
            self?.window?.zoom(nil)
        }

        let rootView = NoteView(session: session)
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        window.contentView = hostingView

        applyAlwaysOnTop(session.isAlwaysOnTop)
        session.onAlwaysOnTopChanged = { [weak self] alwaysOnTop in
            self?.applyAlwaysOnTop(alwaysOnTop)
        }

        if isPrimary {
            window.setFrameAutosaveName("ObsidianNotes.PrimaryWindowFrame")
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyAlwaysOnTop(_ enabled: Bool) {
        window?.level = enabled ? NSWindow.Level(rawValue: 8) : .normal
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

    func windowDidBecomeKey(_ notification: Notification) {
        session.isWindowFocused = true
        session.syncManager.refreshIfChangedOnDisk()
    }

    func windowDidResignKey(_ notification: Notification) {
        session.isWindowFocused = false
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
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
