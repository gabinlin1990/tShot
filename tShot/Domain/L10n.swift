import Foundation

/// App 界面语言设置：跟随系统 / 简体中文 / English（目前仅支持中英两种文案）。
enum AppLanguage: String, CaseIterable {
    case system
    case simplifiedChinese = "zh-Hans"
    case english = "en"

    /// 设置窗口下拉里的选项名（语言名称用各自语言写，不随界面语言变）
    var displayName: String {
        switch self {
        case .system: return L10n.t("跟随系统", "Follow System")
        case .simplifiedChinese: return "简体中文"
        case .english: return "English"
        }
    }
}

/// 极简本地化：中/英两份文案直接写在调用处 `L10n.t("中文", "English")`，不依赖 .strings 资源；
/// 语言存 UserDefaults，切换后发通知，让菜单 / 设置窗口刷新文案。
enum L10n {
    static let defaultsKey = "tShot.language"
    static let didChangeNotification = Notification.Name("tShot.languageDidChange")

    /// 用户选择的语言（默认跟随系统）
    static var language: AppLanguage {
        get { AppLanguage(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .system }
        set {
            let old = UserDefaults.standard.string(forKey: defaultsKey) ?? AppLanguage.system.rawValue
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
            if old != newValue.rawValue {
                NotificationCenter.default.post(name: didChangeNotification, object: nil)
            }
        }
    }

    /// 当前生效语言："zh-Hans" / "en"
    static var effectiveLanguage: String {
        resolve(language: language, preferredLanguages: Locale.preferredLanguages)
    }

    /// 纯解析（可单测）：跟随系统时看首选语言，zh* → 中文，其余 → 英文
    static func resolve(language: AppLanguage, preferredLanguages: [String]) -> String {
        switch language {
        case .simplifiedChinese: return "zh-Hans"
        case .english: return "en"
        case .system:
            let first = preferredLanguages.first?.lowercased() ?? "en"
            return first.hasPrefix("zh") ? "zh-Hans" : "en"
        }
    }

    /// 按当前生效语言取文案
    static func t(_ zhHans: String, _ en: String) -> String {
        effectiveLanguage == "en" ? en : zhHans
    }

    /// 指定语言取文案（单测用，不依赖全局设置）
    static func t(language: AppLanguage, preferredLanguages: [String], _ zhHans: String, _ en: String) -> String {
        resolve(language: language, preferredLanguages: preferredLanguages) == "en" ? en : zhHans
    }
}
