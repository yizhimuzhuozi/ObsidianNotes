import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
final class PinnedNotesStore: ObservableObject {
    static let shared = PinnedNotesStore()

    /// 临时演示截屏模式（仅内存覆盖，不污染用户真实 UserDefaults 配置）
    private var isEphemeralDemoMode = false

    @Published var notes: [PinnedNote] = [] {
        didSet { saveNotes() }
    }

    @Published var lastSelectedNoteID: UUID? {
        didSet {
            guard !isEphemeralDemoMode else { return }
            if let id = lastSelectedNoteID {
                UserDefaults.standard.set(id.uuidString, forKey: Keys.lastSelectedNoteID)
            } else {
                UserDefaults.standard.removeObject(forKey: Keys.lastSelectedNoteID)
            }
        }
    }

    @Published var lastSelectedNotePath: String? {
        didSet {
            guard !isEphemeralDemoMode else { return }
            if let path = lastSelectedNotePath, !path.isEmpty {
                UserDefaults.standard.set(path, forKey: Keys.lastSelectedNotePath)
            } else {
                UserDefaults.standard.removeObject(forKey: Keys.lastSelectedNotePath)
            }
        }
    }

    @Published var defaultAlwaysOnTop: Bool {
        didSet { UserDefaults.standard.set(defaultAlwaysOnTop, forKey: Keys.defaultAlwaysOnTop) }
    }

