import AppKit
import Foundation

enum NoteWindowShortcut {
    case find                   // ⌘F
    case toggleCommandPalette   // ⌘K
    case toggleNotesList        // ⌘P
    case togglePinWindow        // ⇧⌘P
    case pinFile                // ⌘O
    case newNote                // ⌘N
    case openInNewWindow        // ⇧⌘N
    case openInObsidian         // ⇧⌘O
    case revealInFinder         // ⌥⌘R
    case copyMarkdown           // ⇧⌘C
    case copyPath               // ⇧⌘D
    case toggleSlashMenu        // ⌘/
    case toggleWikiLinkMenu     // ⌘L
    case navigateBack           // ⌘[
    case navigateForward        // ⌘]
    case escape                 // Esc
}

struct NoteRenameResult {
    let success: Bool
    let newTitle: String
    let newURL: URL?
    let errorMessage: String?
}

@MainActor
final class NoteWindowSession: ObservableObject, Identifiable {
    let id = UUID()

    @Published var currentNote: PinnedNote?
    @Published var isAlwaysOnTop: Bool {
        didSet { onAlwaysOnTopChanged?(isAlwaysOnTop) }
    }
    @Published var isWindowFocused: Bool = true
    @Published private(set) var backHistory: [PinnedNote] = []
    @Published private(set) var forwardHistory: [PinnedNote] = []

    let editorController = WebEditorController()
    let syncManager = FileSyncManager()

    var onAlwaysOnTopChanged: ((Bool) -> Void)?
    var onOpenInNewWindow: ((PinnedNote, NoteAnchor?) -> Void)?
    var onNoteRenamed: ((URL, PinnedNote) -> Void)?
    var onVaultLinksUpdated: (([URL]) -> Void)?
    var onDebugOverlay: ((String) -> Void)?
    var onShowUpdatePanel: (() -> Void)?
    var onWindowShortcut: ((NoteWindowShortcut) -> Bool)?
    var onWindowClose: (() -> Void)?
    var onWindowMinimize: (() -> Void)?
    var onWindowZoom: (() -> Void)?

    init(initialNote: PinnedNote?, alwaysOnTop: Bool, initialAnchor: NoteAnchor? = nil) {
        self.currentNote = initialNote
        self.isAlwaysOnTop = alwaysOnTop

        editorController.baseDirectoryProvider = { [weak self] in
            self?.currentNote?.fileURL.deletingLastPathComponent()
        }

        editorController.onContentChanged = { [weak self] markdown in
            self?.syncManager.writeBody(markdown)
        }

        editorController.onOpenLink = { url in
            NSWorkspace.shared.open(url)
        }

        editorController.onOpenWikiLink = { [weak self] target, forceObsidian, openInNewWindow in
            self?.openWikiLink(target: target, forceObsidian: forceObsidian, openInNewWindow: openInNewWindow)
        }

        editorController.onCopyText = { text in
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
        }

        editorController.onQuickLookImage = { [weak self] rawSrc in
            self?.quickLookImage(rawSrc: rawSrc)
        }

        editorController.onPasteImageBase64 = { [weak self] dataUrl, mime in
            guard let self else { return }
            if let relPath = self.importPastedImage(dataUrl: dataUrl, mimeType: mime) {
                self.editorController.execCommand("image", value: relPath)
            }
        }

        editorController.onFetchLinkMetadata = { [weak self] rawURL in
            guard let self else { return }
            Task {
                let meta = await LinkMetadataService.shared.fetch(rawURL: rawURL)
                var payload = meta.toDictionary()
                payload["requestUrl"] = rawURL
                await MainActor.run {
                    self.editorController.deliverLinkMetadata(payload)
                }
            }
        }

        editorController.onRenameTitle = { [weak self] newTitle, latestMarkdown in
            guard let self else { return }
            let result = self.renameCurrentNote(to: newTitle, latestMarkdown: latestMarkdown)
            self.editorController.notifyRenameResult(
                success: result.success,
                title: result.newTitle,
                errorMessage: result.errorMessage
            )
        }

        editorController.onSearchWikiNotes = { [weak self] reqId, query in
            self?.handleSearchWikiNotes(reqId: reqId, query: query)
        }

        editorController.onListWikiTargets = { [weak self] reqId, filePath, mode, query in
            self?.handleListWikiTargets(reqId: reqId, filePath: filePath, mode: mode, query: query)
        }

        editorController.onEnsureWikiBlockId = { [weak self] reqId, filePath, lineIndex in
            self?.handleEnsureWikiBlockId(reqId: reqId, filePath: filePath, lineIndex: lineIndex)
        }

        editorController.onCleanupOrphanBlockId = { [weak self] targetNote, blockId, latestMarkdown in
            self?.handleCleanupOrphanBlockId(targetNote: targetNote, blockId: blockId, latestMarkdown: latestMarkdown)
        }

        syncManager.onExternalContentReload = { [weak self] updatedBody in
            guard let self else { return }
            self.editorController.loadMarkdown(
                updatedBody,
                title: self.currentNote?.displayTitle,
                noteKey: self.currentNote?.fileURL.standardizedFileURL.path
            )
        }

        editorController.setFontScale(PinnedNotesStore.shared.fontScale.factor)

        if let initialNote {
            selectNote(initialNote, anchor: initialAnchor, recordHistory: false)
        }
    }

    func selectNote(_ note: PinnedNote?, anchor: NoteAnchor? = nil, recordHistory: Bool = false) {
        if recordHistory,
           let prev = currentNote,
           let next = note,
           prev.fileURL.standardizedFileURL.path != next.fileURL.standardizedFileURL.path {
            if backHistory.last?.fileURL.standardizedFileURL.path != prev.fileURL.standardizedFileURL.path {
                backHistory.append(prev)
                if backHistory.count > 30 {
                    backHistory.removeFirst(backHistory.count - 30)
                }
            }
            forwardHistory.removeAll()
        }

        currentNote = note
        if let note {
            PinnedNotesStore.shared.lastSelectedNoteID = note.id
            PinnedNotesStore.shared.lastSelectedNotePath = note.fileURL.standardizedFileURL.path
            let body = syncManager.open(url: note.fileURL)
            editorController.loadMarkdown(
                body,
                title: note.displayTitle,
                anchor: anchor,
                noteKey: note.fileURL.standardizedFileURL.path
            )
        } else {
            syncManager.stopWatching()
            editorController.loadMarkdown("", title: nil, anchor: nil, noteKey: nil)
        }
    }

