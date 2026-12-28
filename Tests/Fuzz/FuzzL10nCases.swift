import Foundation

// 本地化（L10n）的随机 fuzz：占位符替换、9 份译文表、语言解析。
//
// 占位符替换没有「另一个真实实现」可比，所以这里按 `L10n.format` 文档口径
// （`%@` 顺序取参数、`%N$@` 取第 N 个参数、其它 `%` 原样保留）写了一份**对拍参考实现**，
// 随机模板逐条对拍；模板里塞满不完整占位符、超大序号、非 ASCII 数字等各种畸形写法。

enum FuzzL10nCases {
    static let all: [FuzzCase] = [format, catalog, resolve]

    // MARK: - 占位符替换

    private static let format = FuzzCase(
        name: "l10n.format",
        summary: "L10n.format：随机模板 × 随机参数，与文档口径的参考实现对拍"
    ) { rng, report in
        let tokens = ["%@", "%@", "%1$@", "%2$@", "%0$@", "%3$@", "%", "%%", "%d", "%1", "%1$",
                      "%$@", "%s", "abc", "中文", " ", "🙂", "\n", "%99999999999999999999$@",
                      "%١$@", "%１$@", "%10$@", "%", "@", "$@", "%1$@"]
        let template = (0..<rng.int(0...8)).map { _ in rng.pick(tokens) }.joined()
        let argumentCount = rng.int(0...4)
        let arguments = (0..<argumentCount).map { index in
            // 参数里不放 `%@`：下面的「不该残留占位符」断言只看模板替换，参数自带的 `%` 会干扰
            rng.chance(0.2) ? "" : "ARG\(index)"
        }

        let actual = L10n.format(template, arguments: arguments)
        let expected = referenceFormat(template, arguments: arguments)
        report.expect(actual == expected,
                      "format 结果与文档口径不一致：template=「\(template)」 args=\(arguments) 实际「\(actual)」 期望「\(expected)」")

        // 没参数时原样返回（不做任何替换）
        if arguments.isEmpty {
            report.expect(actual == template, "无参数时必须原样返回：「\(template)」→「\(actual)」")
        }
        // 占位符数量与原文一致：模板里所有 `%@` 都被吃掉时，结果里不该再有 `%@`
        // （除非参数不够 —— 那时文档要求原样保留 `%@`）
        let sequential = sequentialPlaceholderCount(template)
        if arguments.count >= sequential && sequential > 0 {
            report.expect(!actual.contains("%@"),
                          "参数够用时不该残留 `%@`：template=「\(template)」 args=\(arguments) →「\(actual)」")
        }
        // 输出长度必须收得住（每个占位符最多换成最长的那个参数，不该指数级膨胀）
        let longestArgument = arguments.map(\.count).max() ?? 0
        report.expect(actual.count <= max(template.count, 1) * (longestArgument + 1),
                      "输出异常变长：template=「\(template)」 args=\(arguments) →「\(actual)」")
    }

    // MARK: - 9 份译文表

