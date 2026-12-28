import Foundation
import CoreGraphics

// 「夹取 / 归一化」这类承诺了值域的纯函数 fuzz。
// 契约写在函数文档里：夹到 [min, max]、四舍五入到偶数、最小 2、按格式归一化……
// 随机输入（含 NaN / ±inf / 极大值）之后，返回值必须仍然落在承诺的值域里。

enum FuzzNumericCases {
    static let all: [FuzzCase] = [opacityClamps, recordingGeometry, shelfClamps]

    /// 脏标量：正常值 + NaN / ±inf / 极大 / 极小
    private static func dirtyScalar(_ rng: inout FuzzRandom) -> CGFloat {
        switch rng.int(0...11) {
        case 0...4: return CGFloat(rng.double(-10...10))
        case 5...6: return CGFloat(rng.double(-1_000_000...1_000_000))
        case 7: return 0
        case 8: return rng.bool() ? CGFloat.infinity : -CGFloat.infinity
        case 9: return CGFloat.nan
        case 10: return 1e18
        default: return -1e-9
        }
    }

    // MARK: - 不透明度 / 线宽的夹取

    /// 契约：`PinOpacity.clamped` / `Annotation.clampedOpacity` / `Annotation.snappedLineWidth`
    /// 都承诺「夹到 [min, max]」。NaN 传进去也必须回到合法值（`Annotation` 那两处已加 `isFinite` 守卫）。
    private static let opacityClamps = FuzzCase(
        name: "numeric.opacityClamps",
        summary: "PinOpacity / Annotation 的夹取函数：NaN / ±inf 之后仍必须落在承诺值域内"
    ) { rng, report in
        let value = dirtyScalar(&rng)

        let pin = PinOpacity.clamped(value)
        report.expect(pin.isFinite, "PinOpacity.clamped(\(value)) 返回非有限值 \(pin)")
        report.expect(pin >= PinOpacity.minimum - 1e-9 && pin <= PinOpacity.maximum + 1e-9,
                      "PinOpacity.clamped(\(value)) 越出 [\(PinOpacity.minimum), \(PinOpacity.maximum)]：\(pin)")

        let levels = rng.int(-1000...1000)
        let stepped = PinOpacity.stepped(from: value, levels: levels)
        report.expect(stepped.isFinite, "PinOpacity.stepped(\(value), \(levels)) 返回非有限值 \(stepped)")
        report.expect(stepped >= PinOpacity.minimum - 1e-9 && stepped <= PinOpacity.maximum + 1e-9,
                      "PinOpacity.stepped(\(value), \(levels)) 越界：\(stepped)")

        let opacity = Annotation.clampedOpacity(value)
        report.expect(Annotation.opacityRange.contains(opacity),
                      "Annotation.clampedOpacity(\(value)) 越出 \(Annotation.opacityRange)：\(opacity)")

        let lineWidth = Annotation.snappedLineWidth(value)
        report.expect(lineWidth >= Annotation.minLineWidth && lineWidth <= Annotation.maxLineWidth,
                      "Annotation.snappedLineWidth(\(value)) 越界：\(lineWidth)")

        // 百分比换算（走 clampedOpacity，必须是 20…100 的整数）
        let percent = Annotation.opacityPercent(value)
        report.expect((20...100).contains(percent),
                      "Annotation.opacityPercent(\(value)) 越界：\(percent)")
    }

    // MARK: - 录屏几何：归一化 / 像素取偶 / GIF 帧延迟

