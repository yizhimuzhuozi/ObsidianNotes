import Foundation

/// 极简中英双语本地化工具：支持跟随系统语言或在菜单中即时切换中/英文（支持 `--lang en` / `--lang zh` 预览覆盖）
enum L10n {
    static let languageDefaultsKey = "ObsidianNotes.language.v1"

    static var isChinese: Bool {
        if let idx = CommandLine.arguments.firstIndex(of: "--lang"),
           idx + 1 < CommandLine.arguments.count {
            return CommandLine.arguments[idx + 1].lowercased().hasPrefix("zh")
        }
        if let saved = UserDefaults.standard.string(forKey: languageDefaultsKey) {
            if saved == "zh" { return true }
            if saved == "en" { return false }
        }
        let preferred = Locale.preferredLanguages.first?.lowercased() ?? ""
        return preferred.hasPrefix("zh")
    }

    static var languageCode: String {
        isChinese ? "zh" : "en"
    }

    static func t(_ zh: String, _ en: String) -> String {
        isChinese ? zh : en
    }
}
