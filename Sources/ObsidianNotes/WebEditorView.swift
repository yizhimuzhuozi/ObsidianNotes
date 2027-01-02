import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct DoneDateTooltipState: Equatable {
    var visible: Bool = false
    var date: String = ""
    var anchorX: CGFloat = 0
    var anchorY: CGFloat = 0
}

struct DueDateTooltipState: Equatable {
    var visible: Bool = false
    var date: String = ""
    var time: String = ""
    /// "overdue" | "today" | "future"
    var urgency: String = "future"
    var anchorX: CGFloat = 0
    var anchorY: CGFloat = 0
}

struct DueDatePickerState: Equatable {
    var visible: Bool = false
    var date: String = ""
    var time: String = ""
    var hasExisting: Bool = false
    var anchor: EditorAnchorRect = EditorAnchorRect()
    var sessionToken: Int = 0
}

struct EditorAnchorRect: Equatable {
    var left: CGFloat = 0
    var right: CGFloat = 0
    var top: CGFloat = 0
    var bottom: CGFloat = 0

    var midX: CGFloat { (left + right) * 0.5 }
    var midY: CGFloat { (top + bottom) * 0.5 }

    static func from(dict: [String: Any]?) -> EditorAnchorRect {
        guard let dict else { return EditorAnchorRect() }
        return EditorAnchorRect(
            left: CGFloat((dict["left"] as? Double) ?? 0),
            right: CGFloat((dict["right"] as? Double) ?? 0),
            top: CGFloat((dict["top"] as? Double) ?? 0),
            bottom: CGFloat((dict["bottom"] as? Double) ?? 0)
        )
    }
}

struct LinkPopoverState: Equatable {
    var visible: Bool = false
    /// "external" | "wikilink" | "rename"
    var kind: String = "external"
    /// "url" | "mention" | "bookmark" | "wikilink"
    var activeMode: String = "url"
    var isFromPaste: Bool = false
    var renameInitialValue: String = ""
    var renamePlaceholder: String = ""
    /// "link" | "wikiAlias" | "wikiTarget"
    var renameKind: String = "link"
    var anchor: EditorAnchorRect = EditorAnchorRect()
    var preferBelow: Bool = false
    var sessionToken: Int = 0
}

struct SelectionPillState: Equatable {
    var visible: Bool = false
    var anchor: EditorAnchorRect = EditorAnchorRect()
}

struct CommentPopoverState: Equatable {
    var visible: Bool = false
    var isEditing: Bool = false
    var isEditExisting: Bool = false
    var comment: String = ""
    var anchor: EditorAnchorRect = EditorAnchorRect()
    var sessionToken: Int = 0
}

struct WikiMentionMenuItem: Equatable, Identifiable {
    let id: Int
    let title: String
    let subtitle: String
    /// "note" | "heading" | "block"
    let iconKind: String
    let badgeText: String
}

struct WikiMentionMenuState: Equatable {
    var visible: Bool = false
    /// "mention" | "selection"
    var mode: String = "mention"
    /// "note" | "heading" | "block"
    var stage: String = "note"
    var showSearchInput: Bool = false
    var searchText: String = ""
    var searchSyncToken: Int = 0
    var contextTitle: String = ""
    var items: [WikiMentionMenuItem] = []
    var selectedIndex: Int = 0
    var scrollSelectionToken: Int = 0
    var emptyText: String = ""
    var anchor: EditorAnchorRect = EditorAnchorRect()
}

struct SlashMenuItem: Equatable, Identifiable {
    let id: Int
    let commandId: String
    let group: String
    let groupTitle: String
    let iconText: String
    let label: String
    let hint: String
    let isDanger: Bool
}

struct EditorFindState: Equatable {
    var totalMatches: Int = 0
    /// 0-based 当前命中索引；无匹配时为 -1
    var currentIndex: Int = -1

    var displayText: String {
        guard totalMatches > 0, currentIndex >= 0 else { return "0/0" }
        return "\(currentIndex + 1)/\(totalMatches)"
    }
}

