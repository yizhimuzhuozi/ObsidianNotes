import AppKit
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var primaryWindowController: NoteWindowController?
    private var auxiliaryWindows: [NoteWindowController] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 单实例保护：如果已有旧实例在运行，自动结束旧实例，避免双开导致快捷键弹出多个窗口
        if let bundleID = Bundle.main.bundleIdentifier {
            let currentPID = ProcessInfo.processInfo.processIdentifier
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != currentPID }
            for other in others {
                other.terminate()
            }
        }

        NSApp.setActivationPolicy(.accessory) // 仅菜单栏常驻，不占 Dock

        let store = PinnedNotesStore.shared
        store.applyAppearance()
        setupMainMenu()
        setupStatusBar()
        setupPrimaryWindow()

        // 注册全局快捷键（默认 ⌥ + N）
        HotkeyManager.shared.register(config: store.hotkeyConfig) { [weak self] in
            self?.toggleWindows()
        }
        store.onHotkeyChanged = { [weak self] newConfig in
            HotkeyManager.shared.register(config: newConfig) { [weak self] in
                self?.toggleWindows()
            }
        }
        store.onLanguageChanged = { [weak self] _ in
            guard let self else { return }
            self.setupMainMenu()
            let code = L10n.languageCode
            self.primaryWindowController?.session.editorController.setLocale(code)
            for aux in self.auxiliaryWindows {
                aux.session.editorController.setLocale(code)
            }
        }

        // 启动后首次弹出主浮窗
        primaryWindowController?.showAndFocus()

        // 调试截屏模式：--snapshot <目录> [--preview-file <md路径>]
        if let idx = CommandLine.arguments.firstIndex(of: "--snapshot"),
           idx + 1 < CommandLine.arguments.count {
            let dir = URL(fileURLWithPath: CommandLine.arguments[idx + 1])
            if let pIdx = CommandLine.arguments.firstIndex(of: "--preview-file"),
               pIdx + 1 < CommandLine.arguments.count,
               let ctrl = primaryWindowController {
                let previewURL = URL(fileURLWithPath: CommandLine.arguments[pIdx + 1])
                let raw = (try? String(contentsOf: previewURL, encoding: .utf8)) ?? ""
                ctrl.session.currentNote = PinnedNote(url: previewURL)
                ctrl.session.editorController.loadMarkdown(raw, title: previewURL.deletingPathExtension().lastPathComponent)
            }
            runDebugSnapshots(in: dir)
        }
    }

    private func runDebugSnapshots(in dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let ctrl = primaryWindowController else { return }

        // 若带 --onboarding，拍摄引导流程三步截图
        if CommandLine.arguments.contains("--onboarding") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("onboarding_step1.png")) {
                    ctrl.session.onDebugOverlay?("onboarding_2")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("onboarding_step2.png")) {
                            ctrl.session.onDebugOverlay?("onboarding_3")
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("onboarding_step3.png")) {
                                    NSApp.terminate(nil)
                                }
                            }
                        }
                    }
                }
            }
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("1_main.png")) {
                ctrl.session.onDebugOverlay?("heading")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("2_heading.png")) {
                        ctrl.session.onDebugOverlay?("commands")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("3_commands.png")) {
                                ctrl.session.onDebugOverlay?("notes")
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                    ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("4_notes.png")) {
                                        ctrl.session.onDebugOverlay?("calendar")
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                            ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("5_calendar.png")) {
                                                ctrl.session.onDebugOverlay?("none")
                                                NSApp.terminate(nil)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 关闭窗口只隐藏到后台常驻，绝不退出应用
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showAllWindows()
        return true
    }

    /// 兼容编辑区基础快捷键（⌘C/⌘V/⌘X/⌘A/⌘Z/⌘W）
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L10n.t("退出 Obsidian Notes", "Quit Obsidian Notes"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: L10n.t("编辑", "Edit"))
        editMenu.addItem(withTitle: L10n.t("撤销", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: L10n.t("重做", "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L10n.t("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L10n.t("拷贝", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L10n.t("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L10n.t("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: L10n.t("窗口", "Window"))
        windowMenu.addItem(withTitle: L10n.t("关闭窗口", "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "note.text", accessibilityDescription: "Obsidian Notes")
            image?.isTemplate = true
            button.image = image
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    private func setupPrimaryWindow() {
        let store = PinnedNotesStore.shared
        let initialNote: PinnedNote? = {
            if let lastID = store.lastSelectedNoteID,
               let matched = store.notes.first(where: { $0.id == lastID }) {
                return matched
            }
            if let first = store.notes.first {
                return first
            }
            if let firstInFolder = store.scanDirectoryNotes().first {
                return PinnedNote(url: firstInFolder.url, isPinnedTop: false)
            }
            return nil
        }()

        let session = NoteWindowSession(
            initialNote: initialNote,
            alwaysOnTop: store.defaultAlwaysOnTop
        )
        session.onOpenInNewWindow = { [weak self] note in
            self?.openAuxiliaryWindow(for: note)
        }

        primaryWindowController = NoteWindowController(session: session, isPrimary: true)
    }

    private func openAuxiliaryWindow(for note: PinnedNote) {
        // 如果该笔记已有独立窗口，直接激活它（按标准化路径判重，兼容文件夹内未固定笔记）
        let targetPath = note.fileURL.standardizedFileURL.path
        if let existing = auxiliaryWindows.first(where: { $0.session.currentNote?.fileURL.standardizedFileURL.path == targetPath }) {
            existing.showAndFocus()
            return
        }

        let store = PinnedNotesStore.shared
        let session = NoteWindowSession(initialNote: note, alwaysOnTop: store.defaultAlwaysOnTop)
        session.onOpenInNewWindow = { [weak self] targetNote in
            self?.openAuxiliaryWindow(for: targetNote)
        }

        var frame: NSRect?
        if let baseFrame = primaryWindowController?.window?.frame {
            let offset = CGFloat(auxiliaryWindows.count + 1) * 28
            frame = NSRect(
                x: baseFrame.origin.x - offset,
                y: baseFrame.origin.y - offset,
                width: baseFrame.width,
                height: baseFrame.height
            )
        }

        let controller = NoteWindowController(session: session, isPrimary: false, frame: frame)
        controller.onCloseAuxiliary = { [weak self] closed in
            self?.auxiliaryWindows.removeAll { $0 === closed }
        }
        auxiliaryWindows.append(controller)
        controller.showAndFocus()
    }

    @objc private func handleStatusItemClick(_ sender: Any?) {
        guard let event = NSApp.currentEvent else {
            toggleWindows()
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showStatusMenu()
        } else {
            toggleWindows()
        }
    }

    private func showStatusMenu() {
        let menu = NSMenu()
        let store = PinnedNotesStore.shared

        let toggleItem = NSMenuItem(
            title: L10n.t("显示 / 隐藏浮窗 (\(store.hotkeyConfig.displayString))", "Show / Hide Window (\(store.hotkeyConfig.displayString))"),
            action: #selector(menuToggleWindows),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)
        menu.addItem(.separator())

        if !store.notes.isEmpty {
            let header = NSMenuItem(title: L10n.t("已固定的 Obsidian 笔记", "Pinned Obsidian Notes"), action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)

            for note in store.notes {
                let item = NSMenuItem(title: note.displayTitle, action: #selector(menuSelectNote(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = note.id
                if primaryWindowController?.session.currentNote?.id == note.id {
                    item.state = .on
                }
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }

        let addItem = NSMenuItem(title: L10n.t("固定新的 Obsidian 笔记 (.md)…", "Pin Obsidian Notes (.md)…"), action: #selector(menuAddNotes), keyEquivalent: "")
        addItem.target = self
        menu.addItem(addItem)

        let onboardingItem = NSMenuItem(title: L10n.t("重新打开新手引导…", "Reopen Setup Guide…"), action: #selector(menuShowOnboarding), keyEquivalent: "")
        onboardingItem.target = self
        menu.addItem(onboardingItem)

        // 语言切换子菜单（跟随系统 / 简体中文 / English）
        let langParent = NSMenuItem(title: L10n.t("语言 / Language", "Language / 语言"), action: nil, keyEquivalent: "")
        let langSubmenu = NSMenu()
        for option in AppLanguage.allCases {
            let item = NSMenuItem(title: option.label, action: #selector(menuSelectLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            if store.language == option {
                item.state = .on
            }
            langSubmenu.addItem(item)
        }
        langParent.submenu = langSubmenu
        menu.addItem(langParent)

        let quitItem = NSMenuItem(title: L10n.t("退出 Obsidian Notes", "Quit Obsidian Notes"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(.separator())
        menu.addItem(quitItem)

        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func menuToggleWindows() {
        toggleWindows()
    }

    @objc private func menuSelectNote(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let note = PinnedNotesStore.shared.notes.first(where: { $0.id == id }) else {
            return
        }
        primaryWindowController?.session.selectNote(note)
        primaryWindowController?.showAndFocus()
    }

    @objc private func menuAddNotes() {
        PinnedNotesStore.shared.pickMarkdownFiles { [weak self] added in
            if let first = added.first {
                self?.primaryWindowController?.session.selectNote(first)
                self?.primaryWindowController?.showAndFocus()
            }
        }
    }

    @objc private func menuShowOnboarding() {
        PinnedNotesStore.shared.hasCompletedOnboarding = false
        showAllWindows(forceAlwaysOnTop: true)
    }

    @objc private func menuSelectLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let lang = AppLanguage(rawValue: raw) else {
            return
        }
        PinnedNotesStore.shared.language = lang
    }

    private func toggleWindows() {
        let allControllers = [primaryWindowController].compactMap { $0 } + auxiliaryWindows
        let anyVisible = allControllers.contains { $0.window?.isVisible == true }

        // 按一下弹出（默认置顶 + 轻盈淡入），再按一下平滑淡出隐藏
        if anyVisible {
            for ctrl in allControllers {
                ctrl.hideAnimated()
            }
        } else {
            showAllWindows(forceAlwaysOnTop: true)
        }
    }

    private func showAllWindows(forceAlwaysOnTop: Bool = false) {
        NSApp.activate(ignoringOtherApps: true)
        if let primary = primaryWindowController {
            if forceAlwaysOnTop {
                primary.session.isAlwaysOnTop = true
                primary.applyAlwaysOnTop(true)
            }
            primary.showAndFocus()
        }
        for aux in auxiliaryWindows {
            if forceAlwaysOnTop {
                aux.session.isAlwaysOnTop = true
                aux.applyAlwaysOnTop(true)
            }
            aux.window?.makeKeyAndOrderFront(nil)
        }
    }
}