    @Published var appearance: AppAppearance {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: Keys.appearance)
            applyAppearance()
        }
    }

    @Published var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: Keys.language)
            onLanguageChanged?(language)
        }
    }

    @Published var fontScale: AppFontScale {
        didSet {
            UserDefaults.standard.set(fontScale.rawValue, forKey: Keys.fontScale)
        }
    }

    @Published var hotkeyConfig: HotkeyConfig {
        didSet {
            if let data = try? JSONEncoder().encode(hotkeyConfig) {
                UserDefaults.standard.set(data, forKey: Keys.hotkeyConfig)
            }
            onHotkeyChanged?(hotkeyConfig)
        }
    }

    /// 全局快捷键注册是否与系统或其他软件冲突
    @Published var hotkeyRegistrationFailed: Bool = false

    /// 新建日期笔记默认保存目录（同时用于任务日历扫描）
    @Published var newNoteDirectoryPath: String {
        didSet {
            guard !isEphemeralDemoMode else { return }
            UserDefaults.standard.set(newNoteDirectoryPath, forKey: Keys.newNoteDirectory)
        }
    }

    /// 粘贴/拖入图片时在笔记同级自动创建的附件子目录名（默认 Attachments）
    @Published var attachmentFolderName: String {
        didSet {
            let cleaned = Self.sanitizeFolderName(attachmentFolderName)
            UserDefaults.standard.set(cleaned, forKey: Keys.attachmentFolderName)
        }
    }

    /// 是否一键隐藏已完成的待办任务
    @Published var hideCompletedTasks: Bool {
        didSet {
            UserDefaults.standard.set(hideCompletedTasks, forKey: Keys.hideCompletedTasks)
        }
    }

    /// 是否已完成首次启动引导
    @Published var hasCompletedOnboarding: Bool {
        didSet {
            guard !isEphemeralDemoMode else { return }
            UserDefaults.standard.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding)
        }
    }

    var sanitizedAttachmentFolderName: String {
        Self.sanitizeFolderName(attachmentFolderName)
    }

    var newNoteDirectoryName: String {
        let name = URL(fileURLWithPath: newNoteDirectoryPath).lastPathComponent
        return name.isEmpty ? "ObsidianNotes" : name
    }

    var displayNewNoteDirectoryPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if newNoteDirectoryPath.hasPrefix(home) {
            return "~" + newNoteDirectoryPath.dropFirst(home.count)
        }
        return newNoteDirectoryPath
    }

    var onHotkeyChanged: ((HotkeyConfig) -> Void)?
    var onLanguageChanged: ((AppLanguage) -> Void)?

    private enum Keys {
        static let notes = "ObsidianNotes.pinnedNotes.v1"
        static let lastSelectedNoteID = "ObsidianNotes.lastSelectedNoteID.v1"
        static let lastSelectedNotePath = "ObsidianNotes.lastSelectedNotePath.v1"
        static let defaultAlwaysOnTop = "ObsidianNotes.defaultAlwaysOnTop.v1"
        static let appearance = "ObsidianNotes.appearance.v1"
        static let language = L10n.languageDefaultsKey
        static let fontScale = "ObsidianNotes.fontScale.v1"
        static let hotkeyConfig = "ObsidianNotes.hotkeyConfig.v1"
        static let lastFolder = "ObsidianNotes.lastFolder.v1"
        static let newNoteDirectory = "ObsidianNotes.newNoteDirectory.v1"
        static let attachmentFolderName = "ObsidianNotes.attachmentFolderName.v1"
        static let hideCompletedTasks = "ObsidianNotes.hideCompletedTasks.v1"
        static let hasCompletedOnboarding = "ObsidianNotes.hasCompletedOnboarding.v1"
    }

    private static var defaultFallbackDirectoryPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/ObsidianNotes", isDirectory: true).path
    }

    /// 探测本机是否存在 Obsidian iCloud 文档根目录（仅用于引导/选择面板的默认起始位置，不含任何硬编码个人路径）
    static func suggestedPickerStartDirectory() -> URL {
        let fm = FileManager.default
        let iCloudObsidian = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/iCloud~md~obsidian/Documents", isDirectory: true)
        if fm.fileExists(atPath: iCloudObsidian.path) {
            return iCloudObsidian
        }
        return fm.homeDirectoryForCurrentUser.appendingPathComponent("Documents", isDirectory: true)
    }

    static func sanitizeFolderName(_ raw: String) -> String {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
        return trimmed.isEmpty ? "Attachments" : trimmed
    }

    private init() {
        if UserDefaults.standard.object(forKey: Keys.defaultAlwaysOnTop) == nil {
            self.defaultAlwaysOnTop = true
        } else {
            self.defaultAlwaysOnTop = UserDefaults.standard.bool(forKey: Keys.defaultAlwaysOnTop)
        }

        if let raw = UserDefaults.standard.string(forKey: Keys.appearance),
           let parsed = AppAppearance(rawValue: raw) {
            self.appearance = parsed
        } else {
            self.appearance = .system
        }

        if let rawLang = UserDefaults.standard.string(forKey: Keys.language),
           let parsedLang = AppLanguage(rawValue: rawLang) {
            self.language = parsedLang
        } else {
            self.language = .system
        }

        let savedScale = UserDefaults.standard.integer(forKey: Keys.fontScale)
        self.fontScale = AppFontScale(rawValue: savedScale) ?? .scale100

        self.hideCompletedTasks = UserDefaults.standard.bool(forKey: Keys.hideCompletedTasks)

        if let data = UserDefaults.standard.data(forKey: Keys.hotkeyConfig),
           let decoded = try? JSONDecoder().decode(HotkeyConfig.self, from: data) {
            self.hotkeyConfig = decoded
        } else {
            self.hotkeyConfig = .defaultConfig
        }

        let savedDir = UserDefaults.standard.string(forKey: Keys.newNoteDirectory)
        let resolvedDir: String
        if let savedDir, !savedDir.isEmpty {
            resolvedDir = savedDir
        } else {
            resolvedDir = Self.defaultFallbackDirectoryPath
        }
        self.newNoteDirectoryPath = resolvedDir

        if let savedAttach = UserDefaults.standard.string(forKey: Keys.attachmentFolderName), !savedAttach.isEmpty {
            self.attachmentFolderName = Self.sanitizeFolderName(savedAttach)
        } else {
            // 兼容旧配置目录里已存在的 Z_Attachments，否则全新用户默认 Attachments
            let legacyDir = URL(fileURLWithPath: resolvedDir).appendingPathComponent("Z_Attachments")
            if FileManager.default.fileExists(atPath: legacyDir.path) {
                self.attachmentFolderName = "Z_Attachments"
            } else {
                self.attachmentFolderName = "Attachments"
            }
        }

        var loadedNotes: [PinnedNote] = []
        if let data = UserDefaults.standard.data(forKey: Keys.notes),
           let decoded = try? JSONDecoder().decode([PinnedNote].self, from: data) {
            loadedNotes = decoded
        }
        self.notes = loadedNotes

        if let str = UserDefaults.standard.string(forKey: Keys.lastSelectedNoteID),
           let uuid = UUID(uuidString: str) {
            self.lastSelectedNoteID = uuid
        }
        self.lastSelectedNotePath = UserDefaults.standard.string(forKey: Keys.lastSelectedNotePath)

        if CommandLine.arguments.contains("--onboarding") {
            self.hasCompletedOnboarding = false
        } else if UserDefaults.standard.object(forKey: Keys.hasCompletedOnboarding) != nil {
            self.hasCompletedOnboarding = UserDefaults.standard.bool(forKey: Keys.hasCompletedOnboarding)
        } else {
            // 已有笔记或已配置目录的老用户免打扰；全新安装用户自动展示首次启动引导
            self.hasCompletedOnboarding = !loadedNotes.isEmpty || (savedDir != nil && !(savedDir?.isEmpty ?? true))
        }
    }

    func applyAppearance() {
        switch appearance {
        case .system:
            NSApp.appearance = nil
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    @discardableResult
    func addFiles(urls: [URL]) -> [PinnedNote] {
        var addedOrExisting: [PinnedNote] = []
        for url in urls {
            let standardized = url.standardizedFileURL
            guard standardized.pathExtension.lowercased() == "md" || standardized.pathExtension.lowercased() == "markdown" else {
                continue
            }
            if let existing = notes.first(where: { $0.fileURL.standardizedFileURL.path == standardized.path }) {
                addedOrExisting.append(existing)
                continue
            }
            let bookmark = try? standardized.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            let note = PinnedNote(url: standardized, bookmarkData: bookmark)
            notes.append(note)
            addedOrExisting.append(note)
            UserDefaults.standard.set(standardized.deletingLastPathComponent().path, forKey: Keys.lastFolder)
        }
        return addedOrExisting
    }

    func remove(_ note: PinnedNote) {
        notes.removeAll { $0.id == note.id }
        if lastSelectedNoteID == note.id {
            lastSelectedNoteID = notes.first?.id
        }
    }

    /// 笔记文件重命名后，同步更新已固定列表路径/书签与上次打开记录
    @discardableResult
    func updateNotePath(from oldURL: URL, to newURL: URL) -> PinnedNote {
        let oldPath = oldURL.standardizedFileURL.path
        let newStd = newURL.standardizedFileURL
        let newBookmark = try? newStd.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)

        if lastSelectedNotePath == oldPath {
            lastSelectedNotePath = newStd.path
        }

        if let idx = notes.firstIndex(where: { $0.fileURL.standardizedFileURL.path == oldPath }) {
            var updated = notes[idx]
            updated.path = newStd.path
            updated.bookmarkData = newBookmark
            notes[idx] = updated
            return updated
        }

        return PinnedNote(url: newStd, bookmarkData: newBookmark, isPinnedTop: false)
    }

    func togglePinTop(_ note: PinnedNote) {
        guard let idx = notes.firstIndex(where: { $0.id == note.id }) else { return }
        var updated = notes[idx]
        updated.isPinnedTop = !updated.pinnedToTop
        notes[idx] = updated
    }

    func move(from source: IndexSet, to destination: Int) {
        var copy = notes
        copy.move(fromOffsets: source, toOffset: destination)
        notes = copy
    }

    func moveUp(_ note: PinnedNote) {
        guard let idx = notes.firstIndex(of: note), idx > 0 else { return }
        let targetPinned = note.pinnedToTop
        for prev in stride(from: idx - 1, through: 0, by: -1) {
            if notes[prev].pinnedToTop == targetPinned {
                notes.swapAt(idx, prev)
                return
            }
        }
    }

    func moveDown(_ note: PinnedNote) {
        guard let idx = notes.firstIndex(of: note), idx < notes.count - 1 else { return }
        let targetPinned = note.pinnedToTop
        for next in (idx + 1)..<notes.count {
            if notes[next].pinnedToTop == targetPinned {
                notes.swapAt(idx, next)
                return
            }
        }
    }

    /// 弹出文件选择面板，允许多选 Obsidian 的 .md 笔记文件
    func pickMarkdownFiles(completion: @escaping ([PinnedNote]) -> Void) {
        let panel = NSOpenPanel()
        panel.title = L10n.t("选择要固定的 Obsidian 笔记", "Select Obsidian Notes to Pin")
        panel.message = L10n.t("可一次多选多个 Markdown (.md) 任务或笔记文件", "You can select one or more Markdown (.md) files")
        panel.prompt = L10n.t("固定到笔记", "Pin Notes")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if let mdType = UTType(filenameExtension: "md") {
            panel.allowedContentTypes = [mdType, .plainText]
        }
        if let lastFolder = UserDefaults.standard.string(forKey: Keys.lastFolder),
           FileManager.default.fileExists(atPath: lastFolder) {
            panel.directoryURL = URL(fileURLWithPath: lastFolder)
        } else if FileManager.default.fileExists(atPath: newNoteDirectoryPath) {
            panel.directoryURL = URL(fileURLWithPath: newNoteDirectoryPath)
        } else {
            panel.directoryURL = Self.suggestedPickerStartDirectory()
        }

        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard response == .OK, let self else { return }
            let added = self.addFiles(urls: panel.urls)
            completion(added)
        }
    }

    /// 一键在默认保存目录中创建今天日期命名的 .md 文件（如 2026-12-24.md），并自动固定打开
    @discardableResult
    func createTodayDatedNote() -> PinnedNote? {
        let dirURL = URL(fileURLWithPath: newNoteDirectoryPath, isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: dirURL.path) {
            try? fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let baseName = formatter.string(from: Date())

        var targetURL = dirURL.appendingPathComponent("\(baseName).md")
        var suffix = 2
        while fm.fileExists(atPath: targetURL.path) {
            targetURL = dirURL.appendingPathComponent("\(baseName) \(suffix).md")
            suffix += 1
        }

        let initialContent = "- [ ] \n"
        do {
            try initialContent.write(to: targetURL, atomically: true, encoding: .utf8)
            let added = addFiles(urls: [targetURL])
            return added.first
        } catch {
            return nil
        }
    }

    /// 让用户自定义“新建日期笔记”保存目录
    func pickNewNoteDirectory(completion: ((String) -> Void)? = nil) {
        let panel = NSOpenPanel()
        panel.title = L10n.t("选择新建笔记的默认保存目录", "Choose Default Folder for Daily Notes")
        panel.message = L10n.t("⌘N 新建今日笔记会保存到这里，任务日历也会自动扫描该目录", "Daily notes (⌘N) are saved here and scanned by the task calendar")
        panel.prompt = L10n.t("设为默认目录", "Use Folder")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if FileManager.default.fileExists(atPath: newNoteDirectoryPath) {
            panel.directoryURL = URL(fileURLWithPath: newNoteDirectoryPath)
        } else {
            panel.directoryURL = Self.suggestedPickerStartDirectory()
        }

        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            self.newNoteDirectoryPath = url.path
            completion?(url.path)
        }
    }

    /// 弹出保存面板新建一个自定义名称的 .md 笔记并直接固定
    func createNewMarkdownFile(completion: @escaping (PinnedNote?) -> Void) {
        if let created = createTodayDatedNote() {
            completion(created)
            return
        }
        let panel = NSSavePanel()
        panel.title = L10n.t("新建 Obsidian 笔记", "New Obsidian Note")
        panel.prompt = L10n.t("创建并固定", "Create & Pin")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        panel.nameFieldStringValue = "\(formatter.string(from: Date())).md"
        if let mdType = UTType(filenameExtension: "md") {
            panel.allowedContentTypes = [mdType]
        }
        panel.directoryURL = URL(fileURLWithPath: newNoteDirectoryPath)

        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url, let self else {
                completion(nil)
                return
            }
            let initialContent = "- [ ] \n"
            do {
                try initialContent.write(to: url, atomically: true, encoding: .utf8)
                let added = self.addFiles(urls: [url])
                completion(added.first)
            } catch {
                completion(nil)
            }
        }
    }

    /// 扫描用户选择的默认文件夹下全部 `.md` / `.markdown` 笔记（按最近修改时间倒序，跳过隐藏目录）
    func scanDirectoryNotes(excludingPaths: Set<String> = []) -> [FolderNoteItem] {
        let rootURL = URL(fileURLWithPath: newNoteDirectoryPath, isDirectory: true).standardizedFileURL
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootURL.path) else { return [] }

        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey, .isHiddenKey]
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        let rootPathPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        var items: [FolderNoteItem] = []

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

            let stdURL = fileURL.standardizedFileURL
            if excludingPaths.contains(stdURL.path) { continue }

            let title = stdURL.deletingPathExtension().lastPathComponent
            let modDate = values?.contentModificationDate ?? .distantPast
            let byteSize = values?.fileSize ?? 0

            let parentPath = stdURL.deletingLastPathComponent().path
            let relFolder: String
            if parentPath == rootURL.path {
                relFolder = rootURL.lastPathComponent
            } else if parentPath.hasPrefix(rootPathPrefix) {
                relFolder = String(parentPath.dropFirst(rootPathPrefix.count))
            } else {
                relFolder = stdURL.deletingLastPathComponent().lastPathComponent
            }

            items.append(
                FolderNoteItem(
                    url: stdURL,
                    title: title.isEmpty ? stdURL.lastPathComponent : title,
                    folderLabel: relFolder,
                    modifiedAt: modDate,
                    byteSize: byteSize
                )
            )
        }

        return items.sorted { $0.modifiedAt > $1.modifiedAt }
    }

    /// 仅在调试截屏时生效：用干净的演示目录替换内存中的笔记列表与默认目录，绝不写入 UserDefaults
    func enableDemoVault(directory: URL, forceOnboarding: Bool = false) {
        isEphemeralDemoMode = true
        newNoteDirectoryPath = directory.standardizedFileURL.path
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let mdFiles = files
            .filter { $0.pathExtension.lowercased() == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var pinned: [PinnedNote] = []
        for (idx, url) in mdFiles.prefix(3).enumerated() {
            pinned.append(PinnedNote(url: url, isPinnedTop: idx == 0))
        }
        notes = pinned
        lastSelectedNoteID = pinned.first?.id
        lastSelectedNotePath = pinned.first?.fileURL.standardizedFileURL.path
        hideCompletedTasks = false
        fontScale = .scale100
        if forceOnboarding {
            hasCompletedOnboarding = false
        }
    }

    private func saveNotes() {
        guard !isEphemeralDemoMode else { return }
        if let data = try? JSONEncoder().encode(notes) {
            UserDefaults.standard.set(data, forKey: Keys.notes)
        }
    }
}

struct FolderNoteItem: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let title: String
    let folderLabel: String
    let modifiedAt: Date
    let byteSize: Int

    var relativeTime: String {
        guard modifiedAt != .distantPast else { return L10n.t("刚刚", "Just now") }
        let cal = Calendar.current
        if cal.isDateInToday(modifiedAt) {
            let fmt = DateFormatter()
            fmt.dateFormat = "HH:mm"
            let timeStr = fmt.string(from: modifiedAt)
            return L10n.t("今天 \(timeStr)", "Today \(timeStr)")
        } else if cal.isDateInYesterday(modifiedAt) {
            return L10n.t("昨天", "Yesterday")
        } else {
            let fmt = DateFormatter()
            fmt.dateFormat = "MM-dd"
            return fmt.string(from: modifiedAt)
        }
    }

    var sizeHint: String {
        if byteSize < 1024 {
            return "\(byteSize) B"
        }
        let kb = Double(byteSize) / 1024.0
        return String(format: "%.1f KB", kb)
    }
}
