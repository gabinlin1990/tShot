import Foundation

/// 历史截图窗口里条目时间的显示格式：日期 + 时分秒（`yyyy-MM-dd HH:mm:ss`，例如 `2026-12-30 13:47:34`）。
///
/// 与截图文件名（`yyyy-MM-dd HH.mm.ss`）、水印（`yyyy-MM-dd` / `HH:mm`）同一套写法：固定 `en_US_POSIX`
/// 区域 + 公历，不受系统语言 / 日历（佛历、和历等）影响，各语言下都是同一串可直接比较的数字；
/// 目前 / 今年 / 去年都完整显示日期与年份（跨天、跨年的旧截图一眼能分清是哪天）。
/// 时区默认跟随系统当前时区，可注入便于单测。
enum HistoryDateFormat {
    /// 时间戳文字：`yyyy-MM-dd HH:mm:ss`
    static func timestamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        makeFormatter(timeZone: timeZone).string(from: date)
    }

    /// 历史窗口网格卡片的说明行：`2026-12-30 13:47:34 · 4096×2304`
    static func caption(_ date: Date, pixelWidth: Int, pixelHeight: Int, timeZone: TimeZone = .current) -> String {
        "\(timestamp(date, timeZone: timeZone)) · \(pixelWidth)×\(pixelHeight)"
    }

    private static func makeFormatter(timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }
}
