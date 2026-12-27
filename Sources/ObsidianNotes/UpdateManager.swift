import AppKit
import Foundation

struct AppReleaseInfo: Equatable, Sendable {
    let version: String          // 如 "0.7.0"
    let tagName: String          // 如 "v0.7.0"
    let title: String            // Release 标题
    let rawNotes: String         // 原始 Markdown 更新说明
    let htmlURL: URL             // GitHub Release 页面链接
    let dmgDownloadURL: URL?     // Universal .dmg 直链
    let dmgFileName: String?
    let dmgFileSize: Int64
    let publishedAt: Date?

    /// 提取适合当前界面语言的完整更新内容（中文界面优先提取完整中文说明，保留 Markdown 结构）
    var localizedNotes: String {
        Self.extractLocalizedNotes(from: rawNotes, preferChinese: L10n.isChinese)
    }

    var formattedPublishedDate: String? {
        guard let publishedAt else { return nil }
        let fmt = DateFormatter()
        if L10n.isChinese {
            fmt.dateFormat = "yyyy年M月d日"
        } else {
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "MMM d, yyyy"
        }
        return fmt.string(from: publishedAt)
    }

    var formattedFileSize: String? {
        guard dmgFileSize > 0 else { return nil }
        let mb = Double(dmgFileSize) / (1024.0 * 1024.0)
        return String(format: "%.1f MB", mb)
    }

    /// 语义化版本严格数值比较（返回 lhs > rhs）
    static func isNewerVersion(_ candidate: String, than current: String) -> Bool {
        let lhs = parseSemver(candidate)
        let rhs = parseSemver(current)
        let count = max(lhs.count, rhs.count)
        for i in 0..<count {
            let a = i < lhs.count ? lhs[i] : 0
            let b = i < rhs.count ? rhs[i] : 0
            if a != b { return a > b }
        }
        return false
    }

    static func cleanVersionString(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("v") {
            s = String(s.dropFirst())
        }
        // 去掉 -beta.1 / +build 等预发布后缀用于基础比较
        if let dash = s.firstIndex(of: "-") {
            s = String(s[..<dash])
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseSemver(_ raw: String) -> [Int] {
        cleanVersionString(raw)
            .split(separator: ".")
            .map { Int($0.filter(\.isNumber)) ?? 0 }
    }

    /// 若 Release Notes 同时包含中英文分节，按界面语言智能提取对应语言的完整内容
    static func extractLocalizedNotes(from raw: String, preferChinese: Bool) -> String {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return "" }

        let lines = normalized.components(separatedBy: "\n")
        let enHeaderPattern = #"^\s*#{1,3}\s*(?:english|what'?s\s+(?:new|changed)\s*\(?en\)?|changelog\s*\(?en\)?|release\s+notes\s*\(?en\)?)\s*$"#
        let zhHeaderPattern = #"^\s*#{1,3}\s*(?:中文|简体中文|更新内容|更新日志|新版特性)\s*$"#

        var enIdx: Int?
        var zhIdx: Int?
        for (idx, line) in lines.enumerated() {
            if enIdx == nil, line.range(of: enHeaderPattern, options: [.regularExpression, .caseInsensitive]) != nil {
                enIdx = idx
            }
            if zhIdx == nil, line.range(of: zhHeaderPattern, options: [.regularExpression, .caseInsensitive]) != nil {
                zhIdx = idx
            }
        }

        if preferChinese {
            if let e = enIdx {
                // 英文段在后半部分：截取其前面的中文完整内容
                if e > 0 {
                    var end = e
                    while end > 0 {
                        let prev = lines[end - 1].trimmingCharacters(in: .whitespaces)
                        if prev.isEmpty || prev == "---" || prev == "***" {
                            end -= 1
                        } else {
                            break
                        }
                    }
                    let zhPart = lines[0..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if containsChinese(zhPart) {
                        return zhPart
                    }
                }
                // 若中文段写在英文段之后
                if let z = zhIdx, z > e {
                    return lines[z..<lines.count].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return normalized
        } else {
            if let e = enIdx {
                let end = (zhIdx != nil && zhIdx! > e) ? zhIdx! : lines.count
                let enPart = lines[e..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !enPart.isEmpty {
                    return enPart
                }
            }
            return normalized
        }
    }

    private static func containsChinese(_ text: String) -> Bool {
        text.range(of: #"[\u{4E00}-\u{9FFF}]"#, options: .regularExpression) != nil
    }
}

enum AppUpdatePhase: Equatable {
    case idle
    case checking
    case upToDate
    case available(AppReleaseInfo)
    case downloading(AppReleaseInfo, progress: Double, receivedBytes: Int64, totalBytes: Int64)
    case installing(AppReleaseInfo, statusText: String)
    case failed(String)

    var release: AppReleaseInfo? {
        switch self {
        case .available(let info),
             .downloading(let info, _, _, _),
             .installing(let info, _):
            return info
        default:
            return nil
        }
    }
}

/// URLSession 下载进度与完成回调代理（Swift 6 Sendable 桥接）
private final class UpdateDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    var onProgress: (@Sendable (Int64, Int64) -> Void)?
    var onFinished: (@Sendable (URL) -> Void)?
    var onFailed: (@Sendable (Error) -> Void)?

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // 必须在回调返回前将临时文件移到稳定路径，否则系统会立刻清理 location
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ObsidianNotesUpdate", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let dest = tmpDir.appendingPathComponent("ObsidianNotes-\(UUID().uuidString).dmg")
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: location, to: dest)
            onFinished?(dest)
        } catch {
            onFailed?(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            onFailed?(error)
        }
    }
}

/// 原生 GitHub Releases 自动更新管理器（零第三方依赖）
@MainActor
final class UpdateManager: ObservableObject {
    static let shared = UpdateManager()

    nonisolated static let repoOwner = "yizhimuzhuozi"
    nonisolated static let repoName = "ObsidianNotes"
    nonisolated static var latestReleaseAPIURL: URL {
        URL(string: "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases/latest")!
    }
    nonisolated static var releasesPageURL: URL {
        URL(string: "https://github.com/\(repoOwner)/\(repoName)/releases")!
    }

    @Published private(set) var phase: AppUpdatePhase = .idle
    @Published private(set) var availableRelease: AppReleaseInfo? = nil
    @Published var autoCheckEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoCheckEnabled, forKey: Keys.autoCheckEnabled)
            if autoCheckEnabled {
                schedulePeriodicChecks()
            } else {
                periodicTimer?.invalidate()
                periodicTimer = nil
            }
        }
    }