struct SlashMenuState: Equatable {
    var visible: Bool = false
    /// "slash" | "shortcut"
    var mode: String = "slash"
    var showSearchInput: Bool = false
    var searchText: String = ""
    var searchSyncToken: Int = 0
    var items: [SlashMenuItem] = []
    var selectedIndex: Int = 0
    var scrollSelectionToken: Int = 0
    var emptyText: String = ""
    var anchor: EditorAnchorRect = EditorAnchorRect()
}

/// 持久化每篇笔记的折叠状态（页面大标题 + H1–H3 标题 + 列表项）到原生 UserDefaults，
/// 彻底避免 WKWebView file:// localStorage 在重启 App / 重启 Mac 后丢失。
enum NoteFoldStateStore {
    private static let defaultsKey = "obsidianNotes.foldState.v1"

    static func load(forKey noteKey: String) -> [String: Any]? {
        let key = noteKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty,
              let all = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: [String: Any]] else {
            return nil
        }
        return all[key]
    }

    static func save(_ state: [String: Any], forKey noteKey: String) {
        let key = noteKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        var all = (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: [String: Any]]) ?? [:]
        let pageFolded = state["pageFolded"] as? Bool ?? false
        let headings = (state["headings"] as? [String] ?? []).filter { !$0.isEmpty }
        let lists = (state["lists"] as? [String] ?? []).filter { !$0.isEmpty }

        if !pageFolded && headings.isEmpty && lists.isEmpty {
            all.removeValue(forKey: key)
        } else {
            all[key] = [
                "pageFolded": pageFolded,
                "headings": Array(headings.prefix(200)),
                "lists": Array(lists.prefix(200)),
            ]
        }
        UserDefaults.standard.set(all, forKey: defaultsKey)
    }
}

@MainActor
final class WebEditorController: ObservableObject {
    @Published var selectionState = EditorSelectionState()
    @Published var isReady = false
    @Published var wordCount: Int = 0
    @Published var charCount: Int = 0
    @Published var doneDateTooltip = DoneDateTooltipState()
    @Published var dueDateTooltip = DueDateTooltipState()
    @Published var dueDatePicker = DueDatePickerState()
    @Published var linkPopover = LinkPopoverState()
    @Published var selectionPill = SelectionPillState()
    @Published var commentPopover = CommentPopoverState()
    @Published var wikiMentionMenu = WikiMentionMenuState()
    @Published var slashMenu = SlashMenuState()
    @Published var findState = EditorFindState()

    fileprivate weak var webView: WKWebView?
    var currentWebView: WKWebView? { webView }
    private var pendingMarkdown: (String, String?, NoteAnchor?, String?)?
    private var lastLoadedContent: (String, String?, String?)?
    private(set) var currentNoteKey: String = ""
    private var pendingAnchor: NoteAnchor?
    private var pendingFontScale: Double?
    private var lastFontScale: Double = 1.0
    private var pendingHideCompleted: Bool?
    private var lastHideCompleted: Bool = false
    private var pendingTaskJump: [String: Any]?
    private var pendingLineJump: [String: Any]?

    /// 当前正在编辑笔记所在的基准目录（用于解析 Obsidian 相对路径图片）
    var baseDirectoryProvider: (() -> URL?)?

    var onContentChanged: ((String) -> Void)?
    var onOpenLink: ((URL) -> Void)?
    var onOpenWikiLink: ((String, Bool, Bool) -> Void)?
    var onToggleCommandPalette: (() -> Void)?
    var onQuickLookImage: ((String) -> Void)?
    var onCopyText: ((String) -> Void)?
    var onPasteImageBase64: ((String, String) -> Void)?
    var onFetchLinkMetadata: ((String) -> Void)?
    var onRenameTitle: ((String, String?) -> Void)?
    var onRequestPickImage: (() -> Void)?
    var onSearchWikiNotes: ((Int, String) -> Void)?
    var onListWikiTargets: ((Int, String, String, String) -> Void)?
    var onEnsureWikiBlockId: ((Int, String, Int) -> Void)?
    var onCleanupOrphanBlockId: ((String, String, String?) -> Void)?

