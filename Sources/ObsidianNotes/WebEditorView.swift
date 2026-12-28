import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

@MainActor
final class WebEditorController: ObservableObject {
    @Published var selectionState = EditorSelectionState()
    @Published var isReady = false
    @Published var wordCount: Int = 0
    @Published var charCount: Int = 0

    fileprivate weak var webView: WKWebView?
    var currentWebView: WKWebView? { webView }
    private var pendingMarkdown: (String, String?)?
    private var lastLoadedContent: (String, String?)?
    private var pendingFontScale: Double?
    private var lastFontScale: Double = 1.0
    private var pendingHideCompleted: Bool?
    private var lastHideCompleted: Bool = false

    /// 当前正在编辑笔记所在的基准目录（用于解析 Obsidian 相对路径图片）
    var baseDirectoryProvider: (() -> URL?)?

    var onContentChanged: ((String) -> Void)?
    var onOpenLink: ((URL) -> Void)?
    var onOpenWikiLink: ((String, Bool) -> Void)?
    var onToggleCommandPalette: (() -> Void)?
    var onQuickLookImage: ((String) -> Void)?
    var onCopyText: ((String) -> Void)?
    var onPasteImageBase64: ((String, String) -> Void)?
    var onFetchLinkMetadata: ((String) -> Void)?

    func loadMarkdown(_ markdown: String, title: String? = nil) {
        lastLoadedContent = (markdown, title)
        if !isReady || webView == nil {
            pendingMarkdown = (markdown, title)
            return
        }
        pendingMarkdown = nil
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.loadMarkdown", args: [markdown, title ?? ""])
    }

    func setFontScale(_ scale: Double) {
        lastFontScale = scale
        if !isReady || webView == nil {
            pendingFontScale = scale
            return
        }
        pendingFontScale = nil
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.setFontScale", args: [scale])
    }

    func setHideCompletedTasks(_ hidden: Bool) {
        lastHideCompleted = hidden
        if !isReady || webView == nil {
            pendingHideCompleted = hidden
            return
        }
        pendingHideCompleted = nil
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.setHideCompletedTasks", args: [hidden])
    }

    func setLocale(_ languageCode: String) {
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.setLocale", args: [languageCode])
    }

    func deliverLinkMetadata(_ metadata: [String: Any]) {
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.receiveLinkMetadata", args: [metadata])
    }

    func copyMarkdownToPasteboard() {
        guard isReady else { return }
        webView?.evaluateJavaScript("window.ObsidianEditor ? window.ObsidianEditor.getMarkdown() : ''") { result, _ in
            if let md = result as? String {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(md, forType: .string)
            }
        }
    }

    func execCommand(_ command: String, value: Any? = nil) {
        guard isReady else { return }
        if let value {
            callJS(function: "window.ObsidianEditor && window.ObsidianEditor.execCommand", args: [command, value])
        } else {
            callJS(function: "window.ObsidianEditor && window.ObsidianEditor.execCommand", args: [command])
        }
    }

    func focus(toEnd: Bool = false) {
        guard isReady else { return }
        if toEnd {
            webView?.evaluateJavaScript("window.ObsidianEditor && window.ObsidianEditor.focus('end')", completionHandler: nil)
        } else {
            webView?.evaluateJavaScript("window.ObsidianEditor && window.ObsidianEditor.focus()", completionHandler: nil)
        }
    }

    fileprivate func handleReady() {
        isReady = true
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.setLocale", args: [L10n.languageCode])
        let scaleToApply = pendingFontScale ?? lastFontScale
        pendingFontScale = nil
        setFontScale(scaleToApply)
        let hideToApply = pendingHideCompleted ?? lastHideCompleted
        pendingHideCompleted = nil
        setHideCompletedTasks(hideToApply)
        if let content = pendingMarkdown ?? lastLoadedContent {
            pendingMarkdown = nil
            loadMarkdown(content.0, title: content.1)
        }
    }

    private func callJS(function: String, args: [Any]) {
        guard let webView,
              let data = try? JSONSerialization.data(withJSONObject: args, options: []),
              let jsonArray = String(data: data, encoding: .utf8) else {
            return
        }
        let script = "(function(){ const fn = \(function); if (typeof fn === 'function') fn(...\(jsonArray)); })();"
        webView.evaluateJavaScript(script, completionHandler: nil)
    }
}

/// 为 WKWebView 提供 `obsidian-asset://` 协议，安全高效渲染本地 Obsidian 相对路径图片
final class ObsidianAssetSchemeHandler: NSObject, WKURLSchemeHandler {
    private weak var controller: WebEditorController?

