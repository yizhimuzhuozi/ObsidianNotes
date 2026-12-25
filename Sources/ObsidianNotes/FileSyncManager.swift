import Foundation

@MainActor
final class FileSyncManager: ObservableObject {
    @Published private(set) var currentURL: URL?
    @Published private(set) var syncHint: String = ""
    @Published private(set) var fileMissing: Bool = false

    /// 外部文件发生变化时回调正文内容给编辑器
    var onExternalContentReload: ((String) -> Void)?

    private var preservedFrontmatter: String = ""
    private var lastSyncedBody: String = ""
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
        if normalized == Self.normalizeBody(lastSyncedBody) { return }

        let previous = lastSyncedBody
        lastSyncedBody = normalized
        lastWriteTimestamp = Date()
        LocalTaskActivityLog.shared.recordAddedTasks(previousMarkdown: previous, newMarkdown: normalized, fileURL: url)

        let fullContent = preservedFrontmatter + normalized + (normalized.isEmpty || normalized.hasSuffix("\n") ? "" : "\n")
        do {
            try fullContent.write(to: url, atomically: true, encoding: .utf8)
            fileMissing = false
            syncHint = "已同步"
        } catch {
            syncHint = "保存失败"
        }
    }

    func refreshIfChangedOnDisk() {
        guard let url = currentURL else { return }
        handleExternalFileEvent(url: url)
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
        syncHint = "已从外部更新"
        onExternalContentReload?(body)
    }

    /// 无损拆分 Obsidian YAML Frontmatter (`--- ... ---`)
    static func splitFrontmatter(_ text: String) -> (frontmatter: String, body: String) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard normalized.hasPrefix("---\n") else {
            return ("", normalized)
        }
        let afterOpening = normalized.index(normalized.startIndex, offsetBy: 4)
        if let closeRange = normalized.range(of: "\n---\n", range: afterOpening..<normalized.endIndex) {
            let fmEnd = closeRange.upperBound
            let fm = String(normalized[normalized.startIndex..<fmEnd])
            let body = String(normalized[fmEnd...])
            return (fm, body)
        }
        if normalized.hasSuffix("\n---") {
            return (normalized + "\n", "")
        }
        return ("", normalized)
    }

    private static func normalizeBody(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .newlines)
    }
}
