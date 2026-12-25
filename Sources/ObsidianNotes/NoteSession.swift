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
        let encodedPath = note.fileURL.path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? note.fileURL.path
        if let obsidianURL = URL(string: "obsidian://open?path=\(encodedPath)") {
            NSWorkspace.shared.open(obsidianURL)
        }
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