    /// 契约：帧率夹 1…60、GIF 采样率夹 1…30、HEIC 动图夹 1…10、像素尺寸取偶且最小 2、
    /// GIF 帧延迟量化后一秒正好凑满 1 秒。
    private static let recordingGeometry = FuzzCase(
        name: "numeric.recordingGeometry",
        summary: "RecordingGeometry：帧率 / 采样率归一化、像素取偶最小 2、GIF 帧延迟总和 = 1 秒"
    ) { rng, report in
        let frameRate = rng.pick([Int.min, -5, 0, 1, 15, 59, 60, 61, 120, Int.max])
        let normalized = RecordingGeometry.normalizedFrameRate(frameRate)
        report.expect((RecordingGeometry.minFrameRate...RecordingGeometry.maxFrameRate).contains(normalized),
                      "帧率归一化越界：\(frameRate) → \(normalized)")
        report.expect(RecordingGeometry.normalizedFrameRate(normalized) == normalized,
                      "帧率归一化不幂等：\(frameRate) → \(normalized) → \(RecordingGeometry.normalizedFrameRate(normalized))")
        let interval = RecordingGeometry.frameInterval(forFrameRate: frameRate)
        report.expect(interval.isFinite && interval > 0 && interval <= 1,
                      "帧间隔越界：\(frameRate) → \(interval)")

        let sampleRate = rng.pick([Int.min, -1, 0, 1, 5, 15, 29, 30, 31, 999, Int.max])
        let gif = RecordingGeometry.normalizedGIFSampleRate(sampleRate)
        report.expect((RecordingGeometry.minGIFSampleRate...RecordingGeometry.maxGIFSampleRate).contains(gif),
                      "GIF 采样率归一化越界：\(sampleRate) → \(gif)")
        let heics = RecordingGeometry.normalizedSampleRate(sampleRate, format: .heics)
        report.expect((RecordingGeometry.minGIFSampleRate...RecordingGeometry.maxHEICSSampleRate).contains(heics),
                      "HEIC 动图采样率归一化越界：\(sampleRate) → \(heics)")
        report.expect(RecordingGeometry.normalizedSampleRate(sampleRate, format: .mp4) == sampleRate,
                      "视频格式不该改采样率：\(sampleRate)")

        // 下拉档位：固定档位都在、当前值补进来、升序去重
        for format in [VideoFormat.gif, VideoFormat.heics, VideoFormat.mp4, VideoFormat.hevc] {
            let options = RecordingGeometry.sampleRateOptions(format: format, current: sampleRate)
            report.expect(options == options.sorted(), "采样率下拉没排序：\(options)（\(format)）")
            report.expect(Set(options).count == options.count, "采样率下拉有重复：\(options)（\(format)）")
            if format == .gif || format == .heics {
                report.expect(options.contains(RecordingGeometry.normalizedSampleRate(sampleRate, format: format)),
                              "下拉里应包含归一后的当前值：\(options)（\(format) 当前 \(sampleRate)）")
            }
        }

        // GIF 帧延迟：每帧至少 0.01 秒，一秒内的帧延迟总和正好 1 秒（平均采样率不漂移）
        let rate = gif
        var total = 0.0
        for index in 0..<rate {
            let delay = RecordingGeometry.gifFrameDelay(forFrameIndex: index, sampleRate: sampleRate)
            report.expect(delay.isFinite && delay >= 0.01 && delay <= 1.0,
                          "GIF 帧延迟越界：index=\(index) rate=\(sampleRate) → \(delay)")
            total += delay
        }
        report.expect(abs(total - 1.0) < 0.011,
                      "GIF \(rate) 帧延迟总和应约等于 1 秒：\(total)（sampleRate=\(sampleRate)）")

        // 像素取偶：偶数、最小 2（脏值不能算出负数 / NaN / 溢出）
        let dirty = dirtyScalar(&rng)
        let even = RecordingGeometry.evenPixelValue(dirty)
        report.expect(even >= 2 && even % 2 == 0, "evenPixelValue(\(dirty)) 不是 ≥2 的偶数：\(even)")

        let region = RecordingRegion(displayID: 1,
                                     selection: CGRect(x: 0, y: 0, width: CGFloat(rng.double(0...4000)),
                                                       height: CGFloat(rng.double(0...4000))),
                                     screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                     scale: rng.cleanScale())
        for quality in [RecordingQuality.ultra, .hd, .sd] {
            let pixels = RecordingGeometry.pixelSize(for: region, quality: quality)
            report.expect(pixels.width >= 2 && pixels.width % 2 == 0
                              && pixels.height >= 2 && pixels.height % 2 == 0,
                          "输出像素尺寸不是 ≥2 的偶数：\(pixels)（quality=\(quality) region=\(region.selection) scale=\(region.scale)）")
            if let cap = quality.maxPixelHeight, pixels.height > 0 {
                report.expect(pixels.height <= cap,
                              "清晰度上限没生效：\(pixels)（quality=\(quality) 上限 \(cap)）")
            }
        }
    }

    // MARK: - 历史截图张数 / 源图容量预算

    /// 契约：最多保存张数夹 1…30、源图容量预算夹 256 MB – 4 GB；越界整数不能变成负数或溢出。
    private static let shelfClamps = FuzzCase(
        name: "numeric.shelfClamps",
        summary: "ShelfStore.clampedMaxCount / clampedSourceBudgetBytes：极端整数夹回承诺值域"
    ) { rng, report in
        let raw = rng.pick([Int.min, -1, 0, 1, 2, 29, 30, 31, Int.max,
                            Int.max / 2, Int.min + 1, 1024 * 1024 * 1024])
        let maxCount = ShelfStore.clampedMaxCount(raw)
        report.expect((ShelfStore.minMaxCount...ShelfStore.maxMaxCount).contains(maxCount),
                      "clampedMaxCount(\(raw)) 越界：\(maxCount)")
        let budget = ShelfStore.clampedSourceBudgetBytes(raw)
        report.expect((ShelfStore.minSourceBudgetBytes...ShelfStore.maxSourceBudgetBytes).contains(budget),
                      "clampedSourceBudgetBytes(\(raw)) 越界：\(budget)")
        // 幂等
        report.expect(ShelfStore.clampedMaxCount(maxCount) == maxCount, "maxCount 夹取不幂等：\(maxCount)")
        report.expect(ShelfStore.clampedSourceBudgetBytes(budget) == budget, "容量预算夹取不幂等：\(budget)")
        // 展示文案不能崩也不能空
        report.expect(!ShelfStore.sourceBudgetLabel(budget).isEmpty, "容量预算展示文案为空：\(budget)")
        report.expect(!PinOpacity.title(for: PinOpacity.clamped(CGFloat(rng.double(-10...10)))).isEmpty,
                      "贴图不透明度百分比文案为空")
    }
}
