import Foundation
import SwiftUI

enum CalendarTaskKind: String, Hashable {
    case added      // 当天新增
    case completed  // 当天完成
    case due        // 当天计划/到期 (📅 / ⏳)
}

struct CalendarTaskItem: Identifiable, Hashable {
    let id = UUID()
    let text: String
    let kind: CalendarTaskKind
    let isCompleted: Bool
    let completedDate: String?
    let dueDate: String?
    let dueTime: String?
    let sourceURL: URL
    let sourceTitle: String
    let taskOrdinal: Int?
}

enum CalendarNoteChangeKind: String, Codable, Hashable {
    case added      // 当天新增内容
    case modified   // 当天更改内容
}

struct CalendarNoteChangeItem: Identifiable, Hashable {
    let id: String
    let kind: CalendarNoteChangeKind
    let text: String
    let lineIndex: Int?
    let sourceURL: URL
    let timestamp: Date
}

struct CalendarNoteItem: Identifiable, Hashable {
    let id: String
    let title: String
    let preview: String
    let sourceURL: URL
    let activityDate: Date
    let isCreatedToday: Bool
    var changes: [CalendarNoteChangeItem] = []
}

struct DayTaskSummary {
    var added: [CalendarTaskItem] = []
    var completed: [CalendarTaskItem] = []
    var due: [CalendarTaskItem] = []
    var notes: [CalendarNoteItem] = []

    var hasAddedOrDue: Bool { !added.isEmpty || !due.isEmpty }
    var hasCompleted: Bool { !completed.isEmpty }
    var hasNotes: Bool { !notes.isEmpty }
    var hasAny: Bool { hasAddedOrDue || hasCompleted || hasNotes }

    var allItems: [CalendarTaskItem] {
        completed + added + due
    }
}

