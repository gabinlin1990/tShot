import Foundation

/// 多语言译文表：以 `简体中文 + U+001F + English` 为 key（同一英文在不同中文语境下可区分），
/// 每种语言一个 JSON 字符串表（生成文件 `L10nCatalog<Lang>.swift`）。
/// 缺译文时调用方回退英文；目前支持 9 种新增界面语言（繁體中文 / 日本語 / 한국어 / Français /
/// Deutsch / Español / Português / Italiano / Русский）。
enum L10nCatalog {
    /// 新增界面语言代码（与 `L10n.effectiveLanguage` 一致）
    static let languages: [String] = ["zh-Hant", "ja", "ko", "fr", "de", "es", "pt-BR", "it", "ru"]

    private static let rawTables: [String: String] = [
        "zh-Hant": L10nCatalogZhHant.json,
        "ja": L10nCatalogJa.json,
        "ko": L10nCatalogKo.json,
        "fr": L10nCatalogFr.json,
        "de": L10nCatalogDe.json,
        "es": L10nCatalogEs.json,
        "pt-BR": L10nCatalogPtBR.json,
        "it": L10nCatalogIt.json,
        "ru": L10nCatalogRu.json
    ]

    private static let tables: [String: [String: String]] = {
        var result: [String: [String: String]] = [:]
        for (code, json) in rawTables {
            if let data = json.data(using: .utf8),
               let table = try? JSONDecoder().decode([String: String].self, from: data) {
                result[code] = table
            }
        }
        return result
    }()

    /// 取某条文案在指定语言下的译文；没有该语言 / 该 key → nil（调用方回退英文）
    static func translation(for key: String, language: String) -> String? {
        tables[language]?[key]
    }

    /// 某语言已加载的译文条数（单测 / 诊断用）
    static func keyCount(for language: String) -> Int {
        tables[language]?.count ?? 0
    }

    /// 某语言全部 key（单测校验覆盖 / 占位符用）
    static func keys(for language: String) -> [String] {
        Array(tables[language]?.keys ?? [:].keys)
    }
}