    init(controller: WebEditorController) {
        self.controller = controller
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawPath = components.queryItems?.first(where: { $0.name == "path" })?.value else {
            urlSchemeTask.didFailWithError(NSError(domain: "ObsidianAsset", code: 400))
            return
        }

        Task { @MainActor in
            let baseDir = self.controller?.baseDirectoryProvider?()
            guard let fileURL = Self.resolveLocalAssetURL(rawPath: rawPath, baseDirectory: baseDir),
                  let data = try? Data(contentsOf: fileURL) else {
                urlSchemeTask.didFailWithError(NSError(domain: "ObsidianAsset", code: 404))
                return
            }

            let mime = Self.mimeType(for: fileURL)
            let response = URLResponse(
                url: url,
                mimeType: mime,
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}

    static func resolveLocalAssetURL(rawPath: String, baseDirectory: URL?) -> URL? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fm = FileManager.default

        // 1. file:// URL
        if trimmed.hasPrefix("file://"), let u = URL(string: trimmed), fm.fileExists(atPath: u.path) {
            return u
        }
        // 2. 绝对路径
        let decoded = trimmed.removingPercentEncoding ?? trimmed
        if decoded.hasPrefix("/"), fm.fileExists(atPath: decoded) {
            return URL(fileURLWithPath: decoded)
        }
        // 3. 相对当前笔记目录 & 用户配置的附件目录 / 常见附件目录 / 父级目录
        if let base = baseDirectory {
            let customFolder = UserDefaults.standard.string(forKey: "ObsidianNotes.attachmentFolderName.v1")
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " /\\")) }
                .flatMap { $0.isEmpty ? nil : $0 }
            var candidates: [URL] = [
                base.appendingPathComponent(decoded)
            ]
            if let customFolder {
                candidates.append(base.appendingPathComponent(customFolder).appendingPathComponent(decoded))
            }
            candidates.append(contentsOf: [
                base.appendingPathComponent("Attachments").appendingPathComponent(decoded),
                base.appendingPathComponent("Z_Attachments").appendingPathComponent(decoded),
                base.deletingLastPathComponent().appendingPathComponent(decoded)
            ])
            if let customFolder {
                candidates.append(base.deletingLastPathComponent().appendingPathComponent(customFolder).appendingPathComponent(decoded))
            }
            candidates.append(contentsOf: [
                base.deletingLastPathComponent().appendingPathComponent("Attachments").appendingPathComponent(decoded),
                base.deletingLastPathComponent().appendingPathComponent("Z_Attachments").appendingPathComponent(decoded)
            ])
            for c in candidates where fm.fileExists(atPath: c.path) {
                return c
            }
        }
        return nil
    }

    private static func mimeType(for url: URL) -> String {
        if let type = UTType(filenameExtension: url.pathExtension),
           let mime = type.preferredMIMEType {
            return mime
        }
        switch url.pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "svg": return "image/svg+xml"
        case "heic": return "image/heic"
        default: return "application/octet-stream"
        }
    }
}

/// 自定义 WKWebView：精准拦截 .md 文件和图片文件拖入，彻底禁止拖入图片触发整页导航跳转
final class NoteWKWebView: WKWebView {
    var onDropMarkdownURLs: (([URL]) -> Void)?
    var onDropImageURLs: (([URL]) -> Void)?

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "bmp", "tiff", "svg"
    ]

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let (mds, imgs) = extractDroppedURLs(from: sender)
        if !mds.isEmpty || !imgs.isEmpty {
            return .copy
        }
        return []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let (mds, imgs) = extractDroppedURLs(from: sender)
        if !mds.isEmpty || !imgs.isEmpty {
            return .copy
        }
        return []
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let (mds, imgs) = extractDroppedURLs(from: sender)
        if !imgs.isEmpty {
            onDropImageURLs?(imgs)
            return true
        }
        if !mds.isEmpty {
            onDropMarkdownURLs?(mds)
            return true
        }
        // 阻止任何未知文件交给 WebView 导航打开，避免整页被覆盖
        return false
    }

    private func extractDroppedURLs(from info: any NSDraggingInfo) -> (markdowns: [URL], images: [URL]) {
        guard let items = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) as? [URL] else {
            return ([], [])
        }
        var mds: [URL] = []
        var imgs: [URL] = []
        for url in items {
            let ext = url.pathExtension.lowercased()
            if ext == "md" || ext == "markdown" {
                mds.append(url)
            } else if Self.imageExtensions.contains(ext) {
                imgs.append(url)
            }
        }
        return (mds, imgs)
    }
}

struct WebEditorView: NSViewRepresentable {
    @ObservedObject var controller: WebEditorController
    var onDropMarkdownURLs: ([URL]) -> Void
    var onDropImageURLs: ([URL]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeNSView(context: Context) -> NoteWKWebView {
        let config = WKWebViewConfiguration()
        // 使用 .limited（悬浮面板模式），完美兼容 ProseMirror 富文本并稳定显示左侧 Apple Intelligence 写作工具图标
        if #available(macOS 15.2, *) {
            config.writingToolsBehavior = .limited
        }
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "bridge")
        config.userContentController = contentController
        config.setURLSchemeHandler(ObsidianAssetSchemeHandler(controller: controller), forURLScheme: "obsidian-asset")

