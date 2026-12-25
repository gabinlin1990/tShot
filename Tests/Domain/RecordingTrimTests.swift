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

    // MARK: 多段保留 / 拼接（保留多段、剪掉中间几段）
    let multi = RecordingTrim(segments: [
        RecordingTrimSegment(start: 1.0, end: 2.5),
        RecordingTrimSegment(start: 4.0, end: 6.0)
    ])
    tb.expectEqual(multi.segmentCount, 2, "多段：2 段")
    tb.expectEqual(multi.start, 1.0, "多段起点 = 第一段起点")
    tb.expectEqual(multi.end, 6.0, "多段终点 = 最后一段终点")
    tb.expectClose(multi.duration, 3.5, "多段时长 = 各段时长之和")
    tb.expect(!multi.isFull(duration: 10), "多段裁剪不算全程")
    tb.expect(multi.isValid(totalDuration: 10), "多段合法")
    tb.expectEqual(multi.rangeText(), "00:01.0–00:02.5 / 00:04.0–00:06.0", "多段文案依次列出各段")
    tb.expectEqual(multi.estimatedFrameCount(totalFrames: 150, totalDuration: 10), 53,
                   "多段帧数按保留总时长等比（3.5/10 × 150 = 52.5 → 53）")
    let adjacent = RecordingTrim(segments: [
        RecordingTrimSegment(start: 0, end: 5),
        RecordingTrimSegment(start: 5, end: 10)
    ])
    tb.expect(adjacent.isFull(duration: 10), "相邻两段拼满全程算全程（不重复转码）")
    tb.expect(RecordingTrim(segments: []).segments.count == 1, "空段列表回退成一段（不会崩）")

    // 多段夹取：越界夹回、太短补足最短时长
    let clampedMulti = RecordingTrim(segments: [
        RecordingTrimSegment(start: -1, end: 2),
        RecordingTrimSegment(start: 3, end: 3.2),
        RecordingTrimSegment(start: 9, end: 99)
    ]).clamped(to: 10)
    tb.expectEqual(clampedMulti.segmentCount, 3, "多段夹取保留三段")
    tb.expectEqual(clampedMulti.segments[0], RecordingTrimSegment(start: 0, end: 2), "第一段夹进片头")
    tb.expectEqual(clampedMulti.segments[1], RecordingTrimSegment(start: 3, end: 3.5), "太短的一段补足最短时长")
    tb.expectEqual(clampedMulti.segments[2], RecordingTrimSegment(start: 9, end: 10), "最后一段夹进片尾")
    tb.expect(clampedMulti.isValid(totalDuration: 10), "多段夹取结果合法")
    let overlapping = RecordingTrim(segments: [
        RecordingTrimSegment(start: 3, end: 6),
        RecordingTrimSegment(start: 1, end: 4)
    ]).clamped(to: 10)
    tb.expectEqual(overlapping, RecordingTrim(start: 1, end: 6), "乱序且重叠的两段合并成一段")

    // 分割（在时间点切成两段，两边都保留）
    let baseOne = RecordingTrim(start: 0, end: 10)
    let split = baseOne.splitting(at: 4, totalDuration: 10)
    tb.expectEqual(split, RecordingTrim(segments: [
        RecordingTrimSegment(start: 0, end: 4),
        RecordingTrimSegment(start: 4, end: 10)
    ]), "在 4 秒处分割成两段")
    tb.expectClose(split?.duration ?? -1, 10, "分割不改变保留总时长")
    tb.expect(baseOne.splitting(at: 0.2, totalDuration: 10) == nil, "切点离起点不足最短时长 → nil")
    tb.expect(baseOne.splitting(at: 9.8, totalDuration: 10) == nil, "切点离终点不足最短时长 → nil")
    tb.expect(RecordingTrim(segments: [
        RecordingTrimSegment(start: 0, end: 2),
        RecordingTrimSegment(start: 4, end: 6)
    ]).splitting(at: 3, totalDuration: 10) == nil, "落在剪掉的空隙里不能分割")
    tb.expect(RecordingTrim(start: 0, end: 0.8).splitting(at: 0.4, totalDuration: 0.8) == nil,
              "原片太短不能分割")
    let splitMid = multi.splitting(at: 5, totalDuration: 10)
    tb.expectEqual(splitMid?.segments.count, 3, "多段中再分割：3 段")
    tb.expectEqual(splitMid?.segments[1], RecordingTrimSegment(start: 4, end: 5), "多段分割切开第二段")
    tb.expectEqual(splitMid?.segments[2], RecordingTrimSegment(start: 5, end: 6), "切点后的半段保留")

    // 删除某一段（其余段自动接起来）
    tb.expectEqual(splitMid?.removingSegment(at: 1), RecordingTrim(segments: [
        RecordingTrimSegment(start: 1, end: 2.5),
        RecordingTrimSegment(start: 5, end: 6)
    ]), "剪掉中间一段，前后两段自动拼接")
    tb.expectEqual(multi.removingSegment(at: 1), RecordingTrim(start: 1, end: 2.5),
                   "剪掉第二段只剩第一段")
    tb.expect(RecordingTrim(start: 0, end: 5).removingSegment(at: 0) == nil, "只剩一段不能剪")
    tb.expect(multi.removingSegment(at: 9) == nil, "越界下标返回 nil")
    tb.expectEqual(multi.removingSegment(containing: 5, totalDuration: 10),
                   RecordingTrim(start: 1, end: 2.5), "剪掉 5 秒所在的第二段")
    tb.expect(multi.removingSegment(containing: 3, totalDuration: 10) == nil, "时间点在空隙里没得剪")
    tb.expectEqual(multi.segmentIndex(containing: 4), 1, "交界时间归后一段")
    tb.expectEqual(multi.segmentIndex(containing: 3), nil, "空隙里不属于任何保留段")

    // 多段把手拖动 / 微调
    let dragFirstEnd = multi.dragging(RecordingTrimHandle(segment: 0, edge: .end),
                                      toFraction: 0.2, totalDuration: 10)
    tb.expectEqual(dragFirstEnd, RecordingTrim(segments: [
        RecordingTrimSegment(start: 1, end: 2),
        RecordingTrimSegment(start: 4, end: 6)
    ]), "拖第一段终点到 2 秒（缩小第一段）")
    let dragSecondStart = multi.dragging(RecordingTrimHandle(segment: 1, edge: .start),
                                         toFraction: 0.55, totalDuration: 10)
    tb.expectEqual(dragSecondStart, RecordingTrim(segments: [
        RecordingTrimSegment(start: 1, end: 2.5),
        RecordingTrimSegment(start: 5.5, end: 6)
    ]), "拖第二段起点到 5.5 秒（剪掉中间一段）")
    tb.expectEqual(multi.dragging(RecordingTrimHandle(segment: 1, edge: .start),
                                  toFraction: 0.1, totalDuration: 10),
                   RecordingTrim(segments: [
                       RecordingTrimSegment(start: 1, end: 2.5),
                       RecordingTrimSegment(start: 2.5, end: 6)
                   ]), "第二段起点最左拖到第一段终点（贴着）")
    tb.expectEqual(multi.dragging(RecordingTrimHandle(segment: 0, edge: .end),
                                  toFraction: 0.9, totalDuration: 10),
                   RecordingTrim(segments: [
                       RecordingTrimSegment(start: 1, end: 4),
                       RecordingTrimSegment(start: 4, end: 6)
                   ]), "第一段终点最右拖到第二段起点（贴着）")
    tb.expectEqual(multi.dragging(RecordingTrimHandle(segment: 1, edge: .end),
                                  toFraction: 0.0, totalDuration: 10),
                   RecordingTrim(segments: [
                       RecordingTrimSegment(start: 1, end: 2.5),
                       RecordingTrimSegment(start: 4, end: 4.5)
                   ]), "第二段终点拖到最左也保最短 0.5 秒")
    tb.expectEqual(multi.dragging(RecordingTrimHandle(segment: 0, edge: .start),
                                  toFraction: 0.95, totalDuration: 10),
                   RecordingTrim(segments: [
                       RecordingTrimSegment(start: 2, end: 2.5),
                       RecordingTrimSegment(start: 4, end: 6)
                   ]), "第一段起点拖到最右也保最短 0.5 秒")
    tb.expectEqual(multi.nudging(RecordingTrimHandle(segment: 1, edge: .start),
                                 by: 0.1, totalDuration: 10),
                   RecordingTrim(segments: [
                       RecordingTrimSegment(start: 1, end: 2.5),
                       RecordingTrimSegment(start: 4.1, end: 6)
                   ]), "微调第二段起点 +0.1 秒")
    tb.expectEqual(multi.nudging(RecordingTrimHandle(segment: 0, edge: .start),
                                 by: -0.5, totalDuration: 10),
                   RecordingTrim(segments: [
                       RecordingTrimSegment(start: 0.5, end: 2.5),
                       RecordingTrimSegment(start: 4, end: 6)
                   ]), "微调第一段起点 -0.5 秒")
    let segmentedFull = RecordingTrim(start: 0, end: 10).splitting(at: 5, totalDuration: 10)!
    tb.expectEqual(segmentedFull.nudging(RecordingTrimHandle(segment: 0, edge: .end),
                                         by: -0.5, totalDuration: 10),
                   RecordingTrim(segments: [
                       RecordingTrimSegment(start: 0, end: 4.5),
                       RecordingTrimSegment(start: 5, end: 10)
                   ]), "分割后拖左段终点 → 拉开剪掉的空隙")
    tb.expectEqual(segmentedFull.nudging(RecordingTrimHandle(segment: 1, edge: .start),
                                         by: 0.5, totalDuration: 10),
                   RecordingTrim(segments: [
                       RecordingTrimSegment(start: 0, end: 5),
                       RecordingTrimSegment(start: 5.5, end: 10)
                   ]), "分割后拖右段起点 → 拉开剪掉的空隙")
    tb.expectEqual(multi.time(for: RecordingTrimHandle(segment: 1, edge: .start)), 4,
                   "第二段起点时间")
    tb.expectEqual(multi.time(for: RecordingTrimHandle(segment: 99, edge: .end)), 6,
                   "越界段下标夹到最后一段")

    // 预览播放：跳过剪掉的空隙 / 播完最后一段回到开头循环
    let gapTrim = RecordingTrim(segments: [
        RecordingTrimSegment(start: 1, end: 2),
        RecordingTrimSegment(start: 4, end: 6)
    ])
    tb.expect(gapTrim.playbackJump(from: 1.5, totalDuration: 10) == nil, "保留段中间继续播不跳")
    tb.expectEqual(gapTrim.playbackJump(from: 0.2, totalDuration: 10), 1, "片头被剪掉 → 跳到第一段开头")
    tb.expectEqual(gapTrim.playbackJump(from: 3, totalDuration: 10), 4, "落在剪掉的空隙 → 跳到下一段开头")
    tb.expectEqual(gapTrim.playbackJump(from: 1.99, totalDuration: 10), 4, "第一段播到尾 → 跳到第二段开头")
    tb.expectEqual(gapTrim.playbackJump(from: 5.99, totalDuration: 10), 1, "最后一段播完 → 回到第一段循环")
    tb.expect(RecordingTrim.full(duration: 10).playbackJump(from: 5, totalDuration: 10) == nil,
              "全程不裁剪不干预播放")
    tb.expectClose(gapTrim.nearestKeptTime(to: 2.4, totalDuration: 10), 1.95,
                   "空隙里离前一段更近 → 贴到前一段末尾前 0.05 秒")
    tb.expectClose(gapTrim.nearestKeptTime(to: 3.5, totalDuration: 10), 4,
                   "空隙里离后一段更近 → 贴到后一段开头")
    tb.expectClose(gapTrim.nearestKeptTime(to: 0, totalDuration: 10), 1, "片头被剪掉 → 贴到第一段开头")
    tb.expectClose(gapTrim.nearestKeptTime(to: 9, totalDuration: 10), 5.95, "超出最后一段 → 贴到最后一段末尾前")
    tb.expectEqual(gapTrim.nearestKeptTime(to: 4.5, totalDuration: 10), 4.5, "段内原样")
    tb.expectClose(RecordingTrim(start: 2, end: 6).nearestKeptTime(to: 0, totalDuration: 10), 2,
                   "单段：点区间前 → 夹到起点")
    tb.expectClose(RecordingTrim(start: 2, end: 6).nearestKeptTime(to: 99, totalDuration: 10), 5.95,
                   "单段：点区间后 → 夹到终点前 0.05 秒")
    tb.expectEqual(gapTrim.keptEnd(for: 1.5), 2, "段内 → 本段段尾")
    tb.expectEqual(gapTrim.keptEnd(for: 5.5), 6, "第二段内 → 第二段段尾")
    tb.expect(gapTrim.keptEnd(for: 7) == nil, "播过最后一段 → nil")

    if tb.failures == 0 {
        print("✅ RecordingTrim \(tb.checks) 项断言全部通过")
    } else {
        print("❌ RecordingTrim \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