    /// 将当前笔记安全移至系统废纸篓（带原生确认弹窗防误删），并自动切换到下一篇笔记
    func trashCurrentNote() {
        guard let current = currentNote else { return }
        let fileURL = current.fileURL.standardizedFileURL

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.t("删除笔记「\(current.displayTitle)」？", "Delete Note \"\(current.displayTitle)\"?")
        alert.informativeText = L10n.t(
            "原 Markdown 文件将被移至系统废纸篓，随时可以从废纸篓恢复。",
            "The Markdown file will be moved to the Trash and can be restored anytime."
        )
        let deleteBtn = alert.addButton(withTitle: L10n.t("移至废纸篓", "Move to Trash"))
        deleteBtn.hasDestructiveAction = true
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))

        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        syncManager.stopWatching()
        do {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                try FileManager.default.trashItem(at: fileURL, resultingItemURL: nil)
            }
        } catch {
            let errAlert = NSAlert()
            errAlert.alertStyle = .critical
            errAlert.messageText = L10n.t("移至废纸篓失败", "Failed to Move to Trash")
            errAlert.informativeText = error.localizedDescription
            errAlert.runModal()
            return
        }

        let store = PinnedNotesStore.shared
        let removedPath = fileURL.path
        if let pinned = store.notes.first(where: { $0.fileURL.standardizedFileURL.path == removedPath }) {
            store.remove(pinned)
        }
        backHistory.removeAll { $0.fileURL.standardizedFileURL.path == removedPath }
        forwardHistory.removeAll { $0.fileURL.standardizedFileURL.path == removedPath }

        let nextNote = store.notes.first(where: { $0.existsOnDisk })
        selectNote(nextNote, anchor: nil, recordHistory: false)
    }

    @discardableResult
    func navigateBack() -> Bool {
        guard let target = backHistory.popLast() else { return false }
        if let current = currentNote {
            forwardHistory.append(current)
        }
        selectNote(target, anchor: nil, recordHistory: false)
        return true
    }

    @discardableResult
    func navigateForward() -> Bool {
        guard let target = forwardHistory.popLast() else { return false }
        if let current = currentNote {
            backHistory.append(current)
        }
        selectNote(target, anchor: nil, recordHistory: false)
        return true
    }

    /// 从日历浮层点击某条笔记、某条任务或某条改动行时，切换到对应笔记并精准滚动定位高亮
    func openFromCalendar(
        url: URL,
        targetTask: CalendarTaskItem? = nil,
        targetLine: CalendarNoteChangeItem? = nil
    ) {
        let store = PinnedNotesStore.shared
        let stdURL = url.standardizedFileURL
        let stdPath = stdURL.path

        if let task = targetTask, task.isCompleted, store.hideCompletedTasks {
            store.hideCompletedTasks = false
            editorController.setHideCompletedTasks(false)
        }

        let isSameNote = currentNote?.fileURL.standardizedFileURL.path == stdPath
        if !isSameNote {
            if let existing = store.notes.first(where: { $0.fileURL.standardizedFileURL.path == stdPath }) {
                selectNote(existing)
            } else {
                let transient = PinnedNote(url: stdURL, isPinnedTop: false)
                selectNote(transient)
            }
        }

        if let task = targetTask {
            editorController.jumpToTask(
                text: task.text,
                taskOrdinal: task.taskOrdinal,
                isCompleted: task.isCompleted,
                completedDate: task.completedDate
            )
        } else if let line = targetLine {
            editorController.jumpToLine(
                text: line.text,
                lineIndex: line.lineIndex
            )
        } else if isSameNote {
            editorController.scrollToTop()
        }
    }

    private func uniqueAttachmentURL(in dir: URL, baseName: String, ext: String) -> URL {
        let fm = FileManager.default
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let stamp = formatter.string(from: Date())
        var candidate = dir.appendingPathComponent("\(baseName)_\(stamp).\(ext)")
        var suffix = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(baseName)_\(stamp)_\(suffix).\(ext)")
            suffix += 1
        }
        return candidate
    }

    /// 将拖入/选择的本地图片复制到当前笔记同级的附件文件夹，并返回 Obsidian 兼容相对路径
    func importImageToAttachments(from sourceURL: URL) -> String? {
        guard let noteURL = currentNote?.fileURL else { return nil }
        let baseDir = noteURL.deletingLastPathComponent()
        let folderName = PinnedNotesStore.shared.sanitizedAttachmentFolderName
        let attachmentsDir = baseDir.appendingPathComponent(folderName, isDirectory: true)
        let fm = FileManager.default

        // 如果源图片已经在当前目录下，直接使用相对路径
        let stdSource = sourceURL.standardizedFileURL
        let stdBase = baseDir.standardizedFileURL
        if stdSource.path.hasPrefix(stdBase.path + "/") {
            return String(stdSource.path.dropFirst(stdBase.path.count + 1))
        }

        do {
            if !fm.fileExists(atPath: attachmentsDir.path) {
                try fm.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)
            }
            let ext = stdSource.pathExtension.isEmpty ? "png" : stdSource.pathExtension.lowercased()
            let baseName = stdSource.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: " ", with: "_")
            let destURL = uniqueAttachmentURL(in: attachmentsDir, baseName: baseName, ext: ext)
            try fm.copyItem(at: stdSource, to: destURL)
            return "\(folderName)/\(destURL.lastPathComponent)"
        } catch {
            return nil
        }
    }

    /// 将剪贴板粘贴的截图 Base64 保存到附件文件夹并返回相对路径
    func importPastedImage(dataUrl: String, mimeType: String) -> String? {
        guard let noteURL = currentNote?.fileURL,
              let commaIdx = dataUrl.firstIndex(of: ",") else {
            return nil
        }
        let base64Str = String(dataUrl[dataUrl.index(after: commaIdx)...])
        guard let data = Data(base64Encoded: base64Str) else { return nil }

        let baseDir = noteURL.deletingLastPathComponent()
        let folderName = PinnedNotesStore.shared.sanitizedAttachmentFolderName
        let attachmentsDir = baseDir.appendingPathComponent(folderName, isDirectory: true)
        let fm = FileManager.default

        let ext: String
        if mimeType.contains("jpeg") || mimeType.contains("jpg") { ext = "jpg" }
        else if mimeType.contains("webp") { ext = "webp" }
        else if mimeType.contains("gif") { ext = "gif" }
        else { ext = "png" }

        do {
            if !fm.fileExists(atPath: attachmentsDir.path) {
                try fm.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)
            }
            let destURL = uniqueAttachmentURL(in: attachmentsDir, baseName: "Pasted", ext: ext)
            try data.write(to: destURL, options: .atomic)
            return "\(folderName)/\(destURL.lastPathComponent)"
        } catch {
            return nil
        }
    }

    /// 双击图片时用 macOS 原生 Quick Look 快速查看原图
    func quickLookImage(rawSrc: String) {
        let baseDir = currentNote?.fileURL.deletingLastPathComponent()
        if let localURL = ObsidianAssetSchemeHandler.resolveLocalAssetURL(rawPath: rawSrc, baseDirectory: baseDir) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
            process.arguments = ["-p", localURL.path]
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try? process.run()
        } else if let remoteURL = URL(string: rawSrc) {
            NSWorkspace.shared.open(remoteURL)
        }
    }

    func openInObsidian() {
        guard let note = currentNote else { return }
        let fileURL = note.fileURL.standardizedFileURL.resolvingSymlinksInPath()

        if let vaultMatch = Self.findRegisteredObsidianVault(for: fileURL) {
            var components = URLComponents()
            components.scheme = "obsidian"
            components.host = "open"
            components.queryItems = [
                URLQueryItem(name: "vault", value: vaultMatch.vaultName),
                URLQueryItem(name: "file", value: vaultMatch.relativeFilePath)
            ]
            if let obsidianURL = components.url {
                NSWorkspace.shared.open(obsidianURL)
                return
            }
        }

        // 若本机存在 obsidian.json 但当前文件不属于任何已注册的 Obsidian 仓库，给出清晰中文/英文引导，避免 Obsidian 弹 "Vault not found."
        if Self.hasRegisteredObsidianVaults() {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = L10n.t(
                "该笔记不在已注册的 Obsidian 仓库中",
                "Note Is Not Inside an Obsidian Vault"
            )
            alert.informativeText = L10n.t(
                "Obsidian 只能直接打开已添加为仓库（Vault）的文件夹内笔记。\n\n你可以先在 Obsidian 中通过「打开其他仓库 → 打开本地文件夹」添加「\(fileURL.deletingLastPathComponent().lastPathComponent)」，或直接用其他方式查看。",
                "Obsidian can only open notes inside a folder registered as a Vault.\n\nOpen \"\(fileURL.deletingLastPathComponent().lastPathComponent)\" as a vault in Obsidian first, or open the file another way."
            )
            alert.addButton(withTitle: L10n.t("在访达中显示", "Reveal in Finder"))
            alert.addButton(withTitle: L10n.t("用默认应用打开", "Open with Default App"))
            alert.addButton(withTitle: L10n.t("取消", "Cancel"))

            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                revealInFinder()
            } else if response == .alertSecondButtonReturn {
                NSWorkspace.shared.open(fileURL)
            }
            return
        }

        // 兜底：若找不到 obsidian.json（如非标准路径），使用 URLComponents 安全编码 path 尝试唤起
        var fallback = URLComponents()
        fallback.scheme = "obsidian"
        fallback.host = "open"
        fallback.queryItems = [URLQueryItem(name: "path", value: fileURL.path)]
        if let obsidianURL = fallback.url {
            NSWorkspace.shared.open(obsidianURL)
        }
    }

    /// 智能处理 Obsidian 双链 `[[目标]]` 点击：
    /// - 普通左键点击：在当前窗口跳转并定位到对应标题/行（同笔记内直接平滑滚动，跨笔记切过去并支持 ⌘[ 返回）
    /// - 按住 ⌥（Option）点击：新建（或激活已有）独立浮窗并自动定位到对应标题/行
    /// - forceObsidian = true：直接通过 Obsidian 官方 URI 在 Obsidian 中打开
    func openWikiLink(target rawTarget: String, forceObsidian: Bool = false, openInNewWindow: Bool = false) {
        let trimmed = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let noteRef: String
        let headingAnchor: String?
        if let hashIdx = trimmed.firstIndex(of: "#") {
            noteRef = String(trimmed[..<hashIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            headingAnchor = String(trimmed[hashIdx...])
        } else {
            noteRef = trimmed
            headingAnchor = nil
        }

        let anchor = NoteAnchor.parse(from: headingAnchor)

        let cleanRef: String = {
            let lower = noteRef.lowercased()
            if lower.hasSuffix(".markdown") {
                return String(noteRef.dropLast(9))
            } else if lower.hasSuffix(".md") {
                return String(noteRef.dropLast(3))
            }
            return noteRef
        }()

        // 1. 页内锚点 [[#标题]] 或 [[#^blockId]]
        if !forceObsidian, cleanRef.isEmpty, let anchor {
            if openInNewWindow, let current = currentNote {
                onOpenInNewWindow?(current, anchor)
            } else {
                editorController.scrollToAnchor(anchor)
            }
            return
        }

        // 2. 跨笔记：在全库（已固定 + 默认目录 + 所属 Obsidian Vault）解析目标笔记
        if !forceObsidian, !cleanRef.isEmpty, let matchedNote = resolveNoteForWikiLink(cleanRef: cleanRef) {
            let currentPath = currentNote?.fileURL.standardizedFileURL.resolvingSymlinksInPath().path
            let matchedPath = matchedNote.fileURL.standardizedFileURL.resolvingSymlinksInPath().path
            if currentPath == matchedPath {
                if openInNewWindow {
                    onOpenInNewWindow?(matchedNote, anchor)
                } else if let anchor {
                    editorController.scrollToAnchor(anchor)
                } else {
                    editorController.focus()
                }
            } else if openInNewWindow {
                onOpenInNewWindow?(matchedNote, anchor)
            } else {
                selectNote(matchedNote, anchor: anchor, recordHistory: true)
            }
            return
        }

        // 3. 未定位到本地文件（或显式点击「在 Obsidian 打开」）：跳转 Obsidian 仓库打开
        let currentURL = currentNote?.fileURL.standardizedFileURL.resolvingSymlinksInPath()
        let currentVaultMatch = currentURL.flatMap { Self.findRegisteredObsidianVault(for: $0) }

        let targetVaultName: String? = {
            if let match = currentVaultMatch {
                return match.vaultName
            }
            let dirURL = URL(fileURLWithPath: PinnedNotesStore.shared.newNoteDirectoryPath, isDirectory: true)
                .standardizedFileURL.resolvingSymlinksInPath()
            if let dirVaultName = Self.findRegisteredObsidianVaultName(forDirectory: dirURL) {
                return dirVaultName
            }
            let allVaults = Self.readRegisteredVaultPaths()
            if allVaults.count == 1, let only = allVaults.first {
                return URL(fileURLWithPath: only).lastPathComponent
            }
            return nil
        }()

        // 处理 [[#小节]] 页内锚点跳转 Obsidian 的情形
        let obsidianFileParam: String
        if cleanRef.isEmpty, let anchor = headingAnchor, let rel = currentVaultMatch?.relativeFilePath {
            obsidianFileParam = "\(rel)\(anchor)"
        } else {
            obsidianFileParam = trimmed
        }

        if let vaultName = targetVaultName, !vaultName.isEmpty {
            var components = URLComponents()
            components.scheme = "obsidian"
            components.host = "open"
            components.queryItems = [
                URLQueryItem(name: "vault", value: vaultName),
                URLQueryItem(name: "file", value: obsidianFileParam)
            ]
            if let obsidianURL = components.url {
                NSWorkspace.shared.open(obsidianURL)
                return
            }
        }

        // 兜底：若当前文件不在任何已注册 Vault 中，尝试同目录寻找同名 .md 直接用新窗口打开，否则提示用户
        if !cleanRef.isEmpty, let baseDir = currentNote?.fileURL.deletingLastPathComponent() {
            for ext in ["md", "markdown"] {
                let directURL = baseDir.appendingPathComponent("\(cleanRef).\(ext)").standardizedFileURL
                if FileManager.default.fileExists(atPath: directURL.path) {
                    let directNote = PinnedNote(url: directURL, isPinnedTop: false)
                    if openInNewWindow {
                        onOpenInNewWindow?(directNote, anchor)
                    } else {
                        selectNote(directNote, anchor: anchor, recordHistory: true)
                    }
                    return
                }
            }
        }

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = L10n.t("无法在 Obsidian 中定位双链目标", "Cannot Locate WikiLink Target in Obsidian")
        alert.informativeText = L10n.t(
            "未找到与「\(trimmed)」匹配的已加入笔记，且当前文件不在已注册的 Obsidian 仓库中。\n\n请先确保你的笔记文件夹已在 Obsidian 中作为仓库打开。",
            "No matching note was found in Obsidian Notes, and this file is not inside a registered Obsidian Vault.\n\nPlease open your notes folder as a vault in Obsidian first."
        )
        alert.addButton(withTitle: L10n.t("知道了", "OK"))
        alert.runModal()
    }

    /// 在整个 Obsidian Vault（以及已固定列表 + 默认目录）中按 Obsidian 最短路径规则查找匹配笔记
    private func resolveNoteForWikiLink(cleanRef: String) -> PinnedNote? {
        if let local = resolveNoteInObsidianNotes(cleanRef: cleanRef) {
            return local
        }
        let store = PinnedNotesStore.shared
        let rootDir = activeSearchRootDirectory()
        let defaultDir = URL(fileURLWithPath: store.newNoteDirectoryPath, isDirectory: true)
        let pinnedURLs = store.notes.map { $0.fileURL }
        let pinnedPaths = Set(pinnedURLs.flatMap { [$0.standardizedFileURL.path, $0.standardizedFileURL.resolvingSymlinksInPath().path] })

        if let hitURL = NoteLinkSearchService.shared.resolveNoteInVault(
            cleanRef: cleanRef,
            rootDir: rootDir,
            defaultDir: defaultDir,
            currentFileURL: currentNote?.fileURL,
            pinnedPaths: pinnedPaths,
            extraPinnedURLs: pinnedURLs
        ) {
            let stdPath = hitURL.standardizedFileURL.path
            if let existingPinned = store.notes.first(where: { $0.fileURL.standardizedFileURL.path == stdPath }) {
                return existingPinned
            }
            return PinnedNote(url: hitURL, isPinnedTop: false)
        }
        return nil
    }

    private func activeSearchRootDirectory() -> URL {
        if let currentURL = currentNote?.fileURL.standardizedFileURL.resolvingSymlinksInPath() {
            return Self.findSyncRootDirectory(for: currentURL)
        }
        let defaultDir = URL(fileURLWithPath: PinnedNotesStore.shared.newNoteDirectoryPath, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        let vaultPaths = Self.readRegisteredVaultPaths().sorted { $0.count > $1.count }
        for rawVaultPath in vaultPaths {
            let vaultURL = URL(fileURLWithPath: rawVaultPath).standardizedFileURL.resolvingSymlinksInPath()
            let prefix = vaultURL.path.hasSuffix("/") ? vaultURL.path : vaultURL.path + "/"
            if defaultDir.path == vaultURL.path || defaultDir.path.hasPrefix(prefix) {
                return vaultURL
            }
        }
        return defaultDir
    }

    private func handleSearchWikiNotes(reqId: Int, query: String) {
        let store = PinnedNotesStore.shared
        let rootDir = activeSearchRootDirectory()
        let defaultDir = URL(fileURLWithPath: store.newNoteDirectoryPath, isDirectory: true)
        let currentURL = currentNote?.fileURL
        let pinnedURLs = store.notes.map { $0.fileURL }
        let pinnedPaths = Set(pinnedURLs.flatMap { [$0.standardizedFileURL.path, $0.standardizedFileURL.resolvingSymlinksInPath().path] })

        Task { [weak self] in
            let items = await Task.detached(priority: .userInitiated) {
                NoteLinkSearchService.shared.searchNotes(
                    query: query,
                    rootDir: rootDir,
                    defaultDir: defaultDir,
                    currentFileURL: currentURL,
                    pinnedPaths: pinnedPaths,
                    extraPinnedURLs: pinnedURLs,
                    limit: 20
                )
            }.value
            self?.editorController.deliverWikiNotesSearch(reqId: reqId, items: items.map { $0.toDictionary() })
        }
    }

    private func handleListWikiTargets(reqId: Int, filePath: String, mode: String, query: String) {
        let targetURL = URL(fileURLWithPath: filePath)
        Task { [weak self] in
            let items = await Task.detached(priority: .userInitiated) {
                NoteLinkSearchService.shared.listTargetsInFile(
                    fileURL: targetURL,
                    mode: mode,
                    query: query,
                    limit: 25
                )
            }.value
            self?.editorController.deliverWikiTargets(reqId: reqId, filePath: filePath, mode: mode, items: items.map { $0.toDictionary() })
        }
    }

    private func handleEnsureWikiBlockId(reqId: Int, filePath: String, lineIndex: Int) {
        guard !filePath.isEmpty, lineIndex >= 0 else {
            editorController.deliverWikiBlockId(reqId: reqId, blockId: nil)
            return
        }
        let targetURL = URL(fileURLWithPath: filePath).standardizedFileURL
        Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) {
                NoteLinkSearchService.shared.ensureBlockId(fileURL: targetURL, lineIndex: lineIndex)
            }.value
            if let outcome {
                if outcome.didModify {
                    self?.onVaultLinksUpdated?([targetURL])
                }
                self?.editorController.deliverWikiBlockId(reqId: reqId, blockId: outcome.blockId)
            } else {
                self?.editorController.deliverWikiBlockId(reqId: reqId, blockId: nil)
            }
        }
    }

    private func handleCleanupOrphanBlockId(targetNote: String, blockId: String, latestMarkdown: String?) {
        // 先立即刷盘当前笔记的最新内容，确保全库扫描时已反映“删除双链后”的最新状态
        if let latestMarkdown {
            syncManager.writeBody(latestMarkdown)
        }
        guard let targetNoteObj = resolveNoteForWikiLink(cleanRef: targetNote) else { return }
        let targetURL = targetNoteObj.fileURL.standardizedFileURL.resolvingSymlinksInPath()
        let rootDir = activeSearchRootDirectory()

        Task { [weak self] in
            let didModify = await Task.detached(priority: .utility) {
                NoteLinkSearchService.shared.removeOrphanBlockIdIfUnused(
                    in: rootDir,
                    targetFileURL: targetURL,
                    blockId: blockId
                )
            }.value
            if didModify {
                self?.onVaultLinksUpdated?([targetURL])
            }
        }
    }

    /// 在「已固定列表 + 默认目录所有 .md」中按 Obsidian 最短路径规则查找匹配笔记
    private func resolveNoteInObsidianNotes(cleanRef: String) -> PinnedNote? {
        let store = PinnedNotesStore.shared
        let pinnedNotes = store.notes
        let pinnedPathSet = Set(pinnedNotes.map { $0.fileURL.standardizedFileURL.path })
        let folderItems = store.scanDirectoryNotes(excludingPaths: pinnedPathSet)

        struct Candidate {
            let note: PinnedNote
            let stdPath: String
            let pathWithoutExtLower: String
            let fileNameWithoutExtLower: String
            let isPinned: Bool
        }

        var candidates: [Candidate] = []
        candidates.reserveCapacity(pinnedNotes.count + folderItems.count)

        for note in pinnedNotes {
            let std = note.fileURL.standardizedFileURL
            let noExt = std.deletingPathExtension()
            candidates.append(Candidate(
                note: note,
                stdPath: std.path,
                pathWithoutExtLower: noExt.path.lowercased(),
                fileNameWithoutExtLower: noExt.lastPathComponent.lowercased(),
                isPinned: true
            ))
        }
        for item in folderItems {
            let std = item.url.standardizedFileURL
            let noExt = std.deletingPathExtension()
            candidates.append(Candidate(
                note: PinnedNote(url: std, isPinnedTop: false),
                stdPath: std.path,
                pathWithoutExtLower: noExt.path.lowercased(),
                fileNameWithoutExtLower: noExt.lastPathComponent.lowercased(),
                isPinned: false
            ))
        }

        let refLower = cleanRef
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        guard !refLower.isEmpty else { return nil }

        // 优先级 1：相对当前笔记同目录的精确路径匹配
        if let baseDir = currentNote?.fileURL.deletingLastPathComponent().standardizedFileURL {
            let expectedNoExt = baseDir.appendingPathComponent(cleanRef).standardizedFileURL.path.lowercased()
            if let hit = candidates.first(where: { $0.pathWithoutExtLower == expectedNoExt }) {
                return hit.note
            }
        }

        // 优先级 2：带子目录路径的后缀匹配（如 [[Projects/Plan]]）
        if refLower.contains("/") {
            let suffix = "/\(refLower)"
            if let hit = candidates.first(where: { $0.pathWithoutExtLower.hasSuffix(suffix) }) {
                return hit.note
            }
        }

        // 优先级 3：按文件名精确匹配（优先同目录或已固定列表）
        let targetName = (refLower as NSString).lastPathComponent
        let exactNameHits = candidates.filter { $0.fileNameWithoutExtLower == targetName }
        if exactNameHits.isEmpty {
            return nil
        }
        if let baseDirPath = currentNote?.fileURL.deletingLastPathComponent().standardizedFileURL.path {
            if let sameDirHit = exactNameHits.first(where: { URL(fileURLWithPath: $0.stdPath).deletingLastPathComponent().path == baseDirPath }) {
                return sameDirHit.note
            }
        }
        return exactNameHits.first(where: { $0.isPinned })?.note ?? exactNameHits.first?.note
    }

    private static var obsidianConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/obsidian/obsidian.json")
    }

    private static func readRegisteredVaultPaths() -> [String] {
        guard let data = try? Data(contentsOf: obsidianConfigURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let vaults = json["vaults"] as? [String: [String: Any]] else {
            return []
        }
        return vaults.values.compactMap { $0["path"] as? String }
    }

    private static func hasRegisteredObsidianVaults() -> Bool {
        !readRegisteredVaultPaths().isEmpty
    }

    private static func findRegisteredObsidianVault(for fileURL: URL) -> (vaultName: String, relativeFilePath: String)? {
        let targetPath = fileURL.path
        // 若存在嵌套仓库，优先匹配路径最长的仓库
        let vaultPaths = readRegisteredVaultPaths().sorted { $0.count > $1.count }
        for rawVaultPath in vaultPaths {
            let vaultURL = URL(fileURLWithPath: rawVaultPath).standardizedFileURL.resolvingSymlinksInPath()
            let prefix = vaultURL.path.hasSuffix("/") ? vaultURL.path : vaultURL.path + "/"
            if targetPath.hasPrefix(prefix) {
                let relPath = String(targetPath.dropFirst(prefix.count))
                let vaultName = vaultURL.lastPathComponent
                if !vaultName.isEmpty && !relPath.isEmpty {
                    return (vaultName, relPath)
                }
            }
        }
        return nil
    }

    private static func findRegisteredObsidianVaultName(forDirectory dirURL: URL) -> String? {
        let targetPath = dirURL.path
        let vaultPaths = readRegisteredVaultPaths().sorted { $0.count > $1.count }
        for rawVaultPath in vaultPaths {
            let vaultURL = URL(fileURLWithPath: rawVaultPath).standardizedFileURL.resolvingSymlinksInPath()
            let prefix = vaultURL.path.hasSuffix("/") ? vaultURL.path : vaultURL.path + "/"
            if targetPath == vaultURL.path || targetPath.hasPrefix(prefix) {
                let vaultName = vaultURL.lastPathComponent
                if !vaultName.isEmpty {
                    return vaultName
                }
            }
        }
        return nil
    }

    func revealInFinder() {
        guard let note = currentNote else { return }
        NSWorkspace.shared.activateFileViewerSelecting([note.fileURL])
    }

    func copyPathToPasteboard() {
        guard let note = currentNote else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(note.fileURL.path, forType: .string)
    }

    /// 直接重命名当前 Markdown 笔记文件，并自动同步更新 Obsidian Vault 内的双链与相对链接
    @discardableResult
    func renameCurrentNote(to rawTitle: String, latestMarkdown: String? = nil) -> NoteRenameResult {
        guard let current = currentNote else {
            return NoteRenameResult(success: false, newTitle: "", newURL: nil, errorMessage: L10n.t("当前没有打开的笔记", "No active note"))
        }

        let oldURL = current.fileURL.standardizedFileURL
        let oldTitle = current.displayTitle
        let ext = oldURL.pathExtension.isEmpty ? "md" : oldURL.pathExtension

        var cleaned = rawTitle
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 若用户输入了 .md / .markdown 后缀则剥离，统一保持原扩展名
        let lower = cleaned.lowercased()
        if lower.hasSuffix(".markdown") {
            cleaned = String(cleaned.dropLast(9)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if lower.hasSuffix(".md") {
            cleaned = String(cleaned.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard !cleaned.isEmpty else {
            return NoteRenameResult(
                success: false,
                newTitle: oldTitle,
                newURL: nil,
                errorMessage: L10n.t("文件名不能为空", "File name cannot be empty")
            )
        }

        let forbiddenChars = CharacterSet(charactersIn: "/\\:*?\"<>|\0")
        if cleaned == "." || cleaned == ".." || cleaned.rangeOfCharacter(from: forbiddenChars) != nil {
            return NoteRenameResult(
                success: false,
                newTitle: oldTitle,
                newURL: nil,
                errorMessage: L10n.t("文件名不能包含 / \\ : * ? \" < > | 等特殊字符", "File name cannot contain / \\ : * ? \" < > |")
            )
        }

        if cleaned == oldTitle {
            return NoteRenameResult(success: true, newTitle: oldTitle, newURL: oldURL, errorMessage: nil)
        }

        let dirURL = oldURL.deletingLastPathComponent()
        let newURL = dirURL.appendingPathComponent("\(cleaned).\(ext)").standardizedFileURL
        let fm = FileManager.default

        let isCaseOnlyRename = oldURL.lastPathComponent.lowercased() == newURL.lastPathComponent.lowercased()
        if !isCaseOnlyRename && fm.fileExists(atPath: newURL.path) {
            return NoteRenameResult(
                success: false,
                newTitle: oldTitle,
                newURL: nil,
                errorMessage: L10n.t("已存在同名笔记「\(cleaned)」", "A note named \"\(cleaned)\" already exists")
            )
        }

        // 重命名前刷盘保存可能仍在防抖队列中的正文修改
        if let latestMarkdown {
            syncManager.writeBody(latestMarkdown)
        }

        syncManager.stopWatching()
        do {
            if isCaseOnlyRename {
                // macOS 大小写不敏感文件系统：先中转临时名再改为目标大小写
                let tempURL = dirURL.appendingPathComponent(".\(UUID().uuidString).\(ext)")
                try fm.moveItem(at: oldURL, to: tempURL)
                try fm.moveItem(at: tempURL, to: newURL)
            } else {
                try fm.moveItem(at: oldURL, to: newURL)
            }
        } catch {
            syncManager.rebindURLAfterRename(oldURL)
            return NoteRenameResult(
                success: false,
                newTitle: oldTitle,
                newURL: nil,
                errorMessage: L10n.t("重命名失败：\(error.localizedDescription)", "Rename failed: \(error.localizedDescription)")
            )
        }

        syncManager.rebindURLAfterRename(newURL)
        NoteLinkSearchService.shared.invalidateCache()
        LocalTaskActivityLog.shared.migrateFilePath(from: oldURL, to: newURL)
        LocalNoteChangeLog.shared.migrateFilePath(from: oldURL, to: newURL)
        let updatedNote = PinnedNotesStore.shared.updateNotePath(from: oldURL, to: newURL)
        currentNote = updatedNote
        editorController.setNoteTitle(updatedNote.displayTitle)
        onNoteRenamed?(oldURL, updatedNote)

        // 后台异步扫描 Obsidian Vault / 笔记目录并同步更新指向旧文件名的双链与相对链接
        let resolvedOld = oldURL.resolvingSymlinksInPath()
        let resolvedNew = newURL.resolvingSymlinksInPath()
        let vaultRoot = Self.findSyncRootDirectory(for: resolvedNew)
        Task { [weak self] in
            let modifiedURLs = await Task.detached(priority: .userInitiated) {
                Self.updateMarkdownLinksForRename(
                    in: vaultRoot,
                    oldURL: resolvedOld,
                    newURL: resolvedNew
                )
            }.value
            if !modifiedURLs.isEmpty {
                self?.onVaultLinksUpdated?(modifiedURLs)
            }
        }

        return NoteRenameResult(success: true, newTitle: updatedNote.displayTitle, newURL: newURL, errorMessage: nil)
    }

    /// 供多窗口同步：当另一个窗口把当前文件重命名时原地跟进
    func applyExternalRename(from oldURL: URL, to updatedNote: PinnedNote) {
        guard let current = currentNote,
              current.fileURL.standardizedFileURL.path == oldURL.standardizedFileURL.path else {
            return
        }
        currentNote = updatedNote
        syncManager.rebindURLAfterRename(updatedNote.fileURL)
        editorController.setNoteTitle(updatedNote.displayTitle)
    }

    private static func findSyncRootDirectory(for fileURL: URL) -> URL {
        let targetPath = fileURL.path
        let vaultPaths = readRegisteredVaultPaths().sorted { $0.count > $1.count }
        for rawVaultPath in vaultPaths {
            let vaultURL = URL(fileURLWithPath: rawVaultPath).standardizedFileURL.resolvingSymlinksInPath()
            let prefix = vaultURL.path.hasSuffix("/") ? vaultURL.path : vaultURL.path + "/"
            if targetPath.hasPrefix(prefix) {
                return vaultURL
            }
        }
        let defaultDir = URL(fileURLWithPath: PinnedNotesStore.shared.newNoteDirectoryPath, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        let defaultPrefix = defaultDir.path.hasSuffix("/") ? defaultDir.path : defaultDir.path + "/"
        if targetPath.hasPrefix(defaultPrefix) {
            return defaultDir
        }
        return fileURL.deletingLastPathComponent()
    }

    /// 扫描仓库内所有 Markdown 文件，安全更新指向已重命名笔记的 [[WikiLinks]] 与相对 Markdown 链接（跳过代码块）
    private nonisolated static func updateMarkdownLinksForRename(in rootDir: URL, oldURL: URL, newURL: URL) -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootDir.path) else { return [] }

        let oldBaseName = oldURL.deletingPathExtension().lastPathComponent
        let newBaseName = newURL.deletingPathExtension().lastPathComponent
        let oldFileName = oldURL.lastPathComponent
        let newFileName = newURL.lastPathComponent
        guard oldBaseName != newBaseName else { return [] }

        let rootPrefix = rootDir.path.hasSuffix("/") ? rootDir.path : rootDir.path + "/"
        let oldRelPath = oldURL.path.hasPrefix(rootPrefix) ? String(oldURL.path.dropFirst(rootPrefix.count)) : oldFileName
        let newRelPath = newURL.path.hasPrefix(rootPrefix) ? String(newURL.path.dropFirst(rootPrefix.count)) : newFileName
        let oldRelNoExt = (oldRelPath as NSString).deletingPathExtension
        let newRelNoExt = (newRelPath as NSString).deletingPathExtension

        let wikiRegex = try? NSRegularExpression(pattern: #"(!?\[\[)([^\[\]\r\n]+)(\]\])"#)
        let mdLinkRegex = try? NSRegularExpression(pattern: #"(!?\[[^\]\r\n]*\]\()([^)\r\n]+)(\))"#)
        guard let wikiRegex, let mdLinkRegex else { return [] }

        let keys: [URLResourceKey] = [.isDirectoryKey]
        guard let enumerator = fm.enumerator(
            at: rootDir,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        var modifiedFiles: [URL] = []

        for case let fileURL as URL in enumerator {
            let isDir = (try? fileURL.resourceValues(forKeys: Set(keys)).isDirectory) ?? false
            if isDir {
                let name = fileURL.lastPathComponent
                if name.hasPrefix(".") || name == "node_modules" {
                    enumerator.skipDescendants()
                }
                continue
            }
            let ext = fileURL.pathExtension.lowercased()
            guard ext == "md" || ext == "markdown" else { continue }
            guard let raw = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }

            // 快速预检：文件内不含旧文件名（含 URL 编码形式）时直接跳过，大幅提升大仓库速度
            let encodedOldBase = oldBaseName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? oldBaseName
            if raw.range(of: oldBaseName, options: .caseInsensitive) == nil &&
               raw.range(of: encodedOldBase, options: .caseInsensitive) == nil {
                continue
            }

            let updated = rewriteLinksInMarkdown(
                raw,
                sourceFileURL: fileURL.standardizedFileURL.resolvingSymlinksInPath(),
                rootDir: rootDir,
                oldURL: oldURL,
                oldBaseName: oldBaseName,
                newBaseName: newBaseName,
                oldRelNoExt: oldRelNoExt,
                newRelNoExt: newRelNoExt,
                oldFileName: oldFileName,
                newFileName: newFileName,
                wikiRegex: wikiRegex,
                mdLinkRegex: mdLinkRegex
            )

            if updated != raw {
                do {
                    try updated.write(to: fileURL, atomically: true, encoding: .utf8)
                    modifiedFiles.append(fileURL.standardizedFileURL)
                } catch {
                    continue
                }
            }
        }

        return modifiedFiles
    }

    private nonisolated static func rewriteLinksInMarkdown(
        _ content: String,
        sourceFileURL: URL,
        rootDir: URL,
        oldURL: URL,
        oldBaseName: String,
        newBaseName: String,
        oldRelNoExt: String,
        newRelNoExt: String,
        oldFileName: String,
        newFileName: String,
        wikiRegex: NSRegularExpression,
        mdLinkRegex: NSRegularExpression
    ) -> String {
        let lines = content.components(separatedBy: "\n")
        var resultLines: [String] = []
        resultLines.reserveCapacity(lines.count)
        var inFence = false
        var fenceChar: Character = "`"
        var fenceCount = 0

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let firstChar = trimmed.first!
                let runCount = trimmed.prefix(while: { $0 == firstChar }).count
                if !inFence {
                    inFence = true
                    fenceChar = firstChar
                    fenceCount = runCount
                } else if firstChar == fenceChar && runCount >= fenceCount {
                    inFence = false
                }
                resultLines.append(line)
                continue
            }

            if inFence {
                resultLines.append(line)
                continue
            }

            // 按行内代码反引号拆分，仅改写非代码片段
            let rewritten = rewriteLineOutsideInlineCode(line) { segment in
                var text = segment
                // 1. 替换 [[WikiLink]]
                let nsText1 = text as NSString
                let wikiMatches = wikiRegex.matches(in: text, range: NSRange(location: 0, length: nsText1.length))
                if !wikiMatches.isEmpty {
                    let mutable = NSMutableString(string: text)
                    for match in wikiMatches.reversed() {
                        let innerRange = match.range(at: 2)
                        let inner = nsText1.substring(with: innerRange)
                        if let replacedInner = rewriteWikiInner(
                            inner,
                            oldBaseName: oldBaseName,
                            newBaseName: newBaseName,
                            oldRelNoExt: oldRelNoExt,
                            newRelNoExt: newRelNoExt
                        ) {
                            mutable.replaceCharacters(in: innerRange, with: replacedInner)
                        }
                    }
                    text = mutable as String
                }

                // 2. 替换相对 Markdown 链接 [text](target.md)
                let nsText2 = text as NSString
                let mdMatches = mdLinkRegex.matches(in: text, range: NSRange(location: 0, length: nsText2.length))
                if !mdMatches.isEmpty {
                    let mutable = NSMutableString(string: text)
                    for match in mdMatches.reversed() {
                        let targetRange = match.range(at: 2)
                        let rawTarget = nsText2.substring(with: targetRange)
                        if let replacedTarget = rewriteMarkdownLinkTarget(
                            rawTarget,
                            sourceFileURL: sourceFileURL,
                            rootDir: rootDir,
                            oldURL: oldURL,
                            oldFileName: oldFileName,
                            newFileName: newFileName,
                            oldBaseName: oldBaseName,
                            newBaseName: newBaseName
                        ) {
                            mutable.replaceCharacters(in: targetRange, with: replacedTarget)
                        }
                    }
                    text = mutable as String
                }

                return text
            }
            resultLines.append(rewritten)
        }

        return resultLines.joined(separator: "\n")
    }

    private nonisolated static func rewriteLineOutsideInlineCode(_ line: String, transform: (String) -> String) -> String {
        if !line.contains("`") {
            return transform(line)
        }
        var out = ""
        var buffer = ""
        var inCode = false
        for ch in line {
            if ch == "`" {
                if inCode {
                    out.append(ch)
                    inCode = false
                } else {
                    if !buffer.isEmpty {
                        out.append(transform(buffer))
                        buffer = ""
                    }
                    out.append(ch)
                    inCode = true
                }
            } else if inCode {
                out.append(ch)
            } else {
                buffer.append(ch)
            }
        }
        if !buffer.isEmpty {
            out.append(transform(buffer))
        }
        return out
    }

    private nonisolated static func rewriteWikiInner(
        _ inner: String,
        oldBaseName: String,
        newBaseName: String,
        oldRelNoExt: String,
        newRelNoExt: String
    ) -> String? {
        let pipeParts = inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        let targetWithAnchor = String(pipeParts[0])
        let aliasSuffix = pipeParts.count > 1 ? "|\(pipeParts[1])" : ""

        let pathPart: String
        let anchorSuffix: String
        if let hashIdx = targetWithAnchor.firstIndex(of: "#") {
            pathPart = String(targetWithAnchor[..<hashIdx])
            anchorSuffix = String(targetWithAnchor[hashIdx...])
        } else {
            pathPart = targetWithAnchor
            anchorSuffix = ""
        }

        let trimmedPath = pathPart.trimmingCharacters(in: .whitespaces)
        guard !trimmedPath.isEmpty else { return nil }

        let extSuffix: String
        let cleanNoExt: String
        if trimmedPath.lowercased().hasSuffix(".markdown") {
            extSuffix = String(trimmedPath.suffix(9))
            cleanNoExt = String(trimmedPath.dropLast(9))
        } else if trimmedPath.lowercased().hasSuffix(".md") {
            extSuffix = String(trimmedPath.suffix(3))
            cleanNoExt = String(trimmedPath.dropLast(3))
        } else {
            extSuffix = ""
            cleanNoExt = trimmedPath
        }

        let normalized = cleanNoExt.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let leadingSlash = cleanNoExt.hasPrefix("/") ? "/" : ""
        let newPathPart: String?

        if normalized.caseInsensitiveCompare(oldBaseName) == .orderedSame {
            newPathPart = "\(leadingSlash)\(newBaseName)\(extSuffix)"
        } else if normalized.caseInsensitiveCompare(oldRelNoExt) == .orderedSame {
            newPathPart = "\(leadingSlash)\(newRelNoExt)\(extSuffix)"
        } else if normalized.lowercased().hasSuffix("/\(oldBaseName.lowercased())") {
            // 同父目录短路径匹配（如 SubDir/OldName）
            let parentPrefix = String(normalized.dropLast(oldBaseName.count))
            let expectedSuffix = "/\(oldRelNoExt.lowercased())"
            if oldRelNoExt.lowercased() == normalized.lowercased() ||
               expectedSuffix.hasSuffix("/\(normalized.lowercased())") {
                newPathPart = "\(leadingSlash)\(parentPrefix)\(newBaseName)\(extSuffix)"
            } else {
                newPathPart = nil
            }
        } else {
            newPathPart = nil
        }

        guard let replaced = newPathPart else { return nil }
        return "\(replaced)\(anchorSuffix)\(aliasSuffix)"
    }

    private nonisolated static func rewriteMarkdownLinkTarget(
        _ rawTarget: String,
        sourceFileURL: URL,
        rootDir: URL,
        oldURL: URL,
        oldFileName: String,
        newFileName: String,
        oldBaseName: String,
        newBaseName: String
    ) -> String? {
        let trimmed = rawTarget.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") || lower.hasPrefix("obsidian://") || lower.hasPrefix("#") {
            return nil
        }

        // 保留可选的 "title" 部分
        var urlPart = trimmed
        var titleSuffix = ""
        if let quoteIdx = trimmed.firstIndex(of: "\"") {
            let before = trimmed[..<quoteIdx]
            if let lastSpace = before.lastIndex(where: { $0.isWhitespace }) {
                urlPart = String(trimmed[..<lastSpace])
                titleSuffix = String(trimmed[lastSpace...])
            }
        }

        let isAngleBracket = urlPart.hasPrefix("<") && urlPart.hasSuffix(">")
        if isAngleBracket {
            urlPart = String(urlPart.dropFirst().dropLast())
        }

        let pathOnly: String
        let anchorSuffix: String
        if let hashIdx = urlPart.firstIndex(of: "#") {
            pathOnly = String(urlPart[..<hashIdx])
            anchorSuffix = String(urlPart[hashIdx...])
        } else {
            pathOnly = urlPart
            anchorSuffix = ""
        }

        let decodedPath = pathOnly.removingPercentEncoding ?? pathOnly
        guard !decodedPath.isEmpty else { return nil }

        // 解析路径是否指向 oldURL
        let baseDir = sourceFileURL.deletingLastPathComponent()
        let resolvedFromSource = URL(fileURLWithPath: decodedPath, relativeTo: baseDir).standardizedFileURL.resolvingSymlinksInPath()
        let resolvedFromRoot = URL(fileURLWithPath: decodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/")), relativeTo: rootDir).standardizedFileURL.resolvingSymlinksInPath()

        let oldPathLower = oldURL.path.lowercased()
        let oldNoExtLower = oldURL.deletingPathExtension().path.lowercased()

        let matchesWithExt = resolvedFromSource.path.lowercased() == oldPathLower || resolvedFromRoot.path.lowercased() == oldPathLower
        let matchesNoExt = resolvedFromSource.path.lowercased() == oldNoExtLower || resolvedFromRoot.path.lowercased() == oldNoExtLower
        guard matchesWithExt || matchesNoExt else { return nil }

        let oldTail = matchesWithExt ? oldFileName : oldBaseName
        let newTail = matchesWithExt ? newFileName : newBaseName
        guard decodedPath.lowercased().hasSuffix(oldTail.lowercased()) else { return nil }

        let prefixPath = String(decodedPath.dropLast(oldTail.count))
        let newDecodedPath = prefixPath + newTail

        let usesPercentEncoding = pathOnly.contains("%")
        let encodedPath: String
        if usesPercentEncoding {
            encodedPath = newDecodedPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? newDecodedPath
        } else {
            encodedPath = newDecodedPath
        }

        let wrapped = isAngleBracket ? "<\(encodedPath)\(anchorSuffix)>" : "\(encodedPath)\(anchorSuffix)"
        return "\(wrapped)\(titleSuffix)"
    }
}
