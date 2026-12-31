import Foundation

/// 锚点定位目标（标题或 Obsidian 原生 Block ID）
enum NoteAnchor: Equatable, Sendable {
    case heading(String)
    case blockId(String)

    var kindString: String {
        switch self {
        case .heading: return "heading"
        case .blockId: return "blockId"
        }
    }

    var valueString: String {
        switch self {
        case .heading(let h): return h
        case .blockId(let id): return id
        }
    }

    /// 解析 `[[target]]` 中的 `#标题` 或 `#^blockId`
    static func parse(from rawAnchor: String?) -> NoteAnchor? {
        guard var raw = rawAnchor?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if raw.hasPrefix("#") {
            raw = String(raw.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("^") {
            let id = String(raw.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            return id.isEmpty ? nil : .blockId(id)
        }
        return .heading(raw)
    }
}

struct VaultNoteCandidate: Sendable {
    let url: URL
    let path: String
    let title: String
    let linkTarget: String
    let folderLabel: String
    let modifiedAt: Date
    let isInDefaultDir: Bool
}

struct WikiNoteSearchHit: Sendable {
    let path: String
    let title: String
    let linkTarget: String
    let folder: String
    let isCurrent: Bool
    let isPinned: Bool

    func toDictionary() -> [String: Any] {
        [
            "path": path,
            "title": title,
            "linkTarget": linkTarget,
            "folder": folder,
            "isCurrent": isCurrent,
            "isPinned": isPinned
        ]
    }
}

struct NoteContentTargetItem: Sendable {
    let kind: String          // "heading" | "block"
    let text: String          // 展示文本 / 标题原文
    let level: Int            // 标题层级 1..6，普通行为 0
    let lineIndex: Int        // 0-based 原始行号（含 Frontmatter）
    let existingBlockId: String?
    let preview: String       // 简短摘要（用于别名）

    func toDictionary() -> [String: Any] {
        [
            "kind": kind,
            "text": text,
            "level": level,
            "lineIndex": lineIndex,
            "existingBlockId": existingBlockId ?? "",
            "preview": preview
        ]
    }
}

/// 负责整个 Obsidian Vault 的轻量索引、双链候选搜索、标题/行解析与 Obsidian 原生 Block ID 写入
final class NoteLinkSearchService: @unchecked Sendable {
    static let shared = NoteLinkSearchService()

    private struct CacheEntry {
        let rootPath: String
        let updatedAt: Date
        let notes: [VaultNoteCandidate]
    }

    private let lock = NSLock()
    private var cache: CacheEntry?
    private let cacheTTL: TimeInterval = 10.0

    func invalidateCache() {
        lock.lock()
        cache = nil
        lock.unlock()
    }

    /// 扫描并缓存整个 Obsidian Vault（或默认目录）下的所有 `.md` / `.markdown` 笔记
    func listVaultNotes(rootDir: URL, defaultDir: URL, extraPinnedURLs: [URL]) -> [VaultNoteCandidate] {
        let stdRoot = rootDir.standardizedFileURL.resolvingSymlinksInPath()
        let stdDefault = defaultDir.standardizedFileURL.resolvingSymlinksInPath()
        let rootKey = "\(stdRoot.path)|\(stdDefault.path)"

        lock.lock()
        if let existing = cache,
           existing.rootPath == rootKey,
           Date().timeIntervalSince(existing.updatedAt) < cacheTTL {
            let cached = existing.notes
            lock.unlock()
            return mergeExtraPinned(cached, extraPinnedURLs: extraPinnedURLs, rootDir: stdRoot, defaultDir: stdDefault)
        }
        lock.unlock()

        let scanned = scanDirectory(rootDir: stdRoot, defaultDir: stdDefault)
        lock.lock()
        cache = CacheEntry(rootPath: rootKey, updatedAt: Date(), notes: scanned)
        lock.unlock()

        return mergeExtraPinned(scanned, extraPinnedURLs: extraPinnedURLs, rootDir: stdRoot, defaultDir: stdDefault)
    }

    /// 搜索整个 Obsidian Vault 中的匹配笔记（排序：当前笔记 > 已固定 > 默认目录 > 最近修改）
    func searchNotes(
        query: String,
        rootDir: URL,
        defaultDir: URL,
        currentFileURL: URL?,
        pinnedPaths: Set<String>,
        extraPinnedURLs: [URL],
        limit: Int = 20
    ) -> [WikiNoteSearchHit] {
        let all = listVaultNotes(rootDir: rootDir, defaultDir: defaultDir, extraPinnedURLs: extraPinnedURLs)
        let currentPath = currentFileURL?.standardizedFileURL.resolvingSymlinksInPath().path
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        struct Scored {
            let item: VaultNoteCandidate
            let score: Int
            let isCurrent: Bool
            let isPinned: Bool
        }

        var scored: [Scored] = []
        scored.reserveCapacity(min(all.count, 64))

        for note in all {
            let isCurrent = (currentPath != nil && note.path == currentPath)
            let isPinned = pinnedPaths.contains(note.url.standardizedFileURL.path) || pinnedPaths.contains(note.path)

            if q.isEmpty {
                var base = 0
                if isCurrent { base += 300 }
                if isPinned { base += 200 }
                if note.isInDefaultDir { base += 80 }
                scored.append(Scored(item: note, score: base, isCurrent: isCurrent, isPinned: isPinned))
                continue
            }

            let titleLower = note.title.lowercased()
            let folderLower = note.folderLabel.lowercased()
            let targetLower = note.linkTarget.lowercased()

            var matchScore = 0
            if titleLower == q {
                matchScore = 1000
            } else if titleLower.hasPrefix(q) {
                matchScore = 820
            } else if titleLower.contains(q) {
                matchScore = 620
            } else if targetLower.contains(q) {
                matchScore = 440
            } else if folderLower.contains(q) {
                matchScore = 300
            } else if fuzzySubsequenceMatch(query: q, text: titleLower) {
                matchScore = 240
            } else {
                continue
            }

            if isCurrent { matchScore += 60 }
            if isPinned { matchScore += 45 }
            if note.isInDefaultDir { matchScore += 20 }
            scored.append(Scored(item: note, score: matchScore, isCurrent: isCurrent, isPinned: isPinned))
        }

        scored.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.item.modifiedAt != b.item.modifiedAt { return a.item.modifiedAt > b.item.modifiedAt }
            return a.item.title.localizedCaseInsensitiveCompare(b.item.title) == .orderedAscending
        }

        return scored.prefix(limit).map { entry in
            WikiNoteSearchHit(
                path: entry.item.path,
                title: entry.item.title,
                linkTarget: entry.item.linkTarget,
                folder: entry.item.folderLabel,
                isCurrent: entry.isCurrent,
                isPinned: entry.isPinned
            )
        }
    }

    /// 按 Obsidian 最短路径规则解析双链目标到 Vault 内的实际 `.md` 文件
    func resolveNoteInVault(
        cleanRef: String,
        rootDir: URL,
        defaultDir: URL,
        currentFileURL: URL?,
        pinnedPaths: Set<String>,
        extraPinnedURLs: [URL]
    ) -> URL? {
        let refLower = cleanRef.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        guard !refLower.isEmpty else { return nil }

        let all = listVaultNotes(rootDir: rootDir, defaultDir: defaultDir, extraPinnedURLs: extraPinnedURLs)
        let currentBaseDir = currentFileURL?.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()

        // 1. 相对当前文件同目录精确匹配
        if let baseDir = currentBaseDir {
            let expectedNoExt = baseDir.appendingPathComponent(cleanRef).standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
            if let hit = all.first(where: { $0.url.deletingPathExtension().path.lowercased() == expectedNoExt }) {
                return hit.url
            }
        }

        // 2. 带子目录路径后缀匹配
        if refLower.contains("/") {
            let suffix = "/\(refLower)"
            if let hit = all.first(where: { $0.url.deletingPathExtension().path.lowercased().hasSuffix(suffix) }) {
                return hit.url
            }
        }

        // 3. 按无扩展名文件名精确匹配（优先同目录 > 已固定 > 默认目录 > 最近修改）
        let targetName = (refLower as NSString).lastPathComponent
        let exactHits = all.filter { $0.title.lowercased() == targetName }
        guard !exactHits.isEmpty else { return nil }

        if let basePath = currentBaseDir?.path,
           let sameDir = exactHits.first(where: { $0.url.deletingLastPathComponent().path == basePath }) {
            return sameDir.url
        }
        if let pinned = exactHits.first(where: { pinnedPaths.contains($0.path) || pinnedPaths.contains($0.url.standardizedFileURL.path) }) {
            return pinned.url
        }
        if let inDefault = exactHits.first(where: { $0.isInDefaultDir }) {
            return inDefault.url
        }
        return exactHits.sorted { $0.modifiedAt > $1.modifiedAt }.first?.url
    }

    /// 解析指定笔记文件内的标题（mode = "heading"）或正文/待办行（mode = "block"）
    func listTargetsInFile(fileURL: URL, mode: String, query: String, limit: Int = 25) -> [NoteContentTargetItem] {
        guard let raw = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        let items = Self.parseContentTargets(markdown: raw, mode: mode)
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let filtered: [NoteContentTargetItem]
        if q.isEmpty {
            filtered = items
        } else {
            filtered = items.filter { item in
                let hay = item.text.lowercased()
                return hay.contains(q) || fuzzySubsequenceMatch(query: q, text: hay)
            }
        }

        return Array(filtered.prefix(limit))
    }

    /// 确保目标笔记文件的指定行末尾带有 Obsidian 原生 `^blockId`（已有则复用，没有则自动安全写入）
    func ensureBlockId(fileURL: URL, lineIndex: Int) -> (blockId: String, didModify: Bool)? {
        guard let raw = try? String(contentsOf: fileURL, encoding: .utf8) else { return nil }
        let usesCRLF = raw.contains("\r\n")
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        guard lineIndex >= 0 && lineIndex < lines.count else { return nil }

        let targetLine = lines[lineIndex]
        if let existing = Self.extractTrailingBlockId(from: targetLine) {
            return (existing, false)
        }

        // 收集全文已有 blockId 避免碰撞
        var usedIds = Set<String>()
        for line in lines {
            if let id = Self.extractTrailingBlockId(from: line) {
                usedIds.insert(id.lowercased())
            }
        }

        let newId = Self.generateBlockId(excluding: usedIds)
        let trimmedRight = targetLine.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
        lines[lineIndex] = "\(trimmedRight) ^\(newId)"

        let output = lines.joined(separator: usesCRLF ? "\r\n" : "\n")
        do {
            try output.write(to: fileURL, atomically: true, encoding: .utf8)
            return (newId, true)
        } catch {
            return nil
        }
    }

    /// 当用户删除或取消跨笔记块引用双链时，检查仓库内是否还有其他笔记引用该 ^blockId；若零引用则安全移除目标行尾的 ^blockId
    func removeOrphanBlockIdIfUnused(
        in rootDir: URL,
        targetFileURL: URL,
        blockId: String
    ) -> Bool {
        let cleanId = blockId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return false }

        let fm = FileManager.default
        guard fm.fileExists(atPath: targetFileURL.path) else { return false }

        // 1. 扫描仓库内所有 .md 文件，确认是否仍有 [[...#^blockId]] 引用
        let needle = "#^\(cleanId)"
        let keys: [URLResourceKey] = [.isDirectoryKey]
        if let enumerator = fm.enumerator(
            at: rootDir,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            let escaped = NSRegularExpression.escapedPattern(for: cleanId)
            let refRegex = try? NSRegularExpression(
                pattern: #"\[\[[^\]\r\n]*#\^"# + escaped + #"(?:\|[^\]\r\n]*)?\]\]"#,
                options: [.caseInsensitive]
            )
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
                guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
                if content.range(of: needle, options: .caseInsensitive) == nil { continue }
                let ns = content as NSString
                if refRegex?.firstMatch(in: content, range: NSRange(location: 0, length: ns.length)) != nil {
                    // 仍有其他笔记引用，保留目标行 ^blockId
                    return false
                }
            }
        }

        // 2. 无人引用：安全移除目标文件行尾对应的 ^blockId
        guard let raw = try? String(contentsOf: targetFileURL, encoding: .utf8) else { return false }
        let usesCRLF = raw.contains("\r\n")
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        let escaped = NSRegularExpression.escapedPattern(for: cleanId)
        let tailPattern = #"[ \t]*\^"# + escaped + #"[ \t]*$"#
        var modified = false

        for idx in 0..<lines.count {
            let replaced = lines[idx].replacingOccurrences(of: tailPattern, with: "", options: [.regularExpression, .caseInsensitive])
            if replaced != lines[idx] {
                lines[idx] = replaced
                modified = true
            }
        }
        guard modified else { return false }

        let output = lines.joined(separator: usesCRLF ? "\r\n" : "\n")
        do {
            try output.write(to: targetFileURL, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    // MARK: - 内部解析辅助

    private func scanDirectory(rootDir: URL, defaultDir: URL) -> [VaultNoteCandidate] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootDir.path) else { return [] }

        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        guard let enumerator = fm.enumerator(
            at: rootDir,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        let rootPrefix = rootDir.path.hasSuffix("/") ? rootDir.path : rootDir.path + "/"
        let defaultPrefix = defaultDir.path.hasSuffix("/") ? defaultDir.path : defaultDir.path + "/"

        struct RawFile {
            let url: URL
            let title: String
            let relNoExt: String
            let folderLabel: String
            let modDate: Date
            let isInDefaultDir: Bool
        }

        var rawFiles: [RawFile] = []
        var titleCounts: [String: Int] = [:]

        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                let name = fileURL.lastPathComponent
                if name.hasPrefix(".") || name == "node_modules" {
                    enumerator.skipDescendants()
                }
                continue
            }
            let ext = fileURL.pathExtension.lowercased()
            guard ext == "md" || ext == "markdown" else { continue }

            let stdURL = fileURL.standardizedFileURL.resolvingSymlinksInPath()
            let title = stdURL.deletingPathExtension().lastPathComponent
            guard !title.isEmpty else { continue }

            let relPath = stdURL.path.hasPrefix(rootPrefix) ? String(stdURL.path.dropFirst(rootPrefix.count)) : stdURL.lastPathComponent
            let relNoExt = (relPath as NSString).deletingPathExtension
            let parentRel = (relPath as NSString).deletingLastPathComponent
            let folderLabel = (parentRel.isEmpty || parentRel == ".") ? rootDir.lastPathComponent : parentRel
            let modDate = values?.contentModificationDate ?? .distantPast
            let inDefault = stdURL.path == defaultDir.path || stdURL.path.hasPrefix(defaultPrefix)

            titleCounts[title.lowercased(), default: 0] += 1
            rawFiles.append(RawFile(
                url: stdURL,
                title: title,
                relNoExt: relNoExt,
                folderLabel: folderLabel,
                modDate: modDate,
                isInDefaultDir: inDefault
            ))
        }

        return rawFiles.map { item in
            let isUnique = (titleCounts[item.title.lowercased()] ?? 0) <= 1
            return VaultNoteCandidate(
                url: item.url,
                path: item.url.path,
                title: item.title,
                linkTarget: isUnique ? item.title : item.relNoExt,
                folderLabel: item.folderLabel,
                modifiedAt: item.modDate,
                isInDefaultDir: item.isInDefaultDir
            )
        }
    }

