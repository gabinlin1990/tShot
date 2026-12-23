import Foundation

private let tb = TestBed("RecordingTrimTests.swift")

// 录后裁剪纯逻辑单测：RecordingTrim（区间 / 夹取 / 最短时长 / 把手拖动 / 时长换算 / 文案）

func runRecordingTrimTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // MARK: 全程 / 是否裁剪
    let full = RecordingTrim.full(duration: 10)
    tb.expectEqual(full.start, 0, "全程起点 0")
    tb.expectEqual(full.end, 10, "全程终点 = 原片时长")
    tb.expectEqual(full.duration, 10, "全程时长 = 原片时长")
    tb.expect(full.isFull(duration: 10), "全程 isFull")
    tb.expectEqual(RecordingTrim.full(duration: -5).end, 0, "负时长按 0（全程空片）")

    let trimmed = RecordingTrim(start: 2, end: 6)
    tb.expect(!trimmed.isFull(duration: 10), "裁剪过不算全程")
    tb.expectEqual(trimmed.duration, 4, "裁剪后时长 = end - start")
    tb.expect(RecordingTrim(start: 0.0004, end: 9.9996).isFull(duration: 10), "容差内（<1ms）算全程")
    tb.expect(!RecordingTrim(start: 0.01, end: 10).isFull(duration: 10), "起点差 10ms 就算裁剪")

    // MARK: 能否裁剪（不足两倍最短时长就没得裁）
    tb.expect(!RecordingTrim.isTrimmable(duration: 0.9), "0.9 秒太短，裁不动")
    tb.expect(RecordingTrim.isTrimmable(duration: 1.0), "1.0 秒可以裁")
    tb.expectEqual(RecordingTrim.minimumDuration, 0.5, "最短保留时长 0.5 秒")

    // MARK: 夹取（越界 / 顺序颠倒 / 太短）
    tb.expectEqual(RecordingTrim(start: -1, end: 99).clamped(to: 10), RecordingTrim(start: 0, end: 10), "越界夹到 [0, 10]")
    tb.expectEqual(RecordingTrim(start: 7, end: 3).clamped(to: 10), RecordingTrim(start: 3, end: 7), "起止颠倒自动交换")
    tb.expectEqual(RecordingTrim(start: 2, end: 2.1).clamped(to: 10), RecordingTrim(start: 2, end: 2.5),
                 "太短：保住起点，把终点推到最短时长")
    tb.expectEqual(RecordingTrim(start: 9.8, end: 10).clamped(to: 10), RecordingTrim(start: 9.5, end: 10),
                 "太短又顶到片尾：整段前移到最短时长")
    tb.expectEqual(RecordingTrim(start: 0.1, end: 0.2).clamped(to: 0.4), RecordingTrim(start: 0, end: 0.4),
                 "原片本身比最短时长还短 → 退化成全程")
    tb.expectEqual(RecordingTrim(start: 0.1, end: 0.2).clamped(to: 0.5), RecordingTrim(start: 0, end: 0.5),
                 "原片刚好等于最短时长 → 全程")
    let clamped = RecordingTrim(start: 3, end: 3.2).clamped(to: 10)
    tb.expectEqual(clamped.duration, RecordingTrim.minimumDuration, "夹取后至少保留最短时长")
    tb.expect(clamped.isValid(totalDuration: 10), "夹取结果合法")

    // MARK: 合法性
    tb.expect(RecordingTrim(start: 1, end: 3).isValid(totalDuration: 10), "正常区间合法")
    tb.expect(!RecordingTrim(start: 1, end: 1.2).isValid(totalDuration: 10), "短于最短时长不合法")
    tb.expect(!RecordingTrim(start: -0.5, end: 3).isValid(totalDuration: 10), "起点为负不合法")
    tb.expect(!RecordingTrim(start: 1, end: 10.5).isValid(totalDuration: 10), "终点超出片长不合法")

    // MARK: 把手拖动（剪掉开头 / 结尾）
    let base = RecordingTrim(start: 2, end: 6)     // 10 秒原片，保留 2...6
    tb.expectEqual(base.dragging(.start, toFraction: 0.4, totalDuration: 10), RecordingTrim(start: 4, end: 6),
                 "拖开始把手到 40% → 起点 4 秒，终点不动")
    tb.expectEqual(base.dragging(.end, toFraction: 0.9, totalDuration: 10), RecordingTrim(start: 2, end: 9),
                 "拖结束把手到 90% → 终点 9 秒，起点不动")
    tb.expectEqual(base.dragging(.start, toFraction: 0.95, totalDuration: 10), RecordingTrim(start: 5.5, end: 6),
                 "开始把手拖不过结束（留最短时长）")
    tb.expectEqual(base.dragging(.end, toFraction: 0.0, totalDuration: 10), RecordingTrim(start: 2, end: 2.5),
                 "结束把手拖不过开始（留最短时长）")
    tb.expectEqual(base.dragging(.start, toFraction: -2, totalDuration: 10), RecordingTrim(start: 0, end: 6),
                 "越界 fraction 夹到 0（= 不裁开头）")
    tb.expectEqual(base.dragging(.end, toFraction: 3, totalDuration: 10), RecordingTrim(start: 2, end: 10),
                 "越界 fraction 夹到 1（= 不裁结尾）")
    tb.expectEqual(RecordingTrim(start: 0, end: 0.3).dragging(.end, toFraction: 0.1, totalDuration: 0.4),
                 RecordingTrim(start: 0, end: 0.4), "太短片拖不动 → 全程")
    let draggedFull = RecordingTrim.full(duration: 10)
        .dragging(.start, toFraction: 0.2, totalDuration: 10)
        .dragging(.end, toFraction: 0.8, totalDuration: 10)
    tb.expectEqual(draggedFull, RecordingTrim(start: 2, end: 8), "先剪开头再剪结尾")

    // MARK: 把手位置（0...1）
    tb.expectClose(base.fraction(of: 5, totalDuration: 10), 0.5, "5 秒在 10 秒片里是 50%")
    tb.expectClose(base.fraction(of: 99, totalDuration: 10), 1, "超出片长夹到 1")
    tb.expectClose(base.fraction(of: -1, totalDuration: 10), 0, "负时间夹到 0")
    tb.expectClose(base.fraction(of: 1, totalDuration: 0), 0, "0 时长片位置按 0")

    // MARK: 时长换算（帧数等比）
    tb.expectEqual(RecordingTrim(start: 2, end: 6).estimatedFrameCount(totalFrames: 150, totalDuration: 10), 60,
                 "10 秒 150 帧，留 4 秒 → 60 帧")
    tb.expectEqual(RecordingTrim(start: 0, end: 0.01).estimatedFrameCount(totalFrames: 150, totalDuration: 10), 1,
                 "换算结果至少 1 帧")
    tb.expectEqual(RecordingTrim(start: 0, end: 10).estimatedFrameCount(totalFrames: 0, totalDuration: 10), 0,
                 "原片 0 帧仍是 0 帧")
    tb.expectEqual(RecordingTrim(start: 0, end: 1).estimatedFrameCount(totalFrames: 10, totalDuration: 0), 10,
                 "原片时长为 0 时原样返回帧数")

    // MARK: 文案（mm:ss.s）
    tb.expectEqual(RecordingTrim.formatTime(0), "00:00.0", "0 秒")
    tb.expectEqual(RecordingTrim.formatTime(5.34), "00:05.3", "向下取到 0.1 秒")
    tb.expectEqual(RecordingTrim.formatTime(65.4), "01:05.4", "1 分 5.4 秒")
    tb.expectEqual(RecordingTrim.formatTime(600), "10:00.0", "分钟可超一位")
    tb.expectEqual(RecordingTrim.formatTime(-3), "00:00.0", "负数按 0")
    tb.expectEqual(RecordingTrim(start: 0, end: 3.5).rangeText(), "00:00.0 / 00:03.5", "区间文案 起点 / 终点")
    tb.expectEqual(RecordingTrim(start: 1.2, end: 4).durationText, L10n.t("保留 2.8 秒", "2.8s kept"), "保留时长文案")

    if tb.failures == 0 {
        print("✅ RecordingTrim \(tb.checks) 项断言全部通过")
    } else {
        print("❌ RecordingTrim \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
