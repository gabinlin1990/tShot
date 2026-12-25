import Foundation

/// OCR 识别语言（BCP-47 / Vision 语言标识）。
/// 覆盖主流语言：中（简 / 繁）/ 英 / 日 / 韩 / 法 / 德 / 西 / 葡 / 意 / 俄 / 阿 / 泰 / 越 / 印尼 / 土 / 荷 / 波 / 乌 / 印地。
/// 低于当前系统 Vision 支持范围的语言由 `effectiveLanguages(requested:supported:)` 自动过滤；
/// 名称用各自语言写，不随界面语言变。
enum OCRLanguage: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case english = "en-US"
    case japanese = "ja-JP"
    case korean = "ko-KR"
    case french = "fr-FR"
    case german = "de-DE"
    case spanish = "es-ES"
    case portuguese = "pt-BR"
    case italian = "it-IT"
    case russian = "ru-RU"
    case arabic = "ar-SA"
    case thai = "th-TH"
    case vietnamese = "vi-VT"
    case indonesian = "id-ID"
    case turkish = "tr-TR"
    case dutch = "nl-NL"
    case polish = "pl-PL"
    case ukrainian = "uk-UA"
    case hindi = "hi-IN"

    /// 各语言自称（下拉 / 复选框展示用）
    var displayName: String {
        switch self {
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
        case .arabic: return "العربية"
        case .thai: return "ไทย"
        case .vietnamese: return "Tiếng Việt"
        case .indonesian: return "Bahasa Indonesia"
        case .turkish: return "Türkçe"
        case .dutch: return "Nederlands"
        case .polish: return "Polski"
        case .ukrainian: return "Українська"
        case .hindi: return "हिन्दी"
        }
    }

    /// 默认识别语言：全部主流语言（由运行时按系统 Vision 支持列表过滤）
    static let defaultIdentifiers: [String] = OCRLanguage.allCases.map(\.rawValue)

    /// 归一化语言标识列表：只保留目录内已知语言、去重，保持目录顺序；空结果回退默认
    static func normalized(_ identifiers: [String]) -> [String] {
        let known = Set(identifiers)
        let filtered = allCases.map(\.rawValue).filter { known.contains($0) }
        return filtered.isEmpty ? defaultIdentifiers : filtered
    }

    /// 传给 Vision 的最终语言列表：与系统支持列表求交集；
    /// 用户选的语言全都不支持时回退英文（再不行取第一个支持语言；支持列表为空则原样传）
    static func effectiveLanguages(requested: [String], supported: [String]) -> [String] {
        let normalized = normalized(requested)
        guard !supported.isEmpty else { return normalized }
        let supportedSet = Set(supported)
        let filtered = normalized.filter { supportedSet.contains($0) }
        if !filtered.isEmpty { return filtered }
        if supportedSet.contains(english.rawValue) { return [english.rawValue] }
        return Array(supported.prefix(1))
    }
}
