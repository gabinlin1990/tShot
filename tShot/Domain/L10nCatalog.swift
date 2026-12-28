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

    /// 已解码的译文表（按需懒解码：界面一次只用一种语言，9 张表全解出来常驻没意义）
    private static let lock = NSLock()
    private static var decoded: [String: [String: String]] = [:]

    /// 取某语言的译文表：没有解码过就现解（`rawTables` 里的 JSON 字符串本身是编译期常量，不额外占堆）
    private static func table(for language: String) -> [String: String]? {
        lock.lock()
        if let cached = decoded[language] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        // 解码放在锁外：首次用到某语言可能要解上千条，不阻塞别的语言的查询
        // （两个线程同时首次请求同一语言时各解一份，结果一致，后落缓存的覆盖先落的那份）
        guard let json = rawTables[language],
              let data = json.data(using: .utf8),
              let table = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
        lock.lock()
        decoded[language] = table
        lock.unlock()
        return table
    }

    /// 取某条文案在指定语言下的译文；没有该语言 / 该 key → nil（调用方回退英文）
    static func translation(for key: String, language: String) -> String? {
        table(for: language)?[key]
    }

    /// 某语言已加载的译文条数（单测 / 诊断用）
    static func keyCount(for language: String) -> Int {
        table(for: language)?.count ?? 0
    }

    /// 某语言全部 key（单测校验覆盖 / 占位符用）
    static func keys(for language: String) -> [String] {
        Array((table(for: language) ?? [:]).keys)
    }
}
