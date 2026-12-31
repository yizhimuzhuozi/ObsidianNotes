import Foundation

@MainActor
final class FileSyncManager: ObservableObject {
    @Published private(set) var currentURL: URL?
    @Published private(set) var syncHint: String = ""
    @Published private(set) var fileMissing: Bool = false
    @Published private(set) var saveFailed: Bool = false

    /// 外部文件发生变化时回调正文内容给编辑器
    var onExternalContentReload: ((String) -> Void)?

    private var preservedFrontmatter: String = ""
    private var lastSyncedBody: String = ""
    private var pendingFailedBody: String?
    private var lastWriteTimestamp: Date = .distantPast
    private var fileDescriptor: Int32 = -1
    private var dispatchSource: DispatchSourceFileSystemObject?
    private var pendingRewatchWorkItem: DispatchWorkItem?

    deinit {
        // 清理文件监听
        dispatchSource?.cancel()
    }

    func open(url: URL) -> String {
        stopWatching()
        currentURL = url
        fileMissing = false
        saveFailed = false
        pendingFailedBody = nil
        syncHint = ""

        guard FileManager.default.fileExists(atPath: url.path) else {
            fileMissing = true
            preservedFrontmatter = ""
            lastSyncedBody = ""
            return ""
        }

        let raw = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let (frontmatter, body) = Self.splitFrontmatter(raw)
        preservedFrontmatter = frontmatter
        lastSyncedBody = body

        startWatching(url: url)
        return body
    }

    func writeBody(_ body: String) {
        guard let url = currentURL else { return }
        let normalized = Self.normalizeBody(body)
        if !saveFailed && normalized == Self.normalizeBody(lastSyncedBody) { return }

        let previous = lastSyncedBody
        let fullContent = preservedFrontmatter + normalized + (normalized.isEmpty || normalized.hasSuffix("\n") ? "" : "\n")
        do {
            try fullContent.write(to: url, atomically: true, encoding: .utf8)
            lastSyncedBody = normalized
            lastWriteTimestamp = Date()
            LocalTaskActivityLog.shared.recordAddedTasks(previousMarkdown: previous, newMarkdown: normalized, fileURL: url)
            LocalNoteChangeLog.shared.recordChanges(previousMarkdown: previous, newMarkdown: normalized, fileURL: url)
            fileMissing = false
            saveFailed = false
            pendingFailedBody = nil
            syncHint = "已同步"
        } catch {
            pendingFailedBody = normalized
            saveFailed = true
            syncHint = "保存失败"
        }
    }

    func retrySave() {
        guard let pending = pendingFailedBody else { return }
        writeBody(pending)
    }

    func refreshIfChangedOnDisk() {
        guard let url = currentURL else { return }
        handleExternalFileEvent(url: url)
    }

    /// 文件在原地重命名后更新绑定路径与监听，不触发整页重载以免打断编辑与光标
    func rebindURLAfterRename(_ newURL: URL) {
        stopWatching()
        currentURL = newURL
        fileMissing = false
        saveFailed = false
        pendingFailedBody = nil
        lastWriteTimestamp = Date()
        syncHint = "已同步"
        startWatching(url: newURL)
    }

    func stopWatching() {
        pendingRewatchWorkItem?.cancel()
        pendingRewatchWorkItem = nil
        if let source = dispatchSource {
            source.cancel()
            dispatchSource = nil
        }
        // fileDescriptor 由 source 的 cancelHandler 关闭
    }

    private func startWatching(url: URL) {
        let fd = Darwin.open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        fileDescriptor = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .attrib, .extend],
            queue: .main
        )

        source.setEventHandler { [weak self] in
            guard let self else { return }
            let flags = source.data
            if flags.contains(.rename) || flags.contains(.delete) {
                // Obsidian 或 macOS 原子保存会替换 inode，延迟短暂重绑
                self.scheduleRewatchAndReload(url: url)
            } else {
                self.handleExternalFileEvent(url: url)
            }
        }

        source.setCancelHandler {
            Darwin.close(fd)
        }

        dispatchSource = source
        source.resume()
    }

    private func scheduleRewatchAndReload(url: URL) {
        pendingRewatchWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.currentURL?.path == url.path else { return }
            self.stopWatching()
            if FileManager.default.fileExists(atPath: url.path) {
                self.fileMissing = false
                self.startWatching(url: url)
                self.handleExternalFileEvent(url: url)
            } else {
                self.fileMissing = true
            }
        }
        pendingRewatchWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: item)
    }

    private func handleExternalFileEvent(url: URL) {
        guard currentURL?.path == url.path else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            fileMissing = true
            return
        }
        fileMissing = false

        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return }
        let (frontmatter, body) = Self.splitFrontmatter(raw)

        // 若与刚写入的内容一致，不重载编辑器，避免打断输入与光标
        if Self.normalizeBody(body) == Self.normalizeBody(lastSyncedBody) {
            preservedFrontmatter = frontmatter
            return
        }

        // 极短时间内刚自己写完，做一次防抖二次比对
        if Date().timeIntervalSince(lastWriteTimestamp) < 0.25 {
            preservedFrontmatter = frontmatter
            return
        }

        let previous = lastSyncedBody
        preservedFrontmatter = frontmatter
        lastSyncedBody = body
        LocalTaskActivityLog.shared.recordAddedTasks(previousMarkdown: previous, newMarkdown: body, fileURL: url)
        LocalNoteChangeLog.shared.recordChanges(previousMarkdown: previous, newMarkdown: body, fileURL: url)
        syncHint = "已从外部更新"
        onExternalContentReload?(body)
    }

    /// 无损拆分 Obsidian YAML Frontmatter (`--- ... ---`)，兼容空属性块与闭合行尾空格
    nonisolated static func splitFrontmatter(_ text: String) -> (frontmatter: String, body: String) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        guard lines.count >= 2,
              lines[0].trimmingCharacters(in: .whitespaces) == "---" else {
            return ("", normalized)
        }
        for idx in 1..<lines.count {
            if lines[idx].trimmingCharacters(in: .whitespaces) == "---" {
                let fmLines = lines[0...idx].joined(separator: "\n") + "\n"
                let bodyLines = (idx + 1 < lines.count) ? lines[(idx + 1)...].joined(separator: "\n") : ""
                return (fmLines, bodyLines)
            }
        }
        return ("", normalized)
    }

    private static func normalizeBody(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .newlines)
    }
}
