import Foundation

private let tb = TestBed("HistoryDateFormatTests.swift")

// 历史截图窗口时间显示：日期 + 时分秒（yyyy-MM-dd HH:mm:ss）、固定 POSIX 区域 / 公历、按注入时区断言

func runHistoryDateFormatTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let utc = TimeZone(identifier: "UTC")!
    let shanghai = TimeZone(identifier: "Asia/Shanghai")!
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utc
    func instant(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day,
                                           hour: hour, minute: minute, second: second))!
    }

    // MARK: 1) 基本格式：日期 + 时分秒（不足两位补零）

    tb.expectEqual(HistoryDateFormat.timestamp(instant(2026, 12, 30, 13, 47, 34), timeZone: utc),
                   "2026-12-30 13:47:34", "日期 + 时分秒")
    tb.expectEqual(HistoryDateFormat.timestamp(instant(2026, 1, 5, 9, 3, 7), timeZone: utc),
                   "2026-01-05 09:03:07", "月 / 日 / 时 / 分 / 秒补零")
    tb.expectEqual(HistoryDateFormat.timestamp(instant(2026, 12, 30, 0, 0, 0), timeZone: utc),
                   "2026-12-30 00:00:00", "零点")
    tb.expectEqual(HistoryDateFormat.timestamp(instant(2026, 12, 30, 23, 59, 59), timeZone: utc),
                   "2026-12-30 23:59:59", "23:59:59")
    tb.expectEqual(HistoryDateFormat.timestamp(instant(2026, 2, 28, 12, 0, 0), timeZone: utc),
                   "2026-02-28 12:00:00", "2 月末")

    // MARK: 2) 跨天 / 跨年 / 去年 / 闰日都带完整日期与年份

    tb.expectEqual(HistoryDateFormat.timestamp(instant(2025, 12, 31, 23, 59, 59), timeZone: utc),
                   "2025-12-31 23:59:59", "去年最后一秒显示去年日期")
    tb.expectEqual(HistoryDateFormat.timestamp(instant(2026, 1, 1, 0, 0, 1), timeZone: utc),
                   "2026-01-01 00:00:01", "跨天后显示新年日期")
    tb.expectEqual(HistoryDateFormat.timestamp(instant(2025, 12, 29, 8, 30, 0), timeZone: utc),
                   "2025-12-29 08:30:00", "去年同日不省略年份")
    tb.expectEqual(HistoryDateFormat.timestamp(instant(2024, 2, 29, 6, 5, 4), timeZone: utc),
                   "2024-02-29 06:05:04", "闰日")

    // MARK: 3) 时区：同一时刻在不同时区可能落在不同日期（默认跟随当前时区，可注入）

    let instantUTC = instant(2026, 12, 30, 17, 30, 0)       // UTC 17:30 = 上海次日 01:30
    tb.expectEqual(HistoryDateFormat.timestamp(instantUTC, timeZone: utc),
                   "2026-12-30 17:30:00", "UTC 显示")
    tb.expectEqual(HistoryDateFormat.timestamp(instantUTC, timeZone: shanghai),
                   "2026-12-31 01:30:00", "上海时区跨到次日")
    tb.expectEqual(HistoryDateFormat.timestamp(instantUTC), HistoryDateFormat.timestamp(instantUTC, timeZone: .current),
                   "不传时区 → 跟随当前时区")

    // MARK: 4) 固定 POSIX 区域 + 公历：输出纯 ASCII 数字与分隔符，字母不会被本地化

    let text = HistoryDateFormat.timestamp(instant(2026, 12, 30, 13, 47, 34), timeZone: utc)
    tb.expect(text.unicodeScalars.allSatisfy { $0.isASCII }, "只含 ASCII 数字 / 分隔符（不受系统语言影响）")
    tb.expectEqual(text.count, 19, "yyyy-MM-dd HH:mm:ss 共 19 个字符")

    // MARK: 5) 历史窗口网格卡片说明行（时间带日期 + 像素尺寸）

    tb.expectEqual(HistoryDateFormat.caption(instant(2026, 12, 30, 13, 47, 34),
                                             pixelWidth: 4096, pixelHeight: 2304, timeZone: utc),
                   "2026-12-30 13:47:34 · 4096×2304", "卡片说明行：日期时间 · 像素尺寸")
    tb.expectEqual(HistoryDateFormat.caption(instant(2025, 12, 31, 23, 59, 59),
                                             pixelWidth: 1200, pixelHeight: 800, timeZone: utc),
                   "2025-12-31 23:59:59 · 1200×800", "去年条目也显示完整日期")
    let caption = HistoryDateFormat.caption(instant(2026, 1, 5, 9, 3, 7),
                                            pixelWidth: 1920, pixelHeight: 1080, timeZone: utc)
    tb.expect(caption.contains("2026-01-05 09:03:07"), "说明行含日期部分")
    tb.expect(caption.contains("1920×1080"), "说明行含像素尺寸")

    if tb.failures == 0 {
        print("✅ 历史窗口日期时间格式 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 历史窗口日期时间格式 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