        let webView = NoteWKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsBackForwardNavigationGestures = false
        webView.registerForDraggedTypes([.fileURL])
        webView.onDropMarkdownURLs = onDropMarkdownURLs
        webView.onDropImageURLs = onDropImageURLs
        Self.hideScrollbars(in: webView)

        // 新建 WKWebView 尚未触发 JS ready，必须先重置 isReady，确保挂载完成后自动加载 lastLoadedContent
        controller.isReady = false
        controller.webView = webView

        if let htmlURL = Bundle.module.url(forResource: "editor", withExtension: "html") {
            webView.loadFileURL(htmlURL, allowingReadAccessTo: htmlURL.deletingLastPathComponent())
        }

        return webView
    }

    func updateNSView(_ nsView: NoteWKWebView, context: Context) {
        nsView.onDropMarkdownURLs = onDropMarkdownURLs
        nsView.onDropImageURLs = onDropImageURLs
        Self.hideScrollbars(in: nsView)
    }

    private static func hideScrollbars(in view: NSView) {
        if let scrollView = view as? NSScrollView {
            scrollView.hasVerticalScroller = false
            scrollView.hasHorizontalScroller = false
            scrollView.autohidesScrollers = true
            scrollView.verticalScroller?.alphaValue = 0
            scrollView.horizontalScroller?.alphaValue = 0
        }
        if let scroller = view as? NSScroller {
            scroller.isHidden = true
            scroller.alphaValue = 0
        }
        for sub in view.subviews {
            hideScrollbars(in: sub)
        }
    }

    static func dismantleNSView(_ nsView: NoteWKWebView, coordinator: Coordinator) {
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "bridge")
        coordinator.handleDismantle(webView: nsView)
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        private let controller: WebEditorController

        init(controller: WebEditorController) {
            self.controller = controller
        }

        @MainActor
        func handleDismantle(webView: WKWebView) {
            if controller.webView === webView {
                controller.isReady = false
                controller.webView = nil
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let type = body["type"] as? String else {
                return
            }

            Task { @MainActor in
                switch type {
                case "ready":
                    self.controller.handleReady()
                case "contentChanged":
                    if let md = body["markdown"] as? String {
                        self.controller.onContentChanged?(md)
                    }
                case "selectionState":
                    if let stateDict = body["state"] as? [String: Any] {
                        self.controller.selectionState = EditorSelectionState.from(dict: stateDict)
                    }
                case "openLink":
                    if let raw = body["url"] as? String {
                        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        let normalized = trimmed.contains("://") || trimmed.hasPrefix("mailto:") ? trimmed : "https://\(trimmed)"
                        if let url = URL(string: normalized) {
                            self.controller.onOpenLink?(url)
                        } else if let encoded = normalized.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed),
                                  let url = URL(string: encoded) {
                            self.controller.onOpenLink?(url)
                        }
                    }
                case "openWikiLink":
                    if let target = body["target"] as? String, !target.isEmpty {
                        let forceObsidian = body["forceObsidian"] as? Bool ?? false
                        self.controller.onOpenWikiLink?(target, forceObsidian)
                    }
                case "toggleCommandPalette":
                    self.controller.onToggleCommandPalette?()
                case "quickLookImage":
                    if let src = body["src"] as? String {
                        self.controller.onQuickLookImage?(src)
                    }
                case "copyText":
                    if let text = body["text"] as? String {
                        self.controller.onCopyText?(text)
                    }
                case "pasteImageBase64":
                    if let dataUrl = body["dataUrl"] as? String {
                        let mime = body["mimeType"] as? String ?? "image/png"
                        self.controller.onPasteImageBase64?(dataUrl, mime)
                    }
                case "statsChanged":
                    if let words = body["words"] as? Int {
                        self.controller.wordCount = words
                    }
                    if let chars = body["chars"] as? Int {
                        self.controller.charCount = chars
                    }
                case "fetchLinkMetadata":
                    if let urlStr = body["url"] as? String, !urlStr.isEmpty {
                        self.controller.onFetchLinkMetadata?(urlStr)
                    }
                default:
                    break
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            // 只允许加载内置的 editor.html，彻底阻止任何拖入的图片/文件覆盖编辑器页面
            if url.isFileURL && url.lastPathComponent == "editor.html" {
                decisionHandler(.allow)
                return
            }
            if url.scheme == "about" {
                decisionHandler(.allow)
                return
            }
            if navigationAction.navigationType == .linkActivated {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
        }
    }
}
