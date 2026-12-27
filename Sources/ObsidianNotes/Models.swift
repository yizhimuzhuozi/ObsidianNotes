import Foundation
import Carbon

struct PinnedNote: Identifiable, Codable, Equatable, Hashable {
    let id: UUID
    var path: String
    var bookmarkData: Data?
    var addedAt: Date
    var isPinnedTop: Bool?

    init(id: UUID = UUID(), url: URL, bookmarkData: Data? = nil, addedAt: Date = Date(), isPinnedTop: Bool = true) {
        self.id = id
        self.path = url.path
        self.bookmarkData = bookmarkData
        self.addedAt = addedAt
        self.isPinnedTop = isPinnedTop
    }

    var pinnedToTop: Bool {
        isPinnedTop ?? true
    }

    var fileURL: URL {
        if let bookmarkData {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                return resolved
            }
        }
        return URL(fileURLWithPath: path)
    }

    var displayTitle: String {
        let name = fileURL.deletingPathExtension().lastPathComponent
        return name.isEmpty ? fileURL.lastPathComponent : name
    }

    var folderHint: String {
        let parent = fileURL.deletingLastPathComponent().lastPathComponent
        return parent.isEmpty ? fileURL.path : parent
    }

    var existsOnDisk: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    /// 读取笔记的简洁元信息（字符数与相对修改时间，供列表副标题展示）
    func loadMetaInfo() -> (charCount: Int, relativeTime: String) {
        let url = fileURL
        let raw = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let charCount = raw.replacingOccurrences(of: "\n", with: "").count

        var rel = L10n.t("刚刚", "Just now")
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let modDate = attrs[.modificationDate] as? Date {
            let cal = Calendar.current
            if cal.isDateInToday(modDate) {
                let fmt = DateFormatter()
                fmt.dateFormat = "HH:mm"
                let timeStr = fmt.string(from: modDate)
                rel = L10n.t("今天 \(timeStr)", "Today \(timeStr)")
            } else if cal.isDateInYesterday(modDate) {
                rel = L10n.t("昨天", "Yesterday")
            } else {
                let fmt = DateFormatter()
                fmt.dateFormat = "MM-dd"
                rel = fmt.string(from: modDate)
            }
        }
        return (charCount, rel)
    }
}

struct EditorSelectionState: Equatable {
    var h1 = false
    var h2 = false
    var h3 = false
    var bold = false
    var italic = false
    var strike = false
    var underline = false
    var code = false
    var codeBlock = false
    var blockquote = false
    var link = false
    var linkHref = ""
    var taskList = false
    var bulletList = false
    var orderedList = false

    static func from(dict: [String: Any]) -> EditorSelectionState {
        EditorSelectionState(
            h1: dict["h1"] as? Bool ?? false,
            h2: dict["h2"] as? Bool ?? false,
            h3: dict["h3"] as? Bool ?? false,
            bold: dict["bold"] as? Bool ?? false,
            italic: dict["italic"] as? Bool ?? false,
            strike: dict["strike"] as? Bool ?? false,
            underline: dict["underline"] as? Bool ?? false,
            code: dict["code"] as? Bool ?? false,
            codeBlock: dict["codeBlock"] as? Bool ?? false,
            blockquote: dict["blockquote"] as? Bool ?? false,
            link: dict["link"] as? Bool ?? false,
            linkHref: dict["linkHref"] as? String ?? "",
            taskList: dict["taskList"] as? Bool ?? false,
            bulletList: dict["bulletList"] as? Bool ?? false,
            orderedList: dict["orderedList"] as? Bool ?? false
        )
    }

    var hasHeading: Bool { h1 || h2 || h3 }
    var hasTextStyle: Bool { bold || italic || strike || underline }
    var hasList: Bool { taskList || bulletList || orderedList }
}

enum AppAppearance: String, Codable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return L10n.t("跟随系统", "System")
        case .light: return L10n.t("浅色", "Light")
        case .dark: return L10n.t("深色", "Dark")
        }
    }
}

enum AppLanguage: String, Codable, CaseIterable, Identifiable {
    case system
    case zh
    case en

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return L10n.t("跟随系统", "System")
        case .zh: return "简体中文"
        case .en: return "English"
        }
    }
}

enum AppFontScale: Int, Codable, CaseIterable, Identifiable {
    case scale100 = 100
    case scale120 = 120
    case scale150 = 150

    var id: Int { rawValue }

    var label: String { "\(rawValue)%" }

    var factor: Double { Double(rawValue) / 100.0 }
}

struct HotkeyConfig: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32 // Carbon modifier flags

    /// 默认快捷键：⌥ + N
    static let defaultConfig = HotkeyConfig(
        keyCode: UInt32(kVK_ANSI_N),
        modifiers: UInt32(optionKey)
    )

    var displayString: String {
        var parts: [String] = []
        if modifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
        if modifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
        if modifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
        if modifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }
        parts.append(Self.keyCodeToString(keyCode))
        return parts.joined()
    }

    static func keyCodeToString(_ keyCode: UInt32) -> String {
        let map: [Int: String] = [
            kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D",
            kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H",
            kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
            kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P",
            kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
            kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
            kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
            kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
            kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7",
            kVK_ANSI_8: "8", kVK_ANSI_9: "9",
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥",
            kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=",
            kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
            kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'",
            kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/",
            kVK_ANSI_Grave: "`"
        ]
        return map[Int(keyCode)] ?? "Key(\(keyCode))"
    }
}
