import Foundation

/// 截图命名的**占位符上下文**（`{app}` / `{title}` / `{seq}` 的来源）。
/// 纯数据，可单测；真正的取值在 `CaptureNamingContext`（截图流程里调）。
struct FileNameContext: Equatable, Sendable, Codable {
    /// 截图前的前台 App 名（`{app}`）
    var appName: String = ""
    /// 该 App 最前面的窗口标题（`{title}`，取不到就是空串）
    var windowTitle: String = ""
    /// 本次运行内的截图序号（`{seq}`，从 1 开始）
    var sequence: Int = 1

    static let empty = FileNameContext()

    /// 保留原有逐字段默认值写法（`FileNameContext(sequence: 2)` 等）
    init(appName: String = "", windowTitle: String = "", sequence: Int = 1) {
        self.appName = appName
        self.windowTitle = windowTitle
        self.sequence = sequence
    }

    private enum CodingKeys: String, CodingKey {
        case appName, windowTitle, sequence
    }

    /// 宽松解码：缺字段 / 坏类型一律回退默认（老索引 / 老快照兼容），序号钳到 >= 1
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        appName = (try? container.decode(String.self, forKey: .appName)) ?? ""
        windowTitle = (try? container.decode(String.self, forKey: .windowTitle)) ?? ""
        sequence = max(1, (try? container.decode(Int.self, forKey: .sequence)) ?? 1)
    }
}

/// 截图文件名模板：占位符解析 / 渲染 / 非法字符清洗 / 回退默认。
///
/// 默认模板固定为 `tShot {datetime}` —— 渲染结果与旧版硬编码的
/// `tShot yyyy-MM-dd HH.mm.ss` **逐字节一致**（所以没配模板时行为不变）。
///
/// 支持的占位符（大小写不敏感，未知占位符按字面保留）：
/// - `{date}`     → `yyyy-MM-dd`（固定 POSIX 区域，不受系统语言影响）
/// - `{time}`     → `HH.mm.ss`（用点分隔，避免文件名里出现冒号）
/// - `{datetime}` → `yyyy-MM-dd HH.mm.ss`（默认模板用）
/// - `{app}`      → 截图前的前台 App 名
/// - `{title}`    → 该 App 最前面的窗口标题（取不到 → 空串）
/// - `{seq}`      → 本次运行内第几张截图（1 开始）
///
/// 同名的 `-2` / `-3` 去重由 `ScreenshotOutput.uniqueFileName` 负责，不在这里做。
enum FileNameTemplate {
    /// 默认模板（= 旧版硬编码命名）
    static let defaultTemplate = "tShot {datetime}"

    /// 支持的占位符名字（文档 / 设置页 hint / 测试共用）
    static let placeholders = ["datetime", "date", "time", "app", "title", "seq"]

    /// 文件名主干（不含扩展名）的 UTF-8 字节上限：单个文件名上限 255 字节，
    /// 留出扩展名与 `-2` / `-3` 去重后缀的余量
    static let maxStemBytes = 200

    /// 设置页里说明占位符的示例（中文 / 英文）
    static func placeholdersHint() -> String {
        L10n.t(
            "占位符：{datetime} 日期时间（默认）· {date} 日期 · {time} 时间 · {app} 前台 App · {title} 窗口标题 · {seq} 本次运行第 N 张。留空用默认；斜杠 / 冒号自动换成 -。",
            "Placeholders: {datetime} date+time (default) · {date} date · {time} time · {app} front app · {title} window title · {seq} Nth capture this run. Leave empty for the default; / and : become -."
        )
    }

    // MARK: - 规范化

