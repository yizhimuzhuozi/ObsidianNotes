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
            let body = syncManager.open(url: note.fileURL)
            editorController.loadMarkdown(body, title: note.displayTitle)
        } else {
            syncManager.stopWatching()
            editorController.loadMarkdown("", title: nil)
        }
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
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd_HHmmss"
            let fileName = "\(baseName)_\(formatter.string(from: Date())).\(ext)"
            let destURL = attachmentsDir.appendingPathComponent(fileName)
            try fm.copyItem(at: stdSource, to: destURL)
            return "\(folderName)/\(fileName)"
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

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let fileName = "Pasted_\(formatter.string(from: Date())).\(ext)"
        let destURL = attachmentsDir.appendingPathComponent(fileName)

        do {
            if !fm.fileExists(atPath: attachmentsDir.path) {
                try fm.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)
            }
            try data.write(to: destURL, options: .atomic)
            return "\(folderName)/\(fileName)"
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
