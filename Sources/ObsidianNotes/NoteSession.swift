import AppKit
import Foundation

enum NoteWindowShortcut {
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
    case escape                 // Esc
}

@MainActor
final class NoteWindowSession: ObservableObject, Identifiable {
    let id = UUID()

    @Published var currentNote: PinnedNote?
    @Published var isAlwaysOnTop: Bool {
        didSet { onAlwaysOnTopChanged?(isAlwaysOnTop) }
    }
    @Published var isWindowFocused: Bool = true

    let editorController = WebEditorController()
    let syncManager = FileSyncManager()

    var onAlwaysOnTopChanged: ((Bool) -> Void)?
    var onOpenInNewWindow: ((PinnedNote) -> Void)?
    var onDebugOverlay: ((String) -> Void)?
    var onShowUpdatePanel: (() -> Void)?
    var onWindowShortcut: ((NoteWindowShortcut) -> Bool)?
    var onWindowClose: (() -> Void)?
    var onWindowMinimize: (() -> Void)?
    var onWindowZoom: (() -> Void)?

    init(initialNote: PinnedNote?, alwaysOnTop: Bool) {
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

        editorController.onOpenWikiLink = { [weak self] target, forceObsidian in
            self?.openWikiLink(target: target, forceObsidian: forceObsidian)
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

        syncManager.onExternalContentReload = { [weak self] updatedBody in
            guard let self else { return }
            self.editorController.loadMarkdown(updatedBody, title: self.currentNote?.displayTitle)
        }

        editorController.setFontScale(PinnedNotesStore.shared.fontScale.factor)

        if let initialNote {
            selectNote(initialNote)
        }
    }

    func selectNote(_ note: PinnedNote?) {
        currentNote = note
        if let note {
            PinnedNotesStore.shared.lastSelectedNoteID = note.id
            PinnedNotesStore.shared.lastSelectedNotePath = note.fileURL.standardizedFileURL.path
            let body = syncManager.open(url: note.fileURL)
            editorController.loadMarkdown(body, title: note.displayTitle)
        } else {
            syncManager.stopWatching()
            editorController.loadMarkdown("", title: nil)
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
    /// - 若目标笔记已加入 Obsidian Notes（固定列表 + 所选默认目录内全部 .md），则在 Obsidian Notes 新建独立窗口打开
    /// - 否则通过 Obsidian 官方 URI 直接在 Obsidian 仓库中打开（保留 #标题 锚点）
    func openWikiLink(target rawTarget: String, forceObsidian: Bool = false) {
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

        let cleanRef: String = {
            let lower = noteRef.lowercased()
            if lower.hasSuffix(".markdown") {
                return String(noteRef.dropLast(9))
            } else if lower.hasSuffix(".md") {
                return String(noteRef.dropLast(3))
            }
            return noteRef
        }()

        // 1. 若不强制跳 Obsidian 且指向某篇笔记，先检查是否已加入 Obsidian Notes（固定列表 + 默认目录所有 .md）
        if !forceObsidian, !cleanRef.isEmpty, let matchedNote = resolveNoteInObsidianNotes(cleanRef: cleanRef) {
            let currentPath = currentNote?.fileURL.standardizedFileURL.path
            let matchedPath = matchedNote.fileURL.standardizedFileURL.path
            if currentPath == matchedPath {
                // 指向当前正在编辑的笔记自身，避免弹出一模一样的重复窗口
                editorController.focus()
            } else {
                onOpenInNewWindow?(matchedNote)
            }
            return
        }

        // 2. 未加入 Obsidian Notes（或显式点击「在 Obsidian 打开」）：跳转 Obsidian 仓库打开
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
                    onOpenInNewWindow?(PinnedNote(url: directURL, isPinnedTop: false))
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
}