    private func mergeExtraPinned(
        _ base: [VaultNoteCandidate],
        extraPinnedURLs: [URL],
        rootDir: URL,
        defaultDir: URL
    ) -> [VaultNoteCandidate] {
        var existingPaths = Set(base.map { $0.path })
        var result = base
        let defaultPrefix = defaultDir.path.hasSuffix("/") ? defaultDir.path : defaultDir.path + "/"

        for url in extraPinnedURLs {
            let std = url.standardizedFileURL.resolvingSymlinksInPath()
            guard !existingPaths.contains(std.path),
                  FileManager.default.fileExists(atPath: std.path) else { continue }
            let title = std.deletingPathExtension().lastPathComponent
            guard !title.isEmpty else { continue }
            let modDate = (try? std.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let folder = std.deletingLastPathComponent().lastPathComponent
            let inDefault = std.path.hasPrefix(defaultPrefix)
            existingPaths.insert(std.path)
            result.append(VaultNoteCandidate(
                url: std,
                path: std.path,
                title: title,
                linkTarget: title,
                folderLabel: folder.isEmpty ? rootDir.lastPathComponent : folder,
                modifiedAt: modDate,
                isInDefaultDir: inDefault
            ))
        }
        return result
    }

    private static func parseContentTargets(markdown: String, mode: String) -> [NoteContentTargetItem] {
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var startIdx = 0
        // 跳过 YAML Frontmatter
        if lines.count >= 2 && lines[0].trimmingCharacters(in: .whitespaces) == "---" {
            for i in 1..<lines.count {
                if lines[i].trimmingCharacters(in: .whitespaces) == "---" {
                    startIdx = i + 1
                    break
                }
            }
        }

        let headingRegex = try? NSRegularExpression(pattern: #"^(#{1,6})\s+(.+?)\s*#*$"#)
        var items: [NoteContentTargetItem] = []
        var inFence = false
        var fenceChar: Character = "`"
        var fenceCount = 0

        for idx in startIdx..<lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let first = trimmed.first!
                let run = trimmed.prefix(while: { $0 == first }).count
                if !inFence {
                    inFence = true
                    fenceChar = first
                    fenceCount = run
                } else if first == fenceChar && run >= fenceCount {
                    inFence = false
                }
                continue
            }
            if inFence || trimmed.isEmpty { continue }

            let nsTrimmed = trimmed as NSString
            if let m = headingRegex?.firstMatch(in: trimmed, range: NSRange(location: 0, length: nsTrimmed.length)),
               m.numberOfRanges >= 3 {
                let level = m.range(at: 1).length
                let rawHeading = nsTrimmed.substring(with: m.range(at: 2))
                let existingId = extractTrailingBlockId(from: rawHeading)
                let cleanHeading = cleanDisplayText(rawHeading)
                guard !cleanHeading.isEmpty else { continue }

                if mode == "heading" {
                    items.append(NoteContentTargetItem(
                        kind: "heading",
                        text: cleanHeading,
                        level: level,
                        lineIndex: idx,
                        existingBlockId: existingId,
                        preview: cleanHeading
                    ))
                } else {
                    items.append(NoteContentTargetItem(
                        kind: "block",
                        text: cleanHeading,
                        level: level,
                        lineIndex: idx,
                        existingBlockId: existingId,
                        preview: makePreview(cleanHeading)
                    ))
                }
                continue
            }

            if mode == "heading" { continue }

            // 跳过分割线、纯图片行、表格分隔行
            if trimmed == "---" || trimmed == "***" || trimmed == "___" { continue }
            if trimmed.hasPrefix("![") || trimmed.hasPrefix("![[") { continue }
            if trimmed.range(of: #"^\|?[\s:|-]+\|?$"#, options: .regularExpression) != nil { continue }

            let existingId = extractTrailingBlockId(from: line)
            let cleaned = cleanDisplayText(trimmed)
            guard !cleaned.isEmpty else { continue }

            items.append(NoteContentTargetItem(
                kind: "block",
                text: cleaned,
                level: 0,
                lineIndex: idx,
                existingBlockId: existingId,
                preview: makePreview(cleaned)
            ))
        }

        return items
    }

    static func extractTrailingBlockId(from line: String) -> String? {
        let regex = try? NSRegularExpression(pattern: #"(?:^|\s)\^([A-Za-z0-9-]+)\s*$"#)
        let ns = line as NSString
        guard let m = regex?.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else {
            return nil
        }
        return ns.substring(with: m.range(at: 1))
    }

    private static func cleanDisplayText(_ raw: String) -> String {
        var text = raw
        // 移除末尾 ^blockId
        text = text.replacingOccurrences(of: #"\s*\^[A-Za-z0-9-]+\s*$"#, with: "", options: .regularExpression)
        // 移除标题/列表/待办/引用前缀
        text = text.replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"^[-*+]\s+\[[ xX\/!-]\]\s+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"^(?:[-*+]|\d+\.)\s+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"^>+\s*"#, with: "", options: .regularExpression)
        // 移除注释与完成日期尾巴
        text = text.replacingOccurrences(of: #"%%[\s\S]+?%%"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"==([^=\n]+?)=="#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s*✅\s*\d{4}-\d{2}-\d{2}\s*$"#, with: "", options: .regularExpression)
        // 化简链接与双链展示
        text = text.replacingOccurrences(of: #"\[\[[^\]|]+\|([^\]]+)\]\]"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\[\[([^\]]+)\]\]"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\[([^\]]+)\]\([^\)]+\)"#, with: "$1", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func makePreview(_ text: String, maxChars: Int = 28) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= maxChars { return trimmed }
        return String(trimmed.prefix(maxChars)) + "…"
    }

    private static func generateBlockId(excluding used: Set<String>) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        for _ in 0..<32 {
            var chars: [Character] = []
            chars.reserveCapacity(6)
            for _ in 0..<6 {
                chars.append(alphabet[Int.random(in: 0..<alphabet.count)])
            }
            let candidate = String(chars)
            if !used.contains(candidate) {
                return candidate
            }
        }
        return String(UUID().uuidString.prefix(6)).lowercased()
    }

    private func fuzzySubsequenceMatch(query: String, text: String) -> Bool {
        var qIdx = query.startIndex
        var tIdx = text.startIndex
        while qIdx < query.endIndex && tIdx < text.endIndex {
            if query[qIdx] == text[tIdx] {
                qIdx = query.index(after: qIdx)
            }
            tIdx = text.index(after: tIdx)
        }
        return qIdx == query.endIndex
    }
}
