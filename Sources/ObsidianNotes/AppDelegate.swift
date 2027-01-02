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
        if let demoIdx = CommandLine.arguments.firstIndex(of: "--demo-vault"),
           demoIdx + 1 < CommandLine.arguments.count {
            let demoDir = URL(fileURLWithPath: CommandLine.arguments[demoIdx + 1])
            store.enableDemoVault(
                directory: demoDir,
                forceOnboarding: CommandLine.arguments.contains("--onboarding")
            )
        }
        store.applyAppearance()
        setupMainMenu()
        setupStatusBar()
        setupPrimaryWindow()

        // 注册全局快捷键（默认 ⌥ + N）
        store.hotkeyRegistrationFailed = !HotkeyManager.shared.register(config: store.hotkeyConfig) { [weak self] in
            self?.toggleWindows()
        }
        store.onHotkeyChanged = { [weak self] newConfig in
            PinnedNotesStore.shared.hotkeyRegistrationFailed = !HotkeyManager.shared.register(config: newConfig) { [weak self] in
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

        // 绑定自动更新弹窗回调并启动后台静默检查（每 24 小时检查一次 GitHub Releases）
        UpdateManager.shared.onPromptUpdateUI = { [weak self] in
            guard let self, let primary = self.primaryWindowController else { return }
            guard PinnedNotesStore.shared.hasCompletedOnboarding else { return }
            primary.session.onShowUpdatePanel?()
            if !primary.isEffectivelyVisible {
                primary.showAndFocus()
            }
        }
        UpdateManager.shared.startBackgroundChecks()

        // 启动定时任务后台巡检与屏幕右上角原生 Liquid Glass 主动提醒弹窗
        TaskReminderManager.shared.onOpenTask = { [weak self] task in
            guard let self, let primary = self.primaryWindowController else { return }
            primary.showAndFocus()
            primary.session.openFromCalendar(url: task.sourceURL, targetTask: task, targetLine: nil)
        }
        TaskReminderManager.shared.start()

        // 调试截屏模式：--snapshot <目录> [--preview-file <md路径>] [--snapshot-bg <壁纸路径>] [--appearance light|dark]
        if let idx = CommandLine.arguments.firstIndex(of: "--snapshot"),
           idx + 1 < CommandLine.arguments.count {
            let dir = URL(fileURLWithPath: CommandLine.arguments[idx + 1])
            if let aIdx = CommandLine.arguments.firstIndex(of: "--appearance"),
               aIdx + 1 < CommandLine.arguments.count {
                let mode = CommandLine.arguments[aIdx + 1].lowercased()
                if mode == "dark" {
                    NSApp.appearance = NSAppearance(named: .darkAqua)
                } else if mode == "light" {
                    NSApp.appearance = NSAppearance(named: .aqua)
                }
            }
            if let ctrl = primaryWindowController {
                if let bgIdx = CommandLine.arguments.firstIndex(of: "--snapshot-bg"),
                   bgIdx + 1 < CommandLine.arguments.count {
                    let bgURL = URL(fileURLWithPath: CommandLine.arguments[bgIdx + 1])
                    ctrl.installDebugBackdrop(imageURL: bgURL)
                }
                if let pIdx = CommandLine.arguments.firstIndex(of: "--preview-file"),
                   pIdx + 1 < CommandLine.arguments.count {
                    let previewURL = URL(fileURLWithPath: CommandLine.arguments[pIdx + 1])
                    let raw = (try? String(contentsOf: previewURL, encoding: .utf8)) ?? ""
                    ctrl.session.currentNote = PinnedNote(url: previewURL)
                    ctrl.session.editorController.loadMarkdown(
                        raw,
                        title: previewURL.deletingPathExtension().lastPathComponent,
                        noteKey: previewURL.standardizedFileURL.path
                    )
                }
            }
            runDebugSnapshots(in: dir)
        }
    }

    private func runDebugSnapshots(in dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let ctrl = primaryWindowController else { return }

        let finish: @MainActor () -> Void = {
            ctrl.removeDebugBackdrop()
            NSApp.terminate(nil)
        }

        // 若带 --debug-due，拍摄定时任务行内日历图标、悬停提示、日期选择面板与主动提醒卡片截图
        if CommandLine.arguments.contains("--debug-due") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                ctrl.session.editorController.evaluateDebugJS("""
                (() => {
                  const icons = Array.from(document.querySelectorAll('.obsidian-due-icon'));
                  if (icons.length === 0) return null;
                  const target = icons[1] || icons[0];
                  const r = target.getBoundingClientRect();
                  return {
                    date: target.getAttribute('data-due-date') || '',
                    time: target.getAttribute('data-due-time') || '',
                    urgency: target.getAttribute('data-due-urgency') || 'today',
                    left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height
                  };
                })()
                """) { raw in
                    if let dict = raw as? [String: Any] {
                        let left = CGFloat((dict["left"] as? Double) ?? 180)
                        let top = CGFloat((dict["top"] as? Double) ?? 150)
                        let height = CGFloat((dict["height"] as? Double) ?? 20)
                        ctrl.session.editorController.dueDateTooltip = DueDateTooltipState(
                            visible: true,
                            date: dict["date"] as? String ?? "",
                            time: dict["time"] as? String ?? "",
                            urgency: dict["urgency"] as? String ?? "today",
                            anchorX: left + 12.5,
                            anchorY: top + height * 0.5
                        )
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                        ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("due_tooltip.png")) {
                            ctrl.session.editorController.dueDateTooltip.visible = false
                            if let dict = raw as? [String: Any] {
                                ctrl.session.editorController.dueDatePicker = DueDatePickerState(
                                    visible: true,
                                    date: dict["date"] as? String ?? "",
                                    time: dict["time"] as? String ?? "15:30",
                                    hasExisting: true,
                                    anchor: EditorAnchorRect.from(dict: dict),
                                    sessionToken: 1
                                )
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                                ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("due_picker.png")) {
                                    ctrl.session.editorController.dueDatePicker.visible = false
                                    if let panel = TaskReminderManager.shared.showDemoReminderForSnapshot() {
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                                            if let view = panel.contentView {
                                                let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
                                                if let rep {
                                                    view.cacheDisplay(in: view.bounds, to: rep)
                                                    if let png = rep.representation(using: .png, properties: [:]) {
                                                        try? png.write(to: dir.appendingPathComponent("due_reminder.png"))
                                                    }
                                                }
                                            }
                                            TaskReminderManager.shared.dismissAll()
                                            finish()
                                        }
                                    } else {
                                        finish()
                                    }
                                }
                            }
                        }
                    }
                }
            }
            return
        }

        // 若带 --debug-update，拍摄中文更新弹窗截图
        if CommandLine.arguments.contains("--debug-update") {
            UpdateManager.shared.loadDemoUpdateForPreview()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                ctrl.session.onShowUpdatePanel?()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("update_card.png")) {
                        finish()
                    }
                }
            }
            return
        }

        // 若带 --onboarding，拍摄引导流程三步截图
        if CommandLine.arguments.contains("--onboarding") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("onboarding_step1.png")) {
                    ctrl.session.onDebugOverlay?("onboarding_2")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                        ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("onboarding_step2.png")) {
                            ctrl.session.onDebugOverlay?("onboarding_3")
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                                ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("onboarding_step3.png")) {
                                    finish()
                                }
                            }
                        }
                    }
                }
            }
            return
        }

        // 若带 --debug-find <关键词>，拍摄 ⌘F 查找栏单行态与展开替换态截图
        if let fIdx = CommandLine.arguments.firstIndex(of: "--debug-find") {
            let keyword = (fIdx + 1 < CommandLine.arguments.count && !CommandLine.arguments[fIdx + 1].hasPrefix("--"))
                ? CommandLine.arguments[fIdx + 1]
                : "68"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                ctrl.session.onDebugOverlay?("find:\(keyword)")
                ctrl.session.editorController.setFindQuery(keyword, autoScroll: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                    ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("find_bar.png")) {
                        ctrl.session.onDebugOverlay?("find_replace:\(keyword)")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                            ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("find_replace.png")) {
                                finish()
                            }
                        }
                    }
                }
            }
            return
        }

        // 若带 --only-main，仅拍主视图（适合快速拍深色模式或单页场景）
        if CommandLine.arguments.contains("--only-main") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
                ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("1_main.png")) {
                    finish()
                }
            }
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
            ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("1_main.png")) {
                ctrl.session.onDebugOverlay?("commands")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("3_commands.png")) {
                        ctrl.session.onDebugOverlay?("notes")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                            ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("4_notes.png")) {
                                ctrl.session.onDebugOverlay?("calendar")
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                                    ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("5_calendar.png")) {
                                        ctrl.session.onDebugOverlay?("none")
                                        // 6. 呼出 `/` 斜杠命令菜单
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                            ctrl.session.editorController.focus(toEnd: false)
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                                ctrl.session.editorController.openSlashMenu()
                                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                                    ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("6_slash.png")) {
                                                        ctrl.session.editorController.dismissAllNativeEditorPopovers()
                                                        // 7. 呼出 `@` / `⌘L` 全库双链菜单
                                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                                            ctrl.session.editorController.focus(toEnd: false)
                                                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                                                                ctrl.session.editorController.openWikiLinkMenu()
                                                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) {
                                                                    ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("7_wikilink.png")) {
                                                                        ctrl.session.editorController.dismissAllNativeEditorPopovers()
                                                                        // 8. 触发链接悬停模式切换浮条（读取行内提及的真实坐标，原位渲染原生 Liquid Glass 浮条）
                                                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                                                            ctrl.session.editorController.evaluateDebugJS("""
                                                                            (() => {
                                                                              const el = document.querySelector('.notion-link-mention');
                                                                              if (!el) return null;
                                                                              const r = el.getBoundingClientRect();
                                                                              return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height };
                                                                            })()
                                                                            """) { raw in
                                                                                if let dict = raw as? [String: Any] {
                                                                                    ctrl.session.editorController.linkPopover = LinkPopoverState(
                                                                                        visible: true,
                                                                                        kind: "external",
                                                                                        activeMode: "mention",
                                                                                        isFromPaste: false,
                                                                                        anchor: EditorAnchorRect.from(dict: dict),
                                                                                        preferBelow: false,
                                                                                        sessionToken: 99
                                                                                    )
                                                                                }
                                                                            }
                                                                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                                                                                ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("9_link_menu.png")) {
                                                                                    ctrl.session.editorController.dismissAllNativeEditorPopovers()
                                                                                    // 9. 触发划词蓝色注释浮窗（点击高亮词直接呼出 Liquid Glass 注释卡片）
                                                                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                                                                        ctrl.session.editorController.evaluateDebugJS("""
                                                                                        (() => {
                                                                                          const el = document.querySelector('.notion-comment-mark');
                                                                                          if (el) {
                                                                                            const r = el.getBoundingClientRect();
                                                                                            el.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, clientX: r.left + 12, clientY: r.top + 8 }));
                                                                                          }
                                                                                        })()
                                                                                        """)
                                                                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                                                                                            ctrl.captureDebugSnapshot(to: dir.appendingPathComponent("8_comment.png")) {
                                                                                                ctrl.session.editorController.dismissAllNativeEditorPopovers()
                                                                                                finish()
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
            if let lastPath = store.lastSelectedNotePath,
               !lastPath.isEmpty,
               FileManager.default.fileExists(atPath: lastPath) {
                let url = URL(fileURLWithPath: lastPath).standardizedFileURL
                let ext = url.pathExtension.lowercased()
                if ext == "md" || ext == "markdown" {
                    if let matched = store.notes.first(where: { $0.fileURL.standardizedFileURL.path == url.path }) {
                        return matched
                    }
                    return PinnedNote(url: url, isPinnedTop: false)
                }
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
        session.onOpenInNewWindow = { [weak self] note, anchor in
            self?.openAuxiliaryWindow(for: note, anchor: anchor)
        }
        session.onNoteRenamed = { [weak self, weak session] oldURL, updatedNote in
            self?.broadcastNoteRename(from: oldURL, to: updatedNote, excluding: session)
        }
        session.onVaultLinksUpdated = { [weak self] modifiedURLs in
            self?.refreshWindowsForModifiedFiles(modifiedURLs)
        }

        primaryWindowController = NoteWindowController(session: session, isPrimary: true)
    }

    private func openAuxiliaryWindow(for note: PinnedNote, anchor: NoteAnchor? = nil) {
        // 如果该笔记已有独立窗口，直接激活它并定位到对应锚点
        let targetPath = note.fileURL.standardizedFileURL.resolvingSymlinksInPath().path
        if let existing = auxiliaryWindows.first(where: {
            $0.session.currentNote?.fileURL.standardizedFileURL.resolvingSymlinksInPath().path == targetPath
        }) {
            existing.showAndFocus()
            if let anchor {
                existing.session.editorController.scrollToAnchor(anchor)
            }
            return
        }

        let store = PinnedNotesStore.shared
        let session = NoteWindowSession(
            initialNote: note,
            alwaysOnTop: store.defaultAlwaysOnTop,
            initialAnchor: anchor
        )
        session.onOpenInNewWindow = { [weak self] targetNote, targetAnchor in
            self?.openAuxiliaryWindow(for: targetNote, anchor: targetAnchor)
        }
        session.onNoteRenamed = { [weak self, weak session] oldURL, updatedNote in
            self?.broadcastNoteRename(from: oldURL, to: updatedNote, excluding: session)
        }
        session.onVaultLinksUpdated = { [weak self] modifiedURLs in
            self?.refreshWindowsForModifiedFiles(modifiedURLs)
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

        let updater = UpdateManager.shared
        let updateTitle: String
        if let rel = updater.availableRelease {
            updateTitle = L10n.t("发现新版本 v\(rel.version)…", "Update Available (v\(rel.version))…")
        } else {
            updateTitle = L10n.t("检查更新（v\(updater.currentVersion)）…", "Check for Updates (v\(updater.currentVersion))…")
        }
        let updateItem = NSMenuItem(title: updateTitle, action: #selector(menuCheckForUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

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

    @objc private func menuCheckForUpdates() {
        primaryWindowController?.showAndFocus()
        if let rel = UpdateManager.shared.availableRelease {
            _ = rel
            primaryWindowController?.session.onShowUpdatePanel?()
        } else {
            UpdateManager.shared.checkForUpdates(userInitiated: true)
        }
    }

    @objc private func menuSelectLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let lang = AppLanguage(rawValue: raw) else {
            return
        }
        PinnedNotesStore.shared.language = lang
    }

    private func broadcastNoteRename(from oldURL: URL, to updatedNote: PinnedNote, excluding source: NoteWindowSession?) {
        let allControllers = [primaryWindowController].compactMap { $0 } + auxiliaryWindows
        for ctrl in allControllers where ctrl.session !== source {
            ctrl.session.applyExternalRename(from: oldURL, to: updatedNote)
        }
    }

    private func refreshWindowsForModifiedFiles(_ modifiedURLs: [URL]) {
        let modifiedSet = Set(modifiedURLs.map { $0.standardizedFileURL.path })
        let allControllers = [primaryWindowController].compactMap { $0 } + auxiliaryWindows
        for ctrl in allControllers {
            if let currentPath = ctrl.session.currentNote?.fileURL.standardizedFileURL.path,
               modifiedSet.contains(currentPath) {
                ctrl.session.syncManager.refreshIfChangedOnDisk()
            }
        }
    }

    private func toggleWindows() {
        let allControllers = [primaryWindowController].compactMap { $0 } + auxiliaryWindows
        let anyVisible = allControllers.contains { $0.isEffectivelyVisible }

        // 按一下弹出，再按一下平滑淡出隐藏（尊重用户各窗口当前置顶状态）
        if anyVisible {
            for ctrl in allControllers {
                ctrl.hideAnimated()
            }
        } else {
            showAllWindows(forceAlwaysOnTop: false)
        }
    }

    private func showAllWindows(forceAlwaysOnTop: Bool = false) {
        NSApp.activate(ignoringOtherApps: true)
        // 先展示副窗口（不抢夺焦点），最后展示并聚焦主窗口
        for aux in auxiliaryWindows {
            if forceAlwaysOnTop {
                aux.session.isAlwaysOnTop = true
                aux.applyAlwaysOnTop(true)
            }
            aux.showWithoutStealingFocus()
        }
        if let primary = primaryWindowController {
            if forceAlwaysOnTop {
                primary.session.isAlwaysOnTop = true
                primary.applyAlwaysOnTop(true)
            }
            primary.showAndFocus()
        }
    }
}
