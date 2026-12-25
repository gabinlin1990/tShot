import Foundation

// 翻译能力层的数据模型：纯 Swift / Foundation，不出现 Translation、SwiftUI、AppKit 类型。
// UI 和测试只跟这里的数据打交道，换引擎（系统 Translation / 未来内置模型 / mock）时它们不用改。

/// 支持翻译的语种（rawValue 即 Translation 框架 / BCP-47 的语言标识）
enum TranslationLanguage: String, CaseIterable, Equatable, Hashable, Sendable {
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case english = "en"
    case japanese = "ja"
    case korean = "ko"

    /// 语种自称（语言选择器惯例：各语言用自身写法，不随界面语言变）
    var displayName: String {
        switch self {
        case .simplifiedChinese: return "简体中文"
        case .traditionalChinese: return "繁體中文"
        case .english: return "English"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        }
    }

    /// 从系统语种标识（NLLanguage / Locale.Language 的 "zh-Hans"、"zh-Hant-TW"、"en-US" 等）归一到支持列表
    init?(identifier: String) {
        let lower = identifier.lowercased()
        if lower.hasPrefix("zh-hant") || lower.hasPrefix("zh-tw") || lower.hasPrefix("zh-hk") || lower.hasPrefix("zh-mo") {
            self = .traditionalChinese
        } else if lower.hasPrefix("zh") {
            self = .simplifiedChinese
        } else if lower.hasPrefix("en") {
            self = .english
        } else if lower.hasPrefix("ja") {
            self = .japanese
        } else if lower.hasPrefix("ko") {
            self = .korean
        } else {
            return nil
        }
    }
}

/// 翻译方向：源语言 nil = 自动检测
struct TranslationDirection: Equatable, Hashable, Sendable {
    var source: TranslationLanguage?
    var target: TranslationLanguage

    /// 显示文案（自动 → English / 简体中文 → English）
    var displayLabel: String {
        let sourceText = source?.displayName ?? L10n.t("自动", "Auto")
        return "\(sourceText) → \(target.displayName)"
    }
}

/// 某个翻译方向在当前系统上的可用状态（映射 Translation 框架 LanguageAvailability.Status）
enum TranslationAvailability: Equatable, Sendable {
    /// 语言包已下载：可直接离线翻译
    case installed
    /// 系统支持该方向，但语言包未下载（首次翻译时系统会请求下载）
    case supported
    /// 系统不支持该方向 / 语言组合
    case unsupported

    /// 是否可以在浮窗里提供翻译（已安装或可下载）
    var isAvailable: Bool { self != .unsupported }
    /// 点击翻译时是否需要先由系统下载语言包
    var needsDownload: Bool { self == .supported }
}

/// 浮窗翻译方向选择：可选方向列表 + 当前选中方向
struct TranslationDirectionSelection: Equatable, Sendable {
    var directions: [TranslationDirection]
    var selected: TranslationDirection
}

/// 翻译方向策略（纯逻辑）：预设方向、默认方向、按系统可用状态筛选
enum TranslationDirectionPolicy {
    /// 浮窗方向下拉里的预设方向（「自动」+ 中↔外常见方向）
    static let presetDirections: [TranslationDirection] = [
        TranslationDirection(source: nil, target: .simplifiedChinese),
        TranslationDirection(source: nil, target: .english),
        TranslationDirection(source: .simplifiedChinese, target: .english),
        TranslationDirection(source: .english, target: .simplifiedChinese),
        TranslationDirection(source: .simplifiedChinese, target: .japanese),
        TranslationDirection(source: .japanese, target: .simplifiedChinese),
        TranslationDirection(source: .simplifiedChinese, target: .korean),
        TranslationDirection(source: .korean, target: .simplifiedChinese),
        TranslationDirection(source: .traditionalChinese, target: .english),
        TranslationDirection(source: .english, target: .traditionalChinese),
    ]

    /// 按识别文本的语种挑默认方向：中文 → 英文；其它已识别语种 → 简体中文；
    /// 识别不出 → 跟随界面语言（中文界面译成简体中文、英文界面译成 English）
    static func defaultDirection(detectedSource: TranslationLanguage?,
                                 uiLanguage: AppLanguage) -> TranslationDirection {
        switch detectedSource {
        case .some(.simplifiedChinese):
            return TranslationDirection(source: .simplifiedChinese, target: .english)
        case .some(.traditionalChinese):
            return TranslationDirection(source: .traditionalChinese, target: .english)
        case .some(.english):
            return TranslationDirection(source: .english, target: .simplifiedChinese)
        case .some(.japanese):
            return TranslationDirection(source: .japanese, target: .simplifiedChinese)
        case .some(.korean):
            return TranslationDirection(source: .korean, target: .simplifiedChinese)
        case .none:
            let target: TranslationLanguage
            switch uiLanguage {
            case .simplifiedChinese: target = .simplifiedChinese
            case .traditionalChinese: target = .traditionalChinese
            case .japanese: target = .japanese
            case .korean: target = .korean
            default: target = .english
            }
            return TranslationDirection(source: nil, target: target)
        }
    }

