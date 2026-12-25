import Foundation

/// App 界面语言设置：跟随系统 / 简体中文 / 繁體中文 / English / 日本語 / 한국어 / Français / Deutsch / Español / Português / Italiano / Русский。
enum AppLanguage: String, CaseIterable {
    case system
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case english = "en"
    case japanese = "ja"
    case korean = "ko"
    case french = "fr"
    case german = "de"
    case spanish = "es"
    case portuguese = "pt-BR"
    case italian = "it"
    case russian = "ru"

    /// 设置窗口下拉里的选项名（语言名称用各自语言写，不随界面语言变）
    var displayName: String {
        switch self {
        case .system: return L10n.t("跟随系统", "Follow System")
        case .simplifiedChinese: return "简体中文"
        case .traditionalChinese: return "繁體中文"
        case .english: return "English"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        case .french: return "Français"
        case .german: return "Deutsch"
        case .spanish: return "Español"
        case .portuguese: return "Português"
        case .italian: return "Italiano"
        case .russian: return "Русский"
        }
    }
}

/// 本地化：中文（简）/ 英文直接写在调用处 `L10n.t("中文", "English")`，
/// 繁体 / 日 / 韩 / 法 / 德 / 西 / 葡 / 意 / 俄 走 `L10nCatalog` 译文表（以英文文案为 key）；
/// 缺少译文时回退英文，不依赖 .strings 资源。
/// 带变量的文案改写成占位符形式 `L10n.t("已保存 %@", "Saved %@", name)`：
/// `%@` 按参数顺序替换，也可用 `%1$@` 指定第几个参数（译文可调整语序）。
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

    /// 当前生效语言："zh-Hans" / "zh-Hant" / "en" / "ja" / "ko" / "fr" / "de" / "es" / "pt-BR" / "it" / "ru"
    static var effectiveLanguage: String {
        resolve(language: language, preferredLanguages: Locale.preferredLanguages)
    }

    /// 纯解析（可单测）：跟随系统时看首选语言；中文区分简繁；
    /// 主流界面语言按首选语种匹配，其余回退英文
    static func resolve(language: AppLanguage, preferredLanguages: [String]) -> String {
        switch language {
        case .system: return resolvePreferred(preferredLanguages)
        default: return language.rawValue
        }
    }

    /// 按系统首选语言挑生效界面语言
    static func resolvePreferred(_ preferredLanguages: [String]) -> String {
        guard let first = preferredLanguages.first?.lowercased(), !first.isEmpty else { return "en" }
        if first.hasPrefix("zh") {
            if first.contains("hant") || first.hasPrefix("zh-tw") || first.hasPrefix("zh-hk") || first.hasPrefix("zh-mo") {
                return "zh-Hant"
            }
            return "zh-Hans"
        }
        if first.hasPrefix("ja") { return "ja" }
        if first.hasPrefix("ko") { return "ko" }
        if first.hasPrefix("fr") { return "fr" }
        if first.hasPrefix("de") { return "de" }
        if first.hasPrefix("es") { return "es" }
        if first.hasPrefix("pt") { return "pt-BR" }
        if first.hasPrefix("it") { return "it" }
        if first.hasPrefix("ru") { return "ru" }
        return "en"
    }

    /// 界面语言的原生显示名（诊断信息等展示用）
    static func languageName(for code: String) -> String {
        switch code {
        case "zh-Hans": return "简体中文"
        case "zh-Hant": return "繁體中文"
        case "en": return "English"
        case "ja": return "日本語"
        case "ko": return "한국어"
        case "fr": return "Français"
        case "de": return "Deutsch"
        case "es": return "Español"
        case "pt-BR": return "Português"
        case "it": return "Italiano"
        case "ru": return "Русский"
        default: return code
        }
    }

    /// 按当前生效语言取文案（可带占位符参数）
    static func t(_ zhHans: String, _ en: String, _ args: String...) -> String {
        localized(zhHans: zhHans, en: en, args: args, code: effectiveLanguage)
    }

    /// 指定语言取文案（单测用，不依赖全局设置）
    static func t(language: AppLanguage, preferredLanguages: [String], _ zhHans: String, _ en: String) -> String {
        localized(zhHans: zhHans, en: en, args: [], code: resolve(language: language, preferredLanguages: preferredLanguages))
    }

    private static func localized(zhHans: String, en: String, args: [String], code: String) -> String {
        let template: String
        if code == "zh-Hans" {
            template = zhHans
        } else if code == "en" {
            template = en
        } else {
            let key = zhHans + "\u{1F}" + en
            template = L10nCatalog.translation(for: key, language: code) ?? en
        }
        guard !args.isEmpty else { return template }
        return format(template, arguments: args)
    }

    /// 占位符替换：`%@` 按出现顺序取参数；`%1$@` / `%2$@` 指定第 N 个参数（从 1 起）；其它 `%` 原样保留
    static func format(_ template: String, arguments: [String]) -> String {
        guard !arguments.isEmpty else { return template }
        var output = ""
        var sequential = 0
        var index = template.startIndex
        while index < template.endIndex {
            let ch = template[index]
            guard ch == "%" else {
                output.append(ch)
                index = template.index(after: index)
                continue
            }
            let next = template.index(after: index)
            if next < template.endIndex, template[next] == "@" {
                if sequential < arguments.count {
                    output += arguments[sequential]
                    sequential += 1
                } else {
                    output += "%@"
                }
                index = template.index(after: next)
                continue
            }
            var cursor = next
            var digits = ""
            while cursor < template.endIndex, template[cursor].isNumber {
                digits.append(template[cursor])
                cursor = template.index(after: cursor)
            }
            if !digits.isEmpty, cursor < template.endIndex, template[cursor] == "$" {
                let dollarNext = template.index(after: cursor)
                if dollarNext < template.endIndex, template[dollarNext] == "@" {
                    if let position = Int(digits), position >= 1, position <= arguments.count {
                        output += arguments[position - 1]
                    } else {
                        output += "%\(digits)$@"
                    }
                    index = template.index(after: dollarNext)
                    continue
                }
            }
            output.append(ch)
            index = next
        }
        return output
    }
}