    func loadMarkdown(_ markdown: String, title: String? = nil, anchor: NoteAnchor? = nil, noteKey: String? = nil) {
        dismissAllNativeEditorPopovers()
        let resolvedKey = (noteKey?.isEmpty == false ? noteKey! : (title ?? ""))
        currentNoteKey = resolvedKey
        lastLoadedContent = (markdown, title, resolvedKey)
        if !isReady || webView == nil {
            pendingMarkdown = (markdown, title, anchor, resolvedKey)
            if let anchor { pendingAnchor = anchor }
            return
        }
        pendingMarkdown = nil
        pendingAnchor = nil
        let foldState: Any = NoteFoldStateStore.load(forKey: resolvedKey) ?? NSNull()
        callJS(
            function: "window.ObsidianEditor && window.ObsidianEditor.loadMarkdown",
            args: [markdown, title ?? "", anchor?.kindString ?? "", anchor?.valueString ?? "", foldState]
        )
    }

    func scrollToAnchor(_ anchor: NoteAnchor) {
        if !isReady || webView == nil {
            pendingAnchor = anchor
            return
        }
        pendingAnchor = nil
        callJS(
            function: "window.ObsidianEditor && window.ObsidianEditor.scrollToAnchor",
            args: [anchor.kindString, anchor.valueString]
        )
    }

    func deliverWikiNotesSearch(reqId: Int, items: [[String: Any]]) {
        guard isReady else { return }
        callJS(
            function: "window.ObsidianEditor && window.ObsidianEditor.receiveWikiNotesSearch",
            args: [reqId, items]
        )
    }

    func deliverWikiTargets(reqId: Int, filePath: String, mode: String, items: [[String: Any]]) {
        guard isReady else { return }
        callJS(
            function: "window.ObsidianEditor && window.ObsidianEditor.receiveWikiTargets",
            args: [reqId, filePath, mode, items]
        )
    }