    /// 发现需要提醒的新版本时回调给主窗口弹出更新卡片
    var onPromptUpdateUI: (() -> Void)?

    private enum Keys {
        static let autoCheckEnabled = "ObsidianNotes.autoCheckUpdates.v1"
        static let skippedVersion = "ObsidianNotes.skippedUpdateVersion.v1"
        static let lastCheckTimestamp = "ObsidianNotes.lastUpdateCheckAt.v1"
    }

    private var periodicTimer: Timer?
    private var activeDownloadSession: URLSession?
    private var activeDownloadTask: URLSessionDownloadTask?
    private var dismissedVersionThisLaunch: String?

    var currentVersion: String {
        if let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           !ver.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return AppReleaseInfo.cleanVersionString(ver)
        }
        return "0.6.8"
    }

    var skippedVersion: String? {
        get { UserDefaults.standard.string(forKey: Keys.skippedVersion) }
        set {
            if let newValue, !newValue.isEmpty {
                UserDefaults.standard.set(newValue, forKey: Keys.skippedVersion)
            } else {
                UserDefaults.standard.removeObject(forKey: Keys.skippedVersion)
            }
        }
    }

    private init() {
        if UserDefaults.standard.object(forKey: Keys.autoCheckEnabled) == nil {
            self.autoCheckEnabled = true
        } else {
            self.autoCheckEnabled = UserDefaults.standard.bool(forKey: Keys.autoCheckEnabled)
        }
    }

    /// 启动后台自动检查计划（延迟 4 秒执行首次静默检查，随后每 24 小时检查一次）
    func startBackgroundChecks() {
        // 调试快照模式下不发起外网请求
        if CommandLine.arguments.contains("--snapshot") {
            return
        }
        if CommandLine.arguments.contains("--debug-update") {
            loadDemoUpdateForPreview()
            return
        }
        guard autoCheckEnabled else { return }

        schedulePeriodicChecks()

        let lastTs = UserDefaults.standard.double(forKey: Keys.lastCheckTimestamp)
        let elapsed = Date().timeIntervalSince1970 - lastTs
        let delay: TimeInterval = (lastTs == 0 || elapsed >= 6 * 3600) ? 4.0 : max(30.0, 24 * 3600 - elapsed)

        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.autoCheckEnabled else { return }
            self.checkForUpdates(userInitiated: false)
        }
    }

    private func schedulePeriodicChecks() {
        periodicTimer?.invalidate()
        periodicTimer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.autoCheckEnabled else { return }
                self.checkForUpdates(userInitiated: false)
            }
        }
    }

    /// 检查 GitHub 最新版本；`userInitiated == true` 时无论是否已跳过都会给出清晰结果反馈
    func checkForUpdates(userInitiated: Bool) {
        switch phase {
        case .downloading, .installing:
            if userInitiated {
                onPromptUpdateUI?()
            }
            return
        case .checking:
            if userInitiated {
                onPromptUpdateUI?()
            }
            return
        default:
            break
        }

        if userInitiated {
            phase = .checking
            onPromptUpdateUI?()
        }

        Task {
            do {
                let release = try await Self.fetchLatestRelease()
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Keys.lastCheckTimestamp)

                if AppReleaseInfo.isNewerVersion(release.version, than: currentVersion) {
                    self.availableRelease = release
                    self.phase = .available(release)

                    let isSkipped = (self.skippedVersion == release.version)
                    let isDismissedNow = (self.dismissedVersionThisLaunch == release.version)
                    if userInitiated || (!isSkipped && !isDismissedNow) {
                        self.onPromptUpdateUI?()
                    }
                } else {
                    self.availableRelease = nil
                    if userInitiated {
                        self.phase = .upToDate
                    } else {
                        self.phase = .idle
                    }
                }
            } catch {
                if userInitiated {
                    self.phase = .failed(L10n.t(
                        "无法连接 GitHub 检查更新，请检查网络或代理设置后重试。",
                        "Could not reach GitHub to check for updates. Please check your network and try again."
                    ))
                }
            }
        }
    }

    /// 稍后提醒：本次运行期间不再自动弹出，但菜单栏与 ⌘K 仍保留更新入口
    func remindLater() {
        if let ver = availableRelease?.version {
            dismissedVersionThisLaunch = ver
        }
        cancelDownloadIfNeeded()
        if let info = availableRelease {
            phase = .available(info)
        }
    }

    /// 跳过此版本：记录到本地，直到发布更新的版本才再次自动弹窗
    func skipCurrentAvailableVersion() {
        if let ver = availableRelease?.version {
            skippedVersion = ver
            dismissedVersionThisLaunch = ver
        }
        cancelDownloadIfNeeded()
    }

    func openReleasePage() {
        let url = availableRelease?.htmlURL ?? Self.releasesPageURL
        NSWorkspace.shared.open(url)
    }

    /// 开始一键下载最新版 DMG，下载完成后自动挂载、去隔离属性、替换应用并重启
    func startDownloadAndInstall() {
        guard let release = availableRelease ?? phase.release else { return }
        guard let dmgURL = release.dmgDownloadURL else {
            NSWorkspace.shared.open(release.htmlURL)
            return
        }

        cancelDownloadIfNeeded()
        phase = .downloading(release, progress: 0, receivedBytes: 0, totalBytes: release.dmgFileSize)

        let delegate = UpdateDownloadDelegate()
        delegate.onProgress = { [weak self] written, expected in
            Task { @MainActor in
                guard let self else { return }
                let total = expected > 0 ? expected : release.dmgFileSize
                let progress = total > 0 ? min(1.0, max(0.0, Double(written) / Double(total))) : 0.0
                self.phase = .downloading(release, progress: progress, receivedBytes: written, totalBytes: total)
            }
        }
        delegate.onFinished = { [weak self] localDMGURL in
            Task { @MainActor in
                guard let self else { return }
                self.activeDownloadTask = nil
                self.activeDownloadSession?.invalidateAndCancel()
                self.activeDownloadSession = nil
                self.installDownloadedDMG(at: localDMGURL, release: release)
            }
        }
        delegate.onFailed = { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                let nsErr = error as NSError
                if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                    return
                }
                self.activeDownloadTask = nil
                self.activeDownloadSession?.invalidateAndCancel()
                self.activeDownloadSession = nil
                self.phase = .failed(L10n.t(
                    "下载更新包失败，请检查网络后重试，或点击下方「查看 GitHub」手动下载。",
                    "Failed to download the update package. Try again or download manually on GitHub."
                ))
            }
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let task = session.downloadTask(with: dmgURL)
        activeDownloadSession = session
        activeDownloadTask = task
        task.resume()
    }

    func cancelDownloadIfNeeded() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        activeDownloadSession?.invalidateAndCancel()
        activeDownloadSession = nil
        if let info = availableRelease {
            phase = .available(info)
        } else {
            phase = .idle
        }
    }

    private func installDownloadedDMG(at dmgURL: URL, release: AppReleaseInfo) {
        phase = .installing(release, statusText: L10n.t("正在校验并解压新版应用…", "Verifying and extracting update…"))

        let currentBundleURL = Bundle.main.bundleURL.standardizedFileURL
        let currentPID = ProcessInfo.processInfo.processIdentifier

        Task.detached(priority: .userInitiated) {
            let result = Self.prepareStagedApp(fromDMG: dmgURL, currentBundleURL: currentBundleURL)
            await MainActor.run {
                switch result {
                case .readyToRelaunch(let targetAppURL, let stagedAppURL):
                    self.phase = .installing(release, statusText: L10n.t("即将自动重启并完成更新…", "Restarting to finish update…"))
                    self.launchRelaunchScript(pid: currentPID, stagedAppURL: stagedAppURL, targetAppURL: targetAppURL)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        NSApp.terminate(nil)
                    }
                case .fallbackOpenDMG(let openedDMG):
                    NSWorkspace.shared.open(openedDMG)
                    self.phase = .available(release)
                case .failure(let message):
                    self.phase = .failed(message)
                }
            }
        }
    }

    private enum InstallPrepareResult: Sendable {
        case readyToRelaunch(targetAppURL: URL, stagedAppURL: URL)
        case fallbackOpenDMG(URL)
        case failure(String)
    }

    private nonisolated static func prepareStagedApp(fromDMG dmgURL: URL, currentBundleURL: URL) -> InstallPrepareResult {
        let fm = FileManager.default

        // 确定要替换的目标 .app 路径（优先当前运行包，其次 /Applications/ObsidianNotes.app）
        let targetAppURL: URL
        if currentBundleURL.pathExtension.lowercased() == "app" {
            targetAppURL = currentBundleURL
        } else {
            targetAppURL = URL(fileURLWithPath: "/Applications/ObsidianNotes.app")
        }

        let targetParent = targetAppURL.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: targetParent.path) else {
            // 无目录写入权限，自动降级为打开 DMG 供用户手动拖拽
            return .fallbackOpenDMG(dmgURL)
        }

        let mountPoint = fm.temporaryDirectory
            .appendingPathComponent("ObsidianNotesMount-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: mountPoint, withIntermediateDirectories: true)

        let attachOK = runSyncProcess(
            "/usr/bin/hdiutil",
            arguments: ["attach", dmgURL.path, "-nobrowse", "-readonly", "-quiet", "-mountpoint", mountPoint.path]
        )
        guard attachOK else {
            try? fm.removeItem(at: mountPoint)
            return .fallbackOpenDMG(dmgURL)
        }

        defer {
            _ = runSyncProcess("/usr/bin/hdiutil", arguments: ["detach", mountPoint.path, "-quiet", "-force"])
            try? fm.removeItem(at: mountPoint)
        }

        // 在挂载镜像中查找 ObsidianNotes.app
        let sourceAppURL: URL
        let directCandidate = mountPoint.appendingPathComponent("ObsidianNotes.app")
        if fm.fileExists(atPath: directCandidate.path) {
            sourceAppURL = directCandidate
        } else if let found = (try? fm.contentsOfDirectory(at: mountPoint, includingPropertiesForKeys: nil))?
            .first(where: { $0.pathExtension.lowercased() == "app" }) {
            sourceAppURL = found
        } else {
            return .failure("安装包内未找到有效的 ObsidianNotes.app，请尝试前往 GitHub 手动下载。")
        }

        let execURL = sourceAppURL.appendingPathComponent("Contents/MacOS/ObsidianNotes")
        guard fm.fileExists(atPath: execURL.path) else {
            return .failure("更新包校验失败，请前往 GitHub 手动下载。")
        }

        // 先完整拷贝到目标目录同级的隐藏暂存路径，确保替换阶段同卷原子移动、绝不损坏旧版
        let stagedAppURL = targetParent.appendingPathComponent(".ObsidianNotes.update-\(UUID().uuidString).app")
        try? fm.removeItem(at: stagedAppURL)

        let copyOK = runSyncProcess("/usr/bin/ditto", arguments: [sourceAppURL.path, stagedAppURL.path])
        guard copyOK else {
            try? fm.removeItem(at: stagedAppURL)
            return .fallbackOpenDMG(dmgURL)
        }

        // 提前清除新包的 macOS 隔离属性，避免个人开源 ad-hoc 签名重启后被 Gatekeeper 拦截
        _ = runSyncProcess("/usr/bin/xattr", arguments: ["-cr", stagedAppURL.path])
        try? fm.removeItem(at: dmgURL)

        return .readyToRelaunch(targetAppURL: targetAppURL, stagedAppURL: stagedAppURL)
    }

    private func launchRelaunchScript(pid: Int32, stagedAppURL: URL, targetAppURL: URL) {
        // 所有路径通过位置参数传入，彻底避免路径含空格或特殊字符引发的 shell 异常
        let script = """
        PID="$1"
        STAGED="$2"
        TARGET="$3"
        i=0
        while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 60 ]; do
            sleep 0.1
            i=$((i + 1))
        done
        rm -rf "$TARGET"
        mv "$STAGED" "$TARGET"
        /usr/bin/xattr -cr "$TARGET" 2>/dev/null || true
        open -n "$TARGET"
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "_", "\(pid)", stagedAppURL.path, targetAppURL.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    private nonisolated static func runSyncProcess(_ executablePath: String, arguments: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executablePath)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }

    private nonisolated static func fetchLatestRelease() async throws -> AppReleaseInfo {
        var req = URLRequest(url: latestReleaseAPIURL)
        req.timeoutInterval = 12
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("ObsidianNotes-macOS", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NSError(domain: "UpdateManager", code: -1)
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tagName = json["tag_name"] as? String else {
            throw NSError(domain: "UpdateManager", code: -2)
        }

        let cleanVersion = AppReleaseInfo.cleanVersionString(tagName)
        let title = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = (json["body"] as? String) ?? ""
        let htmlURLStr = (json["html_url"] as? String) ?? releasesPageURL.absoluteString
        let htmlURL = URL(string: htmlURLStr) ?? releasesPageURL

        var publishedAt: Date?
        if let pubStr = json["published_at"] as? String {
            let iso = ISO8601DateFormatter()
            publishedAt = iso.date(from: pubStr)
        }

        var dmgURL: URL?
        var dmgName: String?
        var dmgSize: Int64 = 0
        if let assets = json["assets"] as? [[String: Any]] {
            // 优先匹配 Universal DMG，其次任意 .dmg
            let dmgAssets = assets.filter { (($0["name"] as? String) ?? "").lowercased().hasSuffix(".dmg") }
            let preferred = dmgAssets.first {
                let n = (($0["name"] as? String) ?? "").lowercased()
                return n.contains("universal") || n.contains("macos")
            } ?? dmgAssets.first

            if let asset = preferred,
               let urlStr = asset["browser_download_url"] as? String,
               let url = URL(string: urlStr) {
                dmgURL = url
                dmgName = asset["name"] as? String
                if let sz = asset["size"] as? NSNumber {
                    dmgSize = sz.int64Value
                }
            }
        }

        return AppReleaseInfo(
            version: cleanVersion,
            tagName: tagName,
            title: (title?.isEmpty == false ? title! : tagName),
            rawNotes: body,
            htmlURL: htmlURL,
            dmgDownloadURL: dmgURL,
            dmgFileName: dmgName,
            dmgFileSize: dmgSize,
            publishedAt: publishedAt
        )
    }

    /// 调试预览专用（仅 `--debug-update` 启动参数触发，不影响正常用户）
    func loadDemoUpdateForPreview() {
        let demo = AppReleaseInfo(
            version: "0.7.0",
            tagName: "v0.7.0",
            title: "v0.7.0 新版更新",
            rawNotes: """
            ### 新增功能
            - 支持 Obsidian 原生双链 `[[笔记名]]` 渲染、编辑与智能分流打开（已加入笔记在新窗口打开，未加入笔记直接跳 Obsidian）
            - 原生支持 Markdown GFM 表格无损渲染、编辑与保存，完整保留列对齐
            - 新增内置自动更新提醒与一键更新安装

            ### 问题修复与体验优化
            - 修复空 YAML Frontmatter 与带空格本地图片路径解析问题
            - 修复呼出浮窗光标跳至文末、折叠标题回车盲打及 `⌘P` 列表悬停卡顿
            - 优化深色模式日历配色与中英文双语细节
            """,
            htmlURL: Self.releasesPageURL,
            dmgDownloadURL: URL(string: "https://github.com/yizhimuzhuozi/ObsidianNotes/releases/download/v0.7.0/ObsidianNotes-v0.7.0-macOS-Universal.dmg"),
            dmgFileName: "ObsidianNotes-v0.7.0-macOS-Universal.dmg",
            dmgFileSize: 12_400_000,
            publishedAt: Date()
        )
        availableRelease = demo
        phase = .available(demo)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.onPromptUpdateUI?()
        }
    }
}