@MainActor
final class CalendarStatsEngine {
    /// 扫描已固定笔记 + 默认日记目录的 .md 文件，精准区分「完成」「新增」「到期计划」三类
    static func scan(store: PinnedNotesStore) -> [String: DayTaskSummary] {
        var result: [String: DayTaskSummary] = [:]
        var visitedPaths: Set<String> = []
        var urlsToScan: [URL] = []

        for note in store.notes {
            let u = note.fileURL.standardizedFileURL
            if visitedPaths.insert(u.path).inserted {
                urlsToScan.append(u)
            }
        }

        let dirURL = URL(fileURLWithPath: store.newNoteDirectoryPath, isDirectory: true).standardizedFileURL
        let fm = FileManager.default
        if fm.fileExists(atPath: dirURL.path),
           let enumerator = fm.enumerator(
               at: dirURL,
               includingPropertiesForKeys: [.isDirectoryKey],
               options: [.skipsHiddenFiles, .skipsPackageDescendants]
           ) {
            for case let fileURL as URL in enumerator {
                let isDir = (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir {
                    let name = fileURL.lastPathComponent
                    if name.hasPrefix(".") || name == "node_modules" {
                        enumerator.skipDescendants()
                    }
                    continue
                }
                let std = fileURL.standardizedFileURL
                let ext = std.pathExtension.lowercased()
                if (ext == "md" || ext == "markdown"), visitedPaths.insert(std.path).inserted {
                    urlsToScan.append(std)
                }
            }
        }

        let taskRegex = try? NSRegularExpression(pattern: #"^\s*[-*]\s+\[([ xX\/!-])\]\s+(.+)$"#)
        let doneDateRegex = try? NSRegularExpression(pattern: #"✅\s*(\d{4}-\d{2}-\d{2})"#)
        let createdDateRegex = try? NSRegularExpression(pattern: #"➕\s*(\d{4}-\d{2}-\d{2})"#)
        let dueDateRegex = try? NSRegularExpression(pattern: #"(?:📅|⏳)\s*(\d{4}-\d{2}-\d{2})(?:\s+(\d{2}:\d{2}))?"#)
        let fileDateRegex = try? NSRegularExpression(pattern: #"^(\d{4}-\d{2}-\d{2})"#)
        let compactFileDateRegex = try? NSRegularExpression(pattern: #"^(\d{4})(\d{2})(\d{2})"#)

        // 记录当前磁盘上每个任务文本的真实完成态与文件内任务序号，方便回填本机新增日志并精准跳转
        var liveCompletionStatus: [String: (isDone: Bool, doneDate: String?, ordinal: Int)] = [:]
        // 记录当前磁盘上每个文件的清洗后正文行集合，用于清理已删除的笔记改动日志
        var liveLineTextsByFile: [String: Set<String>] = [:]
        // 记录已通过磁盘显式日期（➕ YYYY-MM-DD 或日期命名文件）归入新增的任务，避免本机日志跨天重复统计
        var addedFromDiskKeys: Set<String> = []

        for fileURL in urlsToScan {
            guard let raw = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            liveLineTextsByFile[fileURL.path] = Set(Self.extractComparableLines(raw).map(\.text))
            let title = fileURL.deletingPathExtension().lastPathComponent
            let resourceValues = try? fileURL.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            let creationDate = resourceValues?.creationDate
            let modificationDate = resourceValues?.contentModificationDate ?? creationDate ?? Date.distantPast

            var fileDateKey: String?
            let nsTitle = title as NSString
            if let m = fileDateRegex?.firstMatch(in: title, range: NSRange(location: 0, length: nsTitle.length)),
               m.numberOfRanges > 1 {
                fileDateKey = nsTitle.substring(with: m.range(at: 1))
            } else if let m = compactFileDateRegex?.firstMatch(in: title, range: NSRange(location: 0, length: nsTitle.length)),
                      m.numberOfRanges > 3 {
                let y = nsTitle.substring(with: m.range(at: 1))
                let mo = nsTitle.substring(with: m.range(at: 2))
                let d = nsTitle.substring(with: m.range(at: 3))
                fileDateKey = "\(y)-\(mo)-\(d)"
            }

            // 收集当天记录的笔记（文件名日期 + 创建日期 + 修改日期，同天自动去重）
            let notePreview = Self.extractNotePreview(raw)
            var noteDateKeys: [(key: String, date: Date, isCreated: Bool)] = []
            var seenNoteKeys: Set<String> = []
            if let fileDateKey, seenNoteKeys.insert(fileDateKey).inserted {
                noteDateKeys.append((fileDateKey, modificationDate, true))
            }
            if let creationDate {
                let cKey = Self.dateKey(from: creationDate)
                if seenNoteKeys.insert(cKey).inserted {
                    noteDateKeys.append((cKey, creationDate, true))
                }
            }
            if let modDate = resourceValues?.contentModificationDate {
                let mKey = Self.dateKey(from: modDate)
                if seenNoteKeys.insert(mKey).inserted {
                    noteDateKeys.append((mKey, modDate, false))
                }
            }
            for entry in noteDateKeys {
                let noteItem = CalendarNoteItem(
                    id: "\(entry.key)|\(fileURL.path)",
                    title: title,
                    preview: notePreview,
                    sourceURL: fileURL,
                    activityDate: entry.date,
                    isCreatedToday: entry.isCreated
                )
                result[entry.key, default: DayTaskSummary()].notes.append(noteItem)
            }

            let lines = raw.components(separatedBy: .newlines)
            var taskOrdinalInFile = 0
            for line in lines {
                let nsLine = line as NSString
                guard let tm = taskRegex?.firstMatch(in: line, range: NSRange(location: 0, length: nsLine.length)),
                      tm.numberOfRanges >= 3 else {
                    continue
                }

                let currentOrdinal = taskOrdinalInFile
                taskOrdinalInFile += 1

                let checkFlag = nsLine.substring(with: tm.range(at: 1)).lowercased()
                let isDone = (checkFlag == "x")
                let isCancelled = (checkFlag == "-")
                let bodyRaw = nsLine.substring(with: tm.range(at: 2)).trimmingCharacters(in: .whitespaces)
                if bodyRaw.isEmpty { continue }

                let cleanText = Self.cleanTaskText(bodyRaw)
                let nsBody = bodyRaw as NSString

                var doneDateStr: String?
                if isDone,
                   let dm = doneDateRegex?.firstMatch(in: bodyRaw, range: NSRange(location: 0, length: nsBody.length)),
                   dm.numberOfRanges > 1 {
                    doneDateStr = nsBody.substring(with: dm.range(at: 1))
                }

                liveCompletionStatus["\(fileURL.path)|\(cleanText)"] = (isDone, doneDateStr, currentOrdinal)

                // 1. 当天完成（✅ YYYY-MM-DD）
                if let doneDateStr {
                    let item = CalendarTaskItem(
                        text: cleanText,
                        kind: .completed,
                        isCompleted: true,
                        completedDate: doneDateStr,
                        dueDate: nil,
                        dueTime: nil,
                        sourceURL: fileURL,
                        sourceTitle: title,
                        taskOrdinal: currentOrdinal
                    )
                    result[doneDateStr, default: DayTaskSummary()].completed.append(item)
                }

                // 2. 当天新增（显式 ➕ YYYY-MM-DD，或日期命名文件里的任务）
                var addedDateKey: String?
                if let cm = createdDateRegex?.firstMatch(in: bodyRaw, range: NSRange(location: 0, length: nsBody.length)),
                   cm.numberOfRanges > 1 {
                    addedDateKey = nsBody.substring(with: cm.range(at: 1))
                } else if let fileDateKey {
                    addedDateKey = fileDateKey
                }

                if let addedDateKey {
                    addedFromDiskKeys.insert("\(fileURL.path)|\(cleanText)")
                    let item = CalendarTaskItem(
                        text: cleanText,
                        kind: .added,
                        isCompleted: isDone,
                        completedDate: doneDateStr,
                        dueDate: nil,
                        dueTime: nil,
                        sourceURL: fileURL,
                        sourceTitle: title,
                        taskOrdinal: currentOrdinal
                    )
                    result[addedDateKey, default: DayTaskSummary()].added.append(item)
                }

                // 3. 到期 / 计划日期（📅 / ⏳ YYYY-MM-DD [HH:mm]）：仅对「尚未完成且未取消」的任务在到期日提醒；
                //    已经勾选完成或已取消的任务不再作为到期提醒
                if !isDone, !isCancelled,
                   let duem = dueDateRegex?.firstMatch(in: bodyRaw, range: NSRange(location: 0, length: nsBody.length)),
                   duem.numberOfRanges > 1 {
                    let dueKey = nsBody.substring(with: duem.range(at: 1))
                    var dueTimeStr: String? = nil
                    if duem.numberOfRanges > 2 {
                        let timeRange = duem.range(at: 2)
                        if timeRange.location != NSNotFound {
                            dueTimeStr = nsBody.substring(with: timeRange)
                        }
                    }
                    let item = CalendarTaskItem(
                        text: cleanText,
                        kind: .due,
                        isCompleted: false,
                        completedDate: nil,
                        dueDate: dueKey,
                        dueTime: dueTimeStr,
                        sourceURL: fileURL,
                        sourceTitle: title,
                        taskOrdinal: currentOrdinal
                    )
                    result[dueKey, default: DayTaskSummary()].due.append(item)
                }
            }
        }

        // 4. 清理本机日志中已不存在于磁盘文件的历史打字碎片/已删任务，并合并真实有效的新增任务
        let validKeysByFile: [String: Set<String>] = {
            var map: [String: Set<String>] = [:]
            for key in liveCompletionStatus.keys {
                if let sep = key.firstIndex(of: "|") {
                    let path = String(key[..<sep])
                    let text = String(key[key.index(after: sep)...])
                    map[path, default: []].insert(text)
                }
            }
            return map
        }()
        LocalTaskActivityLog.shared.pruneMissingEntries(validTextsByFile: validKeysByFile, scannedFilePaths: visitedPaths)
        LocalNoteChangeLog.shared.pruneMissingEntries(validLinesByFile: liveLineTextsByFile, scannedFilePaths: visitedPaths)

        let localNoteChangesMap = LocalNoteChangeLog.shared.allEntries()
        for (dateStr, entries) in localNoteChangesMap {
            var groupedByFile: [String: [LocalNoteChangeLog.Entry]] = [:]
            for entry in entries {
                guard let validSet = liveLineTextsByFile[entry.filePath],
                      validSet.contains(entry.text) else {
                    continue
                }
                groupedByFile[entry.filePath, default: []].append(entry)
            }
            guard !groupedByFile.isEmpty else { continue }

            var dayNotes = result[dateStr]?.notes ?? []
            for (filePath, fileEntries) in groupedByFile {
                let sorted = fileEntries.sorted { $0.timestamp > $1.timestamp }
                let changeItems = sorted.enumerated().map { idx, entry in
                    CalendarNoteChangeItem(
                        id: "\(dateStr)|\(filePath)|\(entry.kind)|\(entry.text)|\(idx)",
                        kind: CalendarNoteChangeKind(rawValue: entry.kind) ?? .modified,
                        text: entry.text,
                        lineIndex: entry.lineIndex,
                        sourceURL: URL(fileURLWithPath: filePath),
                        timestamp: Date(timeIntervalSince1970: entry.timestamp)
                    )
                }
                if let existingIdx = dayNotes.firstIndex(where: { $0.sourceURL.standardizedFileURL.path == filePath }) {
                    dayNotes[existingIdx].changes = changeItems
                } else {
                    let url = URL(fileURLWithPath: filePath)
                    let latestDate = changeItems.first?.timestamp ?? Date()
                    dayNotes.append(
                        CalendarNoteItem(
                            id: "\(dateStr)|\(filePath)",
                            title: url.deletingPathExtension().lastPathComponent,
                            preview: changeItems.first?.text ?? "",
                            sourceURL: url,
                            activityDate: latestDate,
                            isCreatedToday: false,
                            changes: changeItems
                        )
                    )
                }
            }
            result[dateStr, default: DayTaskSummary()].notes = dayNotes
        }

        let localAddedMap = LocalTaskActivityLog.shared.allAddedEntries()
        for (dateStr, entries) in localAddedMap {
            for entry in entries {
                let clean = Self.cleanTaskText(entry.text)
                if clean.isEmpty { continue }
                let taskKey = "\(entry.filePath)|\(clean)"
                // 仅展示当前在磁盘对应 .md 文件中真实存在的任务，彻底杜绝打字中间态残留
                guard let status = liveCompletionStatus[taskKey] else { continue }
                // 若该任务已由文件日期或 ➕ 日期归入某天新增，不再跨天重复统计
                if addedFromDiskKeys.contains(taskKey) { continue }
                let existing = result[dateStr]?.added ?? []
                if existing.contains(where: { $0.sourceURL.standardizedFileURL.path == entry.filePath && $0.text == clean }) { continue }

                let url = URL(fileURLWithPath: entry.filePath)
                let item = CalendarTaskItem(
                    text: clean,
                    kind: .added,
                    isCompleted: status.isDone,
                    completedDate: status.doneDate,
                    dueDate: nil,
                    dueTime: nil,
                    sourceURL: url,
                    sourceTitle: url.deletingPathExtension().lastPathComponent,
                    taskOrdinal: status.ordinal
                )
                result[dateStr, default: DayTaskSummary()].added.append(item)
            }
        }

        // 将已有任务新增日志（含历史日期）补充合并进对应笔记的改动列表，确保老记录也能直接展开跳转
        for (dateStr, summary) in result {
            var dayNotes = summary.notes
            var notesModified = false
            for task in summary.added {
                let filePath = task.sourceURL.standardizedFileURL.path
                let cleanedText = Self.stripInlineMarkdown(task.text)
                guard cleanedText.count >= 2 else { continue }
                guard let idx = dayNotes.firstIndex(where: { $0.sourceURL.standardizedFileURL.path == filePath }) else {
                    continue
                }
                if dayNotes[idx].changes.contains(where: { $0.text == cleanedText }) {
                    continue
                }
                dayNotes[idx].changes.append(
                    CalendarNoteChangeItem(
                        id: "\(dateStr)|\(filePath)|task-added|\(cleanedText)|\(dayNotes[idx].changes.count)",
                        kind: .added,
                        text: cleanedText,
                        lineIndex: nil,
                        sourceURL: task.sourceURL,
                        timestamp: dayNotes[idx].activityDate
                    )
                )
                notesModified = true
            }
            if notesModified {
                result[dateStr]?.notes = dayNotes
            }
        }

        // 每日笔记按最近活动时间倒序排列
        for key in result.keys {
            result[key]?.notes.sort { $0.activityDate > $1.activityDate }
        }

        return result
    }

    struct ComparableLine: Hashable {
        let lineIndex: Int
        let text: String
    }

    static func extractComparableLines(_ raw: String) -> [ComparableLine] {
        var lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if lines.count >= 2, lines[0].trimmingCharacters(in: .whitespaces) == "---" {
            if let closeIdx = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
                lines = Array(lines[(closeIdx + 1)...])
            }
        }

        var result: [ComparableLine] = []
        var inCodeFence = false
        for (idx, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inCodeFence.toggle()
                continue
            }
            if inCodeFence || trimmed.isEmpty || trimmed == "---" || trimmed == "***" { continue }
            if trimmed.hasPrefix("![") || trimmed.hasPrefix("![[") { continue }

            let cleaned = cleanDisplayLine(trimmed)
            let containsLink = trimmed.range(of: #"\[[^\]]*\]\([^\)]+\)|\[\[[^\]]+\]\]"#, options: .regularExpression) != nil
            if cleaned.count >= 2 || (containsLink && !cleaned.isEmpty) {
                result.append(ComparableLine(lineIndex: idx, text: cleaned))
            }
        }
        return result
    }

    static func cleanDisplayLine(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"^[-*]\s+\[[ xX\/!-]\]\s+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"^[-*>\d.]+\s+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"%%[\s\S]+?%%"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s*\^[A-Za-z0-9-]+$"#, with: "", options: .regularExpression)
        text = cleanTaskText(text)
        text = stripInlineMarkdown(text)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func stripInlineMarkdown(_ raw: String) -> String {
        var text = raw
        text = text.replacingOccurrences(of: #"\*\*([^\*\n]+?)\*\*"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"__([^_\n]+?)__"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"~~([^~\n]+?)~~"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"==([^=\n]+?)=="#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"`([^`\n]+?)`"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\*([^\*\n]+?)\*"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\[\[([^\]|]+)\|([^\]]+)\]\]"#, with: "$2", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\[\[([^\]]+)\]\]"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\*\*|__|~~|==|`"#, with: "", options: .regularExpression)
        return text
    }

    static func extractNotePreview(_ raw: String) -> String {
        extractComparableLines(raw).first?.text ?? ""
    }

    static func dateKey(from date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: date)
    }

    static func cleanTaskText(_ raw: String) -> String {
        var text = raw
        text = text.replacingOccurrences(of: #"\s*✅\s*\d{4}-\d{2}-\d{2}"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s*(?:➕|📅|⏳)\s*\d{4}-\d{2}-\d{2}(?:\s+\d{2}:\d{2})?"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s*[⏫🔼🔽🔺]\s*"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\[([^\]]+)\]\([^\)]+\)(?=[^\s,.;:!?，。；：！？、）\)\]])"#, with: "$1 ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\[([^\]]+)\]\([^\)]+\)"#, with: "$1", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 本机静默新增任务日志：不向 .md 写入多余符号，自动追踪每天真正新增的任务，并实时替换打字中间态
@MainActor
final class LocalTaskActivityLog {
    static let shared = LocalTaskActivityLog()

    struct Entry: Codable, Hashable {
        let text: String
        let filePath: String
    }

    private let key = "ObsidianNotes.localAddedTasksByDate.v1"
    private var storage: [String: [Entry]] = [:]

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: [Entry]].self, from: data) {
            self.storage = decoded
        }
    }

    func recordAddedTasks(previousMarkdown: String, newMarkdown: String, fileURL: URL) {
        let path = fileURL.standardizedFileURL.path
        let oldLines = extractCleanTaskTexts(previousMarkdown)
        let newLines = extractCleanTaskTexts(newMarkdown)
        let oldSet = Set(oldLines)
        let newSet = Set(newLines)

        let removedFromPrev = oldLines.filter { !newSet.contains($0) }
        let addedInNew = newLines.filter { !oldSet.contains($0) && $0.count >= 2 }

        let today = CalendarStatsEngine.dateKey(from: Date())
        var list = storage[today] ?? []
        var changed = false

        // 1. 先检查今天同一文件里已记录的条目：若已被继续打字修改或删除（不在 newSet 中），先移除旧中间态
        var updatedTodayDraftCount = 0
        let beforeCount = list.count
        list.removeAll { entry in
            guard entry.filePath == path else { return false }
            if !newSet.contains(entry.text) {
                updatedTodayDraftCount += 1
                return true
            }
            return false
        }
        if list.count != beforeCount {
            changed = true
        }

        // 2. 区分「真正新建任务 / 继续打完今天的新任务」与「修改历史老任务的几个错别字」：
        //    - 如果有未命中 today 的历史行被修改（oldTaskEdited），且总任务数没增加，则不把老任务修改误算作今天新增
        let removedOldTasksCount = max(0, removedFromPrev.count - updatedTodayDraftCount)
        let newlyCreatedSlots = max(0, newLines.count - oldLines.count) + updatedTodayDraftCount

        if newlyCreatedSlots > 0, !addedInNew.isEmpty {
            // 若同时存在老任务修改，优先只记录真正新增/续写的条目（按前缀延续或末尾新行取最多 newlyCreatedSlots 条）
            let candidates: [String]
            if removedOldTasksCount == 0 || addedInNew.count <= newlyCreatedSlots {
                candidates = addedInNew
            } else {
                candidates = Array(addedInNew.suffix(newlyCreatedSlots))
            }

            for t in candidates {
                let entry = Entry(text: t, filePath: path)
                if !list.contains(entry) {
                    list.append(entry)
                    changed = true
                }
            }
        }

        guard changed else { return }
        if list.isEmpty {
            storage.removeValue(forKey: today)
        } else {
            storage[today] = list
        }
        persist()
    }

    /// 扫描日历时自动清理已在磁盘文件中不存在的打字碎片与已删除草稿
    func pruneMissingEntries(validTextsByFile: [String: Set<String>], scannedFilePaths: Set<String>) {
        var changed = false
        for (dateStr, entries) in storage {
            let filtered = entries.filter { entry in
                // 仅对本次已扫描到的文件做实时校验，避免未打开的外部路径被误清
                guard scannedFilePaths.contains(entry.filePath) else { return true }
                let clean = CalendarStatsEngine.cleanTaskText(entry.text)
                return validTextsByFile[entry.filePath]?.contains(clean) == true
            }
            if filtered.count != entries.count {
                changed = true
                if filtered.isEmpty {
                    storage.removeValue(forKey: dateStr)
                } else {
                    storage[dateStr] = filtered
                }
            }
        }
        if changed {
            persist()
        }
    }

    func allAddedEntries() -> [String: [Entry]] {
        storage
    }

    func migrateFilePath(from oldURL: URL, to newURL: URL) {
        let oldPath = oldURL.standardizedFileURL.path
        let newPath = newURL.standardizedFileURL.path
        guard oldPath != newPath else { return }
        var changed = false
        for (dateStr, entries) in storage {
            var updated: [Entry] = []
            var listChanged = false
            for entry in entries {
                if entry.filePath == oldPath {
                    let moved = Entry(text: entry.text, filePath: newPath)
                    if !updated.contains(moved) {
                        updated.append(moved)
                    }
                    listChanged = true
                } else {
                    if !updated.contains(entry) {
                        updated.append(entry)
                    }
                }
            }
            if listChanged {
                storage[dateStr] = updated
                changed = true
            }
        }
        if changed {
            persist()
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(storage) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private func extractCleanTaskTexts(_ md: String) -> [String] {
        let regex = try? NSRegularExpression(pattern: #"^\s*[-*]\s+\[([ xX\/!-])\]\s+(.+)$"#)
        return md.components(separatedBy: .newlines).compactMap { line in
            let ns = line as NSString
            guard let m = regex?.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
                  m.numberOfRanges >= 3 else { return nil }
            let rawBody = ns.substring(with: m.range(at: 2))
            let cleaned = CalendarStatsEngine.cleanTaskText(rawBody)
            return cleaned.isEmpty ? nil : cleaned
        }
    }
}

/// 本机笔记逐行改动日志：记录每天具体新增与更改的条目，自动合并打字中间态并支持日历展开跳转
@MainActor
final class LocalNoteChangeLog {
    static let shared = LocalNoteChangeLog()

    struct Entry: Codable, Hashable {
        let filePath: String
        let kind: String      // "added" | "modified"
        let text: String
        let lineIndex: Int
        let timestamp: Double
    }

    private let key = "ObsidianNotes.localNoteChangesByDate.v1"
    private let maxEntriesPerFilePerDay = 40
    private var storage: [String: [Entry]] = [:]

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: [Entry]].self, from: data) {
            self.storage = decoded
        }
    }

    func recordChanges(previousMarkdown: String, newMarkdown: String, fileURL: URL) {
        let path = fileURL.standardizedFileURL.path
        let oldLines = CalendarStatsEngine.extractComparableLines(previousMarkdown)
        let newLines = CalendarStatsEngine.extractComparableLines(newMarkdown)

        let oldTexts = oldLines.map(\.text)
        let newTexts = newLines.map(\.text)
        let oldCounts = countOccurrences(oldTexts)
        let newCounts = countOccurrences(newTexts)

        // 按多重集合找出本次真正被移除和新增/更改后的行
        var remainingOld = oldCounts
        var addedCandidates: [CalendarStatsEngine.ComparableLine] = []
        for line in newLines {
            if let c = remainingOld[line.text], c > 0 {
                remainingOld[line.text] = c - 1
            } else {
                addedCandidates.append(line)
            }
        }

        var remainingNew = newCounts
        var removedCandidates: [CalendarStatsEngine.ComparableLine] = []
        for line in oldLines {
            if let c = remainingNew[line.text], c > 0 {
                remainingNew[line.text] = c - 1
            } else {
                removedCandidates.append(line)
            }
        }

        guard !addedCandidates.isEmpty || !removedCandidates.isEmpty else { return }

        let today = CalendarStatsEngine.dateKey(from: Date())
        let now = Date().timeIntervalSince1970
        let newTextSet = Set(newTexts)

        var list = storage[today] ?? []
        var changed = false

        // 1. 先清理今天同一文件里已不在新文档中的旧中间态草稿，并记住它们原本的类型（added / modified）
        var removedDraftsByKind: [CalendarStatsEngine.ComparableLine: String] = [:]
        var removedTodayDraftEntries: [Entry] = []
        let beforeCount = list.count
        list.removeAll { entry in
            guard entry.filePath == path else { return false }
            if !newTextSet.contains(entry.text) {
                removedTodayDraftEntries.append(entry)
                return true
            }
            return false
        }
        if list.count != beforeCount {
            changed = true
        }

        for draft in removedTodayDraftEntries {
            if let match = removedCandidates.first(where: { $0.text == draft.text }) {
                removedDraftsByKind[match] = draft.kind
            }
        }

        // 2. 将 addedCandidates 与 removedCandidates 按行号接近度配对，判定是「更改」还是「新增」
        var availableRemoved = removedCandidates
        for candidate in addedCandidates {
            let trimmed = candidate.text
            guard !trimmed.isEmpty else { continue }

            var resolvedKind = "added"
            if let matchIdx = bestRemovedMatchIndex(for: candidate, in: availableRemoved) {
                let matchedRemoved = availableRemoved.remove(at: matchIdx)
                // 如果被替换的行原本就是今天新增的草稿，续写后仍保留为 "added"
                if let prevKind = removedDraftsByKind[matchedRemoved] {
                    resolvedKind = prevKind
                } else {
                    resolvedKind = "modified"
                }
            }

            // 同文件同文本去重，若已存在则更新行号和时间戳
            if let existingIdx = list.firstIndex(where: { $0.filePath == path && $0.text == trimmed }) {
                let existing = list[existingIdx]
                let finalKind = (existing.kind == "added") ? "added" : resolvedKind
                list[existingIdx] = Entry(
                    filePath: path,
                    kind: finalKind,
                    text: trimmed,
                    lineIndex: candidate.lineIndex,
                    timestamp: now
                )
            } else {
                list.append(Entry(
                    filePath: path,
                    kind: resolvedKind,
                    text: trimmed,
                    lineIndex: candidate.lineIndex,
                    timestamp: now
                ))
            }
            changed = true
        }

        // 3. 限制单个文件当天最多保留最近 N 条改动，避免极端大段粘贴撑大配置
        let fileEntries = list.filter { $0.filePath == path }
        if fileEntries.count > maxEntriesPerFilePerDay {
            let keepTexts = Set(
                fileEntries
                    .sorted { $0.timestamp > $1.timestamp }
                    .prefix(maxEntriesPerFilePerDay)
                    .map(\.text)
            )
            list.removeAll { $0.filePath == path && !keepTexts.contains($0.text) }
            changed = true
        }

        guard changed else { return }
        if list.isEmpty {
            storage.removeValue(forKey: today)
        } else {
            storage[today] = list
        }
        persist()
    }

    func pruneMissingEntries(validLinesByFile: [String: Set<String>], scannedFilePaths: Set<String>) {
        var changed = false
        for (dateStr, entries) in storage {
            let filtered = entries.filter { entry in
                guard scannedFilePaths.contains(entry.filePath) else { return true }
                return validLinesByFile[entry.filePath]?.contains(entry.text) == true
            }
            if filtered.count != entries.count {
                changed = true
                if filtered.isEmpty {
                    storage.removeValue(forKey: dateStr)
                } else {
                    storage[dateStr] = filtered
                }
            }
        }
        if changed {
            persist()
        }
    }

    func allEntries() -> [String: [Entry]] {
        storage
    }

    func migrateFilePath(from oldURL: URL, to newURL: URL) {
        let oldPath = oldURL.standardizedFileURL.path
        let newPath = newURL.standardizedFileURL.path
        guard oldPath != newPath else { return }
        var changed = false
        for (dateStr, entries) in storage {
            var updated: [Entry] = []
            var listChanged = false
            for entry in entries {
                if entry.filePath == oldPath {
                    updated.append(Entry(
                        filePath: newPath,
                        kind: entry.kind,
                        text: entry.text,
                        lineIndex: entry.lineIndex,
                        timestamp: entry.timestamp
                    ))
                    listChanged = true
                } else {
                    updated.append(entry)
                }
            }
            if listChanged {
                storage[dateStr] = updated
                changed = true
            }
        }
        if changed {
            persist()
        }
    }

    private func countOccurrences(_ items: [String]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for item in items {
            counts[item, default: 0] += 1
        }
        return counts
    }

    private func bestRemovedMatchIndex(
        for candidate: CalendarStatsEngine.ComparableLine,
        in removed: [CalendarStatsEngine.ComparableLine]
    ) -> Int? {
        guard !removed.isEmpty else { return nil }
        var bestIdx: Int?
        var bestScore = Int.min

        for (idx, oldLine) in removed.enumerated() {
            let lineDiff = abs(oldLine.lineIndex - candidate.lineIndex)
            let sharesPrefix = candidate.text.hasPrefix(String(oldLine.text.prefix(min(4, oldLine.text.count))))
                || oldLine.text.hasPrefix(String(candidate.text.prefix(min(4, candidate.text.count))))
            let containsOverlap = candidate.text.contains(oldLine.text) || oldLine.text.contains(candidate.text)

            // 只有行号相近（<= 2）或存在明显文本延续时，才判定为同一行的更改
            guard lineDiff <= 2 || sharesPrefix || containsOverlap else { continue }

            var score = 100 - lineDiff * 10
            if sharesPrefix { score += 30 }
            if containsOverlap { score += 50 }
            if score > bestScore {
                bestScore = score
                bestIdx = idx
            }
        }
        return bestIdx
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(storage) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