    /// 契约（与既有 L10nTooltipTests 同口径，这里改成随机抽查）：
    /// 每条译文非空、占位符数量与英文一致；按占位符数量喂参数后不该残留 `%@`。
    private static let catalog = FuzzCase(
        name: "l10n.catalog",
        summary: "L10nCatalog：随机抽查语言 × key，译文非空、占位符数量一致、喂参数后不残留占位符"
    ) { rng, report in
        let language = rng.pick(L10nCatalog.languages)
        let keys = L10nCatalog.keys(for: language)
        guard !keys.isEmpty else {
            report.expect(false, "\(language) 译文表是空的")
            return
        }
        let key = rng.pick(keys)
        let parts = key.components(separatedBy: "\u{1F}")
        report.expect(parts.count == 2, "译文 key 应该由「中文 + U+001F + English」组成：\(key)")
        let zhHans = parts.first ?? ""
        let english = parts.last ?? ""

        guard let translation = L10nCatalog.translation(for: key, language: language) else {
            report.expect(false, "\(language) 缺译文：\(key)")
            return
        }
        report.expect(!translation.isEmpty, "\(language) 译文是空串：\(key)")

        // 占位符数量与英文一致（`@` 在文案里只可能来自占位符）
        let englishAt = english.filter { $0 == "@" }.count
        let translationAt = translation.filter { $0 == "@" }.count
        report.expect(englishAt == translationAt,
                      "\(language) 占位符数量与英文不一致：key=\(key) 英文 \(englishAt) 个 / 译文 \(translationAt) 个（\(translation)）")

        // 按占位符数量喂参数：结果里不该残留 `%@` / `%N$@`
        let arguments = (0..<englishAt).map { index in "V\(index)" }
        let filled = L10n.format(translation, arguments: arguments)
        report.expect(filled == referenceFormat(translation, arguments: arguments),
                      "\(language) 译文占位符替换与文档口径不一致：\(translation)")
        if englishAt > 0 {
            report.expect(!filled.contains("%@") && !filled.contains("$@"),
                          "\(language) 译文喂满参数后仍残留占位符：key=\(key) →「\(filled)」")
            for argument in arguments {
                report.expect(filled.contains(argument),
                              "\(language) 译文丢了参数 \(argument)：key=\(key) →「\(filled)」")
            }
        }

        // 走公开取文案入口（指定语言）应拿到同一份译文
        let viaAPI = L10n.t(language: .system, preferredLanguages: [language], zhHans, english)
        report.expect(viaAPI == translation,
                      "\(language) 通过 L10n.t 取到的文案与译文表不一致：\(viaAPI) vs \(translation)（key=\(key)）")
    }

    // MARK: - 语言解析

    /// 契约：`L10n.resolve` 任何首选语言数组都只能解析成 11 种受支持代码之一，且不回退崩溃。
    private static let resolve = FuzzCase(
        name: "l10n.resolve",
        summary: "L10n.resolve：随机首选语言列表永远解析成受支持的界面语言代码"
    ) { rng, report in
        let supported: Set<String> = ["zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de", "es",
                                      "pt-BR", "it", "ru"]
        let samples = ["zh-Hans-CN", "zh-Hant-TW", "zh-HK", "zh-MO", "zh", "ZH-hans", "zh-HANT",
                       "en-US", "en", "ja-JP", "ko-KR", "fr-FR", "de-DE", "es-ES", "pt-BR", "pt-PT",
                       "it-IT", "ru-RU", "ar-SA", "xx", "", "  ", "\u{1F600}", "zh-", "-zh",
                       "zh-Hant-HK", "pt", "PT-br", "ja", "klingon"]
        let preferredLanguages = (0..<rng.int(0...4)).map { _ in rng.pick(samples) }

        let resolved = L10n.resolve(language: .system, preferredLanguages: preferredLanguages)
        report.expect(supported.contains(resolved),
                      "解析出不受支持的界面语言：\(preferredLanguages) → \(resolved)")

        // 显式指定语言时不看系统首选语言
        let explicit = rng.pick(AppLanguage.allCases.filter { $0 != .system })
        report.expect(L10n.resolve(language: explicit, preferredLanguages: preferredLanguages) == explicit.rawValue,
                      "显式语言 \(explicit.rawValue) 被系统首选语言 \(preferredLanguages) 影响了")

        // 语言原生名称：非空；认不出的代码原样返回
        let name = L10n.languageName(for: resolved)
        report.expect(!name.isEmpty, "界面语言显示名为空：\(resolved)")
        let unknown = rng.string(8)
        report.expect(L10n.languageName(for: unknown) == unknown,
                      "未知语言代码应原样返回：\(unknown) → \(L10n.languageName(for: unknown))")
    }

    // MARK: - 参考实现（按 `L10n.format` 的文档口径重写，用来对拍）

    private static func referenceFormat(_ template: String, arguments: [String]) -> String {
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

    /// 模板里顺序占位符 `%@` 的个数
    private static func sequentialPlaceholderCount(_ template: String) -> Int {
        var count = 0
        var index = template.startIndex
        while index < template.endIndex {
            let ch = template[index]
            index = template.index(after: index)
            guard ch == "%", index < template.endIndex, template[index] == "@" else { continue }
            count += 1
            index = template.index(after: index)
        }
        return count
    }
}