    /// 规范化用户配置的模板：去首尾空白；空串 / 纯空白 → nil（用默认模板）
    static func normalized(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - 渲染

    /// 渲染文件名主干（不含扩展名）。
    /// - 模板为空 → 用默认模板
    /// - 未知占位符 / 未闭合的 `{` → 按字面保留
    /// - 渲染结果为空（占位符全取不到 / 全是分隔符）→ 回退默认模板
    static func render(_ template: String?,
                       date: Date = Date(),
                       timeZone: TimeZone = .current,
                       context: FileNameContext = .empty) -> String {
        let chosen = normalized(template) ?? defaultTemplate
        let rendered = limited(sanitize(expand(chosen, date: date, timeZone: timeZone, context: context)))
        // 渲染结果为空 / 只剩分隔符（如模板全是 "///"）→ 回退默认模板
        let meaningful = rendered.unicodeScalars.contains {
            !CharacterSet(charactersIn: "-_ ").contains($0)
        }
        guard meaningful else {
            let fallback = limited(sanitize(expand(defaultTemplate, date: date, timeZone: timeZone,
                                                   context: context)))
            return fallback.isEmpty ? "tShot" : fallback
        }
        return rendered
    }

    /// 渲染完整文件名（主干 + `.扩展名`）
    static func fileName(_ template: String?,
                         format: ImageFormat,
                         date: Date = Date(),
                         timeZone: TimeZone = .current,
                         context: FileNameContext = .empty) -> String {
        "\(render(template, date: date, timeZone: timeZone, context: context)).\(format.fileExtension)"
    }

    /// 逐个占位符替换（不做清洗，清洗在 `render` 里统一做）
    private static func expand(_ template: String,
                               date: Date,
                               timeZone: TimeZone,
                               context: FileNameContext) -> String {
        let scalars = Array(template.unicodeScalars)
        var out = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            guard scalar == "{" else {
                out.append(scalar)
                index += 1
                continue
            }
            // 找配对的 `}`（找不到就当字面 `{`）
            var end = index + 1
            while end < scalars.count, scalars[end] != "}" { end += 1 }
            guard end < scalars.count else {
                out.append(scalar)
                index += 1
                continue
            }
            let rawName = String(String.UnicodeScalarView(scalars[(index + 1)..<end]))
            if let value = value(for: rawName.trimmingCharacters(in: .whitespaces).lowercased(),
                                 date: date, timeZone: timeZone, context: context) {
                out.append(contentsOf: value.unicodeScalars)
            } else {
                // 未知占位符：原样保留（含花括号）
                out.append(contentsOf: scalars[index...end])
            }
            index = end + 1
        }
        return String(out)
    }

    /// 单个占位符的取值；nil = 不认识的占位符
    private static func value(for name: String,
                              date: Date,
                              timeZone: TimeZone,
                              context: FileNameContext) -> String? {
        switch name {
        case "date": return format(date, pattern: "yyyy-MM-dd", timeZone: timeZone)
        case "time": return format(date, pattern: "HH.mm.ss", timeZone: timeZone)
        case "datetime": return format(date, pattern: "yyyy-MM-dd HH.mm.ss", timeZone: timeZone)
        case "app": return sanitize(context.appName)
        case "title": return sanitize(context.windowTitle)
        case "seq": return String(max(context.sequence, 1))
        default: return nil
        }
    }

    /// 固定 POSIX 区域（不受系统语言 / 日历影响），时区由参数给定（便于单测）
    static func format(_ date: Date, pattern: String, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = pattern
        formatter.timeZone = timeZone
        return formatter.string(from: date)
    }

    // MARK: - 清洗

    /// 文件名清洗：路径分隔符 / 冒号换成 `-`，控制字符与换行折成空格，连续空白并成一个，去首尾空白。
    /// macOS 里 `/` 与 `:` 在 Finder 里会互相转换，用户从窗口标题 / 模板里带进来时统一清掉。
    static func sanitize(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var lastWasSpace = false
        for scalar in text.unicodeScalars {
            switch scalar {
            case "/", ":", "／", "：":
                out.append("-")
                lastWasSpace = false
            case "\t", "\n", "\r", "\u{0B}", "\u{0C}", " ", "\u{3000}":
                if !lastWasSpace { out.append(" ") }
                lastWasSpace = true
            default:
                if scalar.properties.generalCategory == .control {
                    if !lastWasSpace { out.append(" ") }
                    lastWasSpace = true
                } else {
                    out.append(scalar)
                    lastWasSpace = false
                }
            }
        }
        return String(out).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 按字节数截断（不切坏多字节字符），截断后再去掉尾部空白
    static func limited(_ stem: String, maxBytes: Int = maxStemBytes) -> String {
        guard maxBytes > 0 else { return "" }
        let trimmed = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count > maxBytes else { return trimmed }
        var result = ""
        var used = 0
        for character in trimmed {
            let size = String(character).utf8.count
            if used + size > maxBytes { break }
            result.append(character)
            used += size
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