    /// 按各方向可用状态筛出浮窗里可选的方向并选出默认项；没有可用方向 → nil（不显示翻译按钮）
    static func selection(statuses: [TranslationDirection: TranslationAvailability],
                          detectedSource: TranslationLanguage?,
                          uiLanguage: AppLanguage,
                          directions: [TranslationDirection] = presetDirections) -> TranslationDirectionSelection? {
        let available = directions.filter { statuses[$0]?.isAvailable == true }
        guard !available.isEmpty else { return nil }
        let preferred = defaultDirection(detectedSource: detectedSource, uiLanguage: uiLanguage)
        let selected = available.contains(preferred) ? preferred : available[0]
        return TranslationDirectionSelection(directions: available, selected: selected)
    }
}

/// 翻译失败原因（面向用户的提示文案）
struct TranslationFailure: Error, Equatable, Sendable, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

extension TranslationFailure {
    /// 系统不支持（macOS 15 以下 / 缺少 Translation 框架）
    static var unsupportedSystem: TranslationFailure {
        TranslationFailure(message: L10n.t(
            "当前系统不支持离线翻译（需要 macOS 15 或更高版本）。",
            "Offline translation is not available on this macOS version (requires macOS 15 or later)."))
    }

    /// 该语言方向不支持
    static var unsupportedDirection: TranslationFailure {
        TranslationFailure(message: L10n.t(
            "系统不支持这个翻译方向。",
            "This translation direction is not supported on this system."))
    }

    /// 语言包未安装（会话无法请求下载时）
    static var languagePackNotInstalled: TranslationFailure {
        TranslationFailure(message: L10n.t(
            "翻译语言包尚未下载，请在系统设置 → 通用 → 语言与地区 → 翻译语言 中下载。",
            "The translation language pack isn’t installed. Download it in System Settings → General → Language & Region → Translation Languages."))
    }

    /// 任务被取消
    static var cancelled: TranslationFailure {
        TranslationFailure(message: L10n.t("翻译已取消。", "Translation was cancelled."))
    }

    /// 其它失败：带上底层描述
    static func failed(_ message: String) -> TranslationFailure {
        TranslationFailure(message: L10n.t("翻译失败：%@", "Translation failed: %@", String(describing: (message))))
    }
}

/// 按行批量翻译的计划与回填（纯逻辑）：
/// OCR 文本是多行的，逐行送翻译（保留换行与空行结构）；某行没有译文时回退原文。
enum TranslationBatchPlanner {
    struct RequestLine: Equatable, Sendable {
        var id: String
        var text: String
    }

    struct Plan: Equatable, Sendable {
        /// 原文按行拆开（空行原样保留）
        var originalLines: [String]
        /// 每行对应的请求 id；空行 / 纯空白行为 nil（不送翻译）
        var lineRequestIDs: [String?]
        var requests: [RequestLine]
    }

    static func plan(for text: String) -> Plan {
        let originalLines = text.components(separatedBy: "\n")
        var lineRequestIDs: [String?] = []
        var requests: [RequestLine] = []
        for (index, line) in originalLines.enumerated() {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else {
                lineRequestIDs.append(nil)
                continue
            }
            let id = "line-\(index)"
            lineRequestIDs.append(id)
            requests.append(RequestLine(id: id, text: line))
        }
        return Plan(originalLines: originalLines, lineRequestIDs: lineRequestIDs, requests: requests)
    }

    /// 按请求 id 取译文回填；缺失或空译文的行回退原文
    static func assemble(plan: Plan, translations: [String: String]) -> String {
        var lines: [String] = []
        lines.reserveCapacity(plan.originalLines.count)
        for (index, original) in plan.originalLines.enumerated() {
            let translated = plan.lineRequestIDs[index].flatMap { translations[$0] }
            if let translated, !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append(translated)
            } else {
                lines.append(original)
            }
        }
        return lines.joined(separator: "\n")
    }
}