    func deliverWikiBlockId(reqId: Int, blockId: String?) {
        guard isReady else { return }
        callJS(
            function: "window.ObsidianEditor && window.ObsidianEditor.receiveWikiBlockId",
            args: [reqId, blockId ?? ""]
        )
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

    func setNoteTitle(_ title: String) {
        if let existing = lastLoadedContent {
            lastLoadedContent = (existing.0, title, existing.2)
        }
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.setNoteTitle", args: [title])
    }

    func notifyRenameResult(success: Bool, title: String, errorMessage: String?) {
        if success, let existing = lastLoadedContent {
            lastLoadedContent = (existing.0, title, existing.2)
        }
        guard isReady else { return }
        callJS(
            function: "window.ObsidianEditor && window.ObsidianEditor.notifyRenameResult",
            args: [success, title, errorMessage ?? ""]
        )
    }

    func openSlashMenu() {
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.openSlashMenu", args: [])
    }

    func openWikiLinkMenu() {
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.openWikiLinkMenu", args: [])
    }

    func scrollToTop() {
        pendingTaskJump = nil
        pendingLineJump = nil
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.scrollToTop", args: [])
    }

    /// 精确测量当前笔记文档的真实排版高度（不受 .ProseMirror min-height 虚撑影响），用于底部 Auto-size 自适应窗口高度
    func measureIdealContentHeight(completion: @escaping @MainActor (CGFloat?) -> Void) {
        guard isReady, let webView else {
            completion(nil)
            return
        }
        let js = """
        (function() {
          const viewport = document.getElementById('scroll-viewport');
          const pm = document.querySelector('.ProseMirror');
          if (!viewport || !pm) return null;
          const scrollTop = viewport.scrollTop || 0;
          const vpRect = viewport.getBoundingClientRect();
          let maxBottom = 0;
          const titleEl = document.querySelector('.note-page-title, #note-title, .note-header');
          if (titleEl && titleEl.offsetParent !== null) {
            const tr = titleEl.getBoundingClientRect();
            maxBottom = Math.max(maxBottom, tr.bottom - vpRect.top + scrollTop);
          }
          const children = pm.children;
          for (let i = children.length - 1; i >= 0; i--) {
            const el = children[i];
            const style = window.getComputedStyle(el);
            if (style.display === 'none' || style.visibility === 'hidden') continue;
            const rect = el.getBoundingClientRect();
            if (rect.height > 0) {
              maxBottom = Math.max(maxBottom, rect.bottom - vpRect.top + scrollTop);
              break;
            }
          }
          if (maxBottom <= 0) {
            const pmRect = pm.getBoundingClientRect();
            maxBottom = Math.max(120, pmRect.top - vpRect.top + scrollTop + 40);
          }
          return Math.ceil(maxBottom + 96);
        })();
        """
        webView.evaluateJavaScript(js) { result, _ in
            Task { @MainActor in
                if let num = result as? NSNumber {
                    completion(CGFloat(num.doubleValue))
                } else {
                    completion(nil)
                }
            }
        }
    }

    func jumpToTask(text: String, taskOrdinal: Int?, isCompleted: Bool, completedDate: String?) {
        var payload: [String: Any] = [
            "text": text,
            "isCompleted": isCompleted
        ]
        if let taskOrdinal {
            payload["taskOrdinal"] = taskOrdinal
        }
        if let completedDate {
            payload["completedDate"] = completedDate
        }
        if !isReady || webView == nil {
            pendingTaskJump = payload
            pendingLineJump = nil
            return
        }
        pendingTaskJump = nil
        pendingLineJump = nil
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.jumpToTask", args: [payload])
    }

    func jumpToLine(text: String, lineIndex: Int?) {
        var payload: [String: Any] = [
            "text": text
        ]
        if let lineIndex {
            payload["lineIndex"] = lineIndex
        }
        if !isReady || webView == nil {
            pendingLineJump = payload
            pendingTaskJump = nil
            return
        }
        pendingLineJump = nil
        pendingTaskJump = nil
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.jumpToLine", args: [payload])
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
        if let webView {
            webView.window?.makeFirstResponder(webView)
        }
        if toEnd {
            webView?.evaluateJavaScript("window.ObsidianEditor && window.ObsidianEditor.focus('end')", completionHandler: nil)
        } else {
            webView?.evaluateJavaScript("window.ObsidianEditor && window.ObsidianEditor.focus()", completionHandler: nil)
        }
    }

    func dismissAllNativeEditorPopovers() {
        if doneDateTooltip.visible { doneDateTooltip.visible = false }
        if dueDateTooltip.visible { dueDateTooltip.visible = false }
        if dueDatePicker.visible {
            dueDatePicker.visible = false
            closeDueDatePicker(restoreFocus: false)
        }
        if linkPopover.visible { linkPopover.visible = false }
        if selectionPill.visible { selectionPill.visible = false }
        if commentPopover.visible { commentPopover.visible = false }
        if wikiMentionMenu.visible { wikiMentionMenu.visible = false }
        if slashMenu.visible { slashMenu.visible = false }
    }

    func applyDueDate(date: String, time: String = "") {
        dueDatePicker.visible = false
        dueDateTooltip.visible = false
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.applyDueDate", args: [date, time])
    }

    func createScheduledTask(date: String, time: String = "") {
        dueDatePicker.visible = false
        dueDateTooltip.visible = false
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.createScheduledTask", args: [date, time])
    }

    func closeDueDatePicker(restoreFocus: Bool = true) {
        if dueDatePicker.visible { dueDatePicker.visible = false }
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.closeDueDatePicker", args: [restoreFocus])
    }

    func refreshDueUrgency() {
        guard isReady else { return }
        webView?.evaluateJavaScript("window.ObsidianEditor && window.ObsidianEditor.refreshDueUrgency()", completionHandler: nil)
    }

    // MARK: - 原生 Liquid Glass 浮层回调 JS

    func setNativeLinkPopoverHover(_ hovering: Bool) {
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.setNativeLinkPopoverHover", args: [hovering])
    }

    func performLinkPopoverAction(_ action: String, value: String = "") {
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.performLinkPopoverAction", args: [action, value])
    }

    func triggerSelectionPillAction(_ action: String) {
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.triggerSelectionPillAction", args: [action])
    }

    func setNativeCommentPopoverHover(_ hovering: Bool) {
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.setNativeCommentPopoverHover", args: [hovering])
    }

    func performCommentPopoverAction(_ action: String, text: String = "") {
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.performCommentPopoverAction", args: [action, text])
    }

    func updateWikiMentionSearch(_ text: String) {
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.updateWikiMentionSearch", args: [text])
    }

    func performWikiMentionAction(_ action: String, index: Int = -1) {
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.performWikiMentionAction", args: [action, index])
    }

    func updateSlashMenuSearch(_ text: String) {
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.updateSlashMenuSearch", args: [text])
    }

    func performSlashMenuAction(_ action: String, index: Int = -1) {
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.performSlashMenuAction", args: [action, index])
    }

    // MARK: - 页内查找与替换（⌘F）

    func setFindQuery(_ query: String, autoScroll: Bool = true) {
        guard isReady else {
            if query.isEmpty {
                findState = EditorFindState()
            }
            return
        }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.setFindQuery", args: [query, autoScroll])
    }

    func findNext() {
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.findNext", args: [])
    }

    func findPrevious() {
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.findPrevious", args: [])
    }

    func replaceCurrentMatch(with replacement: String) {
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.replaceCurrentMatch", args: [replacement])
    }

    func replaceAllMatches(with replacement: String) {
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.replaceAllMatches", args: [replacement])
    }

    func clearFind() {
        findState = EditorFindState()
        guard isReady else { return }
        callJS(function: "window.ObsidianEditor && window.ObsidianEditor.clearFind", args: [])
    }

    func fetchSelectedTextForFind(completion: @escaping @MainActor (String?) -> Void) {
        guard isReady, let webView else {
            completion(nil)
            return
        }
        webView.evaluateJavaScript("window.ObsidianEditor && window.ObsidianEditor.getSelectedTextForFind ? window.ObsidianEditor.getSelectedTextForFind() : ''") { result, _ in
            Task { @MainActor in
                if let text = result as? String, !text.isEmpty {
                    completion(text)
                } else {
                    completion(nil)
                }
            }
        }
    }

    /// 调试截屏专用：在编辑器中执行一段 JS 以触发指定交互态
    func evaluateDebugJS(_ script: String, completion: (@MainActor (Any?) -> Void)? = nil) {
        guard isReady else {
            completion?(nil)
            return
        }
        webView?.evaluateJavaScript(script) { value, _ in
            guard let completion else { return }
            Task { @MainActor in
                completion(value)
            }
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
        if let pending = pendingMarkdown {
            pendingMarkdown = nil
            let anchor = pending.2 ?? pendingAnchor
            pendingAnchor = nil
            loadMarkdown(pending.0, title: pending.1, anchor: anchor, noteKey: pending.3)
        } else if let content = lastLoadedContent {
            let anchor = pendingAnchor
            pendingAnchor = nil
            loadMarkdown(content.0, title: content.1, anchor: anchor, noteKey: content.2)
        } else if let anchor = pendingAnchor {
            pendingAnchor = nil
            scrollToAnchor(anchor)
        }
        if let jumpPayload = pendingTaskJump {
            pendingTaskJump = nil
            callJS(function: "window.ObsidianEditor && window.ObsidianEditor.jumpToTask", args: [jumpPayload])
        } else if let linePayload = pendingLineJump {
            pendingLineJump = nil
            callJS(function: "window.ObsidianEditor && window.ObsidianEditor.jumpToLine", args: [linePayload])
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
                controller.dismissAllNativeEditorPopovers()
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
                        let openInNewWindow = body["openInNewWindow"] as? Bool ?? false
                        self.controller.onOpenWikiLink?(target, forceObsidian, openInNewWindow)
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
                case "renameTitle":
                    if let newTitle = body["title"] as? String {
                        let md = body["markdown"] as? String
                        self.controller.onRenameTitle?(newTitle, md)
                    }
                case "pickImage":
                    self.controller.onRequestPickImage?()
                case "searchWikiNotes":
                    let reqId = body["reqId"] as? Int ?? 0
                    let query = body["query"] as? String ?? ""
                    self.controller.onSearchWikiNotes?(reqId, query)
                case "listWikiTargets":
                    let reqId = body["reqId"] as? Int ?? 0
                    let filePath = body["filePath"] as? String ?? ""
                    let mode = body["mode"] as? String ?? "heading"
                    let query = body["query"] as? String ?? ""
                    self.controller.onListWikiTargets?(reqId, filePath, mode, query)
                case "ensureWikiBlockId":
                    let reqId = body["reqId"] as? Int ?? 0
                    let filePath = body["filePath"] as? String ?? ""
                    let lineIndex = body["lineIndex"] as? Int ?? -1
                    self.controller.onEnsureWikiBlockId?(reqId, filePath, lineIndex)
                case "cleanupOrphanBlockId":
                    let targetNote = body["targetNote"] as? String ?? ""
                    let blockId = body["blockId"] as? String ?? ""
                    let md = body["markdown"] as? String
                    if !targetNote.isEmpty && !blockId.isEmpty {
                        self.controller.onCleanupOrphanBlockId?(targetNote, blockId, md)
                    }
                case "doneDateTooltip":
                    let visible = body["visible"] as? Bool ?? false
                    if visible,
                       let date = body["date"] as? String, !date.isEmpty,
                       let x = body["x"] as? Double,
                       let y = body["y"] as? Double {
                        self.controller.doneDateTooltip = DoneDateTooltipState(
                            visible: true,
                            date: date,
                            anchorX: CGFloat(x),
                            anchorY: CGFloat(y)
                        )
                    } else if self.controller.doneDateTooltip.visible {
                        self.controller.doneDateTooltip.visible = false
                    }
                case "dueDateTooltip":
                    let visible = body["visible"] as? Bool ?? false
                    if visible,
                       let date = body["date"] as? String, !date.isEmpty,
                       let x = body["x"] as? Double,
                       let y = body["y"] as? Double {
                        self.controller.dueDateTooltip = DueDateTooltipState(
                            visible: true,
                            date: date,
                            time: body["time"] as? String ?? "",
                            urgency: body["urgency"] as? String ?? "future",
                            anchorX: CGFloat(x),
                            anchorY: CGFloat(y)
                        )
                    } else if self.controller.dueDateTooltip.visible {
                        self.controller.dueDateTooltip.visible = false
                    }
                case "dueDatePicker":
                    let visible = body["visible"] as? Bool ?? false
                    if visible {
                        let nextToken = self.controller.dueDatePicker.sessionToken + 1
                        self.controller.dueDatePicker = DueDatePickerState(
                            visible: true,
                            date: body["date"] as? String ?? "",
                            time: body["time"] as? String ?? "",
                            hasExisting: body["hasExisting"] as? Bool ?? false,
                            anchor: EditorAnchorRect.from(dict: body["anchor"] as? [String: Any]),
                            sessionToken: nextToken
                        )
                    } else if self.controller.dueDatePicker.visible {
                        self.controller.dueDatePicker.visible = false
                    }
                case "linkPopover":
                    let visible = body["visible"] as? Bool ?? false
                    if visible {
                        let nextToken = (body["sessionToken"] as? Int) ?? self.controller.linkPopover.sessionToken
                        self.controller.linkPopover = LinkPopoverState(
                            visible: true,
                            kind: body["kind"] as? String ?? "external",
                            activeMode: body["activeMode"] as? String ?? "url",
                            isFromPaste: body["isFromPaste"] as? Bool ?? false,
                            renameInitialValue: body["renameInitialValue"] as? String ?? "",
                            renamePlaceholder: body["renamePlaceholder"] as? String ?? "",
                            renameKind: body["renameKind"] as? String ?? "link",
                            anchor: EditorAnchorRect.from(dict: body["anchor"] as? [String: Any]),
                            preferBelow: body["preferBelow"] as? Bool ?? false,
                            sessionToken: nextToken
                        )
                    } else if self.controller.linkPopover.visible {
                        self.controller.linkPopover.visible = false
                    }
                case "selectionPill":
                    let visible = body["visible"] as? Bool ?? false
                    if visible {
                        self.controller.selectionPill = SelectionPillState(
                            visible: true,
                            anchor: EditorAnchorRect.from(dict: body["anchor"] as? [String: Any])
                        )
                    } else if self.controller.selectionPill.visible {
                        self.controller.selectionPill.visible = false
                    }
                case "commentPopover":
                    let visible = body["visible"] as? Bool ?? false
                    if visible {
                        let nextToken = (body["sessionToken"] as? Int) ?? self.controller.commentPopover.sessionToken
                        self.controller.commentPopover = CommentPopoverState(
                            visible: true,
                            isEditing: body["isEditing"] as? Bool ?? false,
                            isEditExisting: body["isEditExisting"] as? Bool ?? false,
                            comment: body["comment"] as? String ?? "",
                            anchor: EditorAnchorRect.from(dict: body["anchor"] as? [String: Any]),
                            sessionToken: nextToken
                        )
                    } else if self.controller.commentPopover.visible {
                        self.controller.commentPopover.visible = false
                    }
                case "wikiMentionMenu":
                    let visible = body["visible"] as? Bool ?? false
                    if visible {
                        let rawItems = body["items"] as? [[String: Any]] ?? []
                        let mappedItems = rawItems.enumerated().map { idx, item in
                            WikiMentionMenuItem(
                                id: idx,
                                title: item["title"] as? String ?? "",
                                subtitle: item["subtitle"] as? String ?? "",
                                iconKind: item["iconKind"] as? String ?? "note",
                                badgeText: item["badgeText"] as? String ?? ""
                            )
                        }
                        self.controller.wikiMentionMenu = WikiMentionMenuState(
                            visible: true,
                            mode: body["mode"] as? String ?? "mention",
                            stage: body["stage"] as? String ?? "note",
                            showSearchInput: body["showSearchInput"] as? Bool ?? false,
                            searchText: body["searchText"] as? String ?? "",
                            searchSyncToken: body["searchSyncToken"] as? Int ?? 0,
                            contextTitle: body["contextTitle"] as? String ?? "",
                            items: mappedItems,
                            selectedIndex: body["selectedIndex"] as? Int ?? 0,
                            scrollSelectionToken: body["scrollSelectionToken"] as? Int ?? 0,
                            emptyText: body["emptyText"] as? String ?? "",
                            anchor: EditorAnchorRect.from(dict: body["anchor"] as? [String: Any])
                        )
                    } else if self.controller.wikiMentionMenu.visible {
                        self.controller.wikiMentionMenu.visible = false
                    }
                case "slashMenu":
                    let visible = body["visible"] as? Bool ?? false
                    if visible {
                        let rawItems = body["items"] as? [[String: Any]] ?? []
                        let mappedItems = rawItems.enumerated().map { idx, item in
                            SlashMenuItem(
                                id: idx,
                                commandId: item["commandId"] as? String ?? "",
                                group: item["group"] as? String ?? "",
                                groupTitle: item["groupTitle"] as? String ?? "",
                                iconText: item["iconText"] as? String ?? "",
                                label: item["label"] as? String ?? "",
                                hint: item["hint"] as? String ?? "",
                                isDanger: item["isDanger"] as? Bool ?? false
                            )
                        }
                        self.controller.slashMenu = SlashMenuState(
                            visible: true,
                            mode: body["mode"] as? String ?? "slash",
                            showSearchInput: body["showSearchInput"] as? Bool ?? false,
                            searchText: body["searchText"] as? String ?? "",
                            searchSyncToken: body["searchSyncToken"] as? Int ?? 0,
                            items: mappedItems,
                            selectedIndex: body["selectedIndex"] as? Int ?? 0,
                            scrollSelectionToken: body["scrollSelectionToken"] as? Int ?? 0,
                            emptyText: body["emptyText"] as? String ?? "",
                            anchor: EditorAnchorRect.from(dict: body["anchor"] as? [String: Any])
                        )
                    } else if self.controller.slashMenu.visible {
                        self.controller.slashMenu.visible = false
                    }
                case "foldStateChanged":
                    if let foldState = body["foldState"] as? [String: Any] {
                        NoteFoldStateStore.save(foldState, forKey: self.controller.currentNoteKey)
                    }
                case "findStateChanged":
                    let total = body["total"] as? Int ?? 0
                    let current = body["current"] as? Int ?? -1
                    let next = EditorFindState(totalMatches: total, currentIndex: current)
                    if self.controller.findState != next {
                        self.controller.findState = next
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
