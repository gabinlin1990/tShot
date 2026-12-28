import CoreGraphics
import Foundation

/// 录屏能力层的纯几何 / 纯计算（不依赖 ScreenCaptureKit、AVFoundation，可单测）。
enum RecordingGeometry {
    static let minFrameRate = 1
    static let maxFrameRate = 60
    static let defaultFrameRate = 15

    /// GIF 采样率（每秒采样帧数）范围与默认值；上限 30 fps 兼顾 GIF 1/100 秒延迟精度与体积。
    static let minGIFSampleRate = 1
    static let maxGIFSampleRate = 30
    static let defaultGIFSampleRate = 15
    /// 设置窗口下拉里可选的 GIF 采样率档位
    static let selectableGIFSampleRates = [5, 10, 15, 20, 30]

    /// HEIC 动图（HEIF 图像序列）采样率上限：每帧最短 0.1 秒，所以最多 10 fps；默认 10 fps
    static let maxHEICSSampleRate = 10
    static let defaultHEICSSampleRate = 10
    /// 设置窗口下拉里可选的 HEIC 动图采样率档位
    static let selectableHEICSSampleRates = [5, 10]

    /// 帧率夹在 1...60
    static func normalizedFrameRate(_ frameRate: Int) -> Int {
        min(max(frameRate, minFrameRate), maxFrameRate)
    }

    /// GIF 采样率夹在 1...30
    static func normalizedGIFSampleRate(_ sampleRate: Int) -> Int {
        min(max(sampleRate, minGIFSampleRate), maxGIFSampleRate)
    }

    /// 按动图格式归一化采样率：GIF 1...30；HEIC 动图 1...10（每帧最短 0.1 秒）；视频格式原样返回
    static func normalizedSampleRate(_ sampleRate: Int, format: VideoFormat) -> Int {
        switch format {
        case .gif: return normalizedGIFSampleRate(sampleRate)
        case .heics: return min(max(sampleRate, minGIFSampleRate), maxHEICSSampleRate)
        case .mp4, .hevc: return sampleRate
        }
    }

    /// 采样率下拉选项：固定档位 + 当前值（兼容手改快照里的非标准值，避免下拉无选中项）
    static func gifSampleRateOptions(current: Int? = nil) -> [Int] {
        sampleRateOptions(format: .gif, current: current)
    }

    /// 按格式的采样率下拉选项：固定档位 + 当前值（当前值按该格式归一化后再补进来）
    static func sampleRateOptions(format: VideoFormat, current: Int? = nil) -> [Int] {
        var options = format == .heics ? selectableHEICSSampleRates : selectableGIFSampleRates
        if let current {
            let normalized = normalizedSampleRate(current, format: format)
            if !options.contains(normalized) {
                options.append(normalized)
                options.sort()
            }
        }
        return options
    }

    /// GIF 第 `index` 帧的延迟（秒），按累计时间量化到 1/100 秒，保证平均采样率不漂移。
    /// 例如 15 fps 得到 0.07/0.06/0.07…，累计平均正好 1/15 秒；最小 0.01 秒。
    static func gifFrameDelay(forFrameIndex index: Int, sampleRate: Int) -> Double {
        let rate = normalizedGIFSampleRate(sampleRate)
        let previousCentiseconds = Int((Double(index) * 100.0 / Double(rate)).rounded())
        let currentCentiseconds = Int((Double(index + 1) * 100.0 / Double(rate)).rounded())
        return Double(max(1, currentCentiseconds - previousCentiseconds)) / 100.0
    }

    /// 选区是否有效（宽高至少 1 点，scale > 0）
    static func isValid(region: RecordingRegion) -> Bool {
        region.scale > 0 && region.selection.width >= 1 && region.selection.height >= 1
    }

    /// 全屏录屏直达区域：鼠标所在屏整屏（区域 = 该屏 frame）
    static func fullScreenRegion(screenFrame: CGRect,
                                 displayID: CGDirectDisplayID,
                                 scale: CGFloat) -> RecordingRegion? {
        let region = RecordingRegion(displayID: displayID, selection: screenFrame,
                                     screenFrame: screenFrame, scale: scale)
        return isValid(region: region) ? region : nil
    }

    /// 窗口录屏直达区域：窗口 frame 与所在屏的可见交集（跨屏 / 部分屏外只录该屏上可见部分；
    /// 录屏按屏幕区域采，不随窗口移动）。无效 / 完全在屏外返回 nil
    static func windowRegion(windowFrame: CGRect,
                             screenFrame: CGRect,
                             displayID: CGDirectDisplayID,
                             scale: CGFloat) -> RecordingRegion? {
        let visible = windowFrame.standardized.intersection(screenFrame.standardized)
        guard !visible.isNull, !visible.isEmpty else { return nil }
        let region = RecordingRegion(displayID: displayID, selection: visible,
                                     screenFrame: screenFrame, scale: scale)
        return isValid(region: region) ? region : nil
    }

    /// 给 ScreenCaptureKit 的 SCStreamConfiguration.sourceRect：
    /// 相对该屏幕左上角原点的点坐标（Cocoa 左下原点选区 → 翻 Y）。
    static func sourceRect(for region: RecordingRegion) -> CGRect {
        CGRect(
            x: region.selection.minX - region.screenFrame.minX,
            y: region.screenFrame.maxY - region.selection.maxY,
            width: region.selection.width,
            height: region.selection.height
        )
    }

    /// 输出视频像素尺寸：选区点数 × scale 后取偶（H.264 宽高要偶数），最小 2×2。
    /// quality 会按输出高度上限等比缩小（高清 ≤1080、标清 ≤720），不放大。
    static func pixelSize(for region: RecordingRegion, quality: RecordingQuality = .ultra) -> RecordingPixelSize {
        let native = nativePixelSize(for: region)
        guard let maxHeight = quality.maxPixelHeight, native.height > maxHeight else { return native }
        let ratio = CGFloat(maxHeight) / CGFloat(native.height)
        return RecordingPixelSize(
            width: evenPixelValue(CGFloat(native.width) * ratio),
            height: evenPixelValue(CGFloat(native.height) * ratio)
        )
    }

    /// 原画像素尺寸：选区点数 × scale 取偶
    static func nativePixelSize(for region: RecordingRegion) -> RecordingPixelSize {
        RecordingPixelSize(
            width: evenPixelValue(region.selection.width * region.scale),
            height: evenPixelValue(region.selection.height * region.scale)
        )
    }

    /// 四舍五入到最近的偶数，最小 2（H.264 要求宽高偶数）
    /// 脏输入（NaN / ±inf / 负值 / 极大值）回退或夹取，`Int(_:)` 不能 trap
    static func evenPixelValue(_ value: CGFloat) -> Int {
        guard value.isFinite else { return 2 }
        let clamped = min(max(value, 2), maximumPixelSide)
        let rounded = max(2, Int(clamped.rounded()))
        return rounded - (rounded % 2)
    }

    /// 单边输出像素上限：极大点尺寸不能让 `Int(_:)` 溢出（真实录屏最多也就几万像素）
    private static let maximumPixelSide: CGFloat = 1_000_000

    /// 帧间隔（秒）
    static func frameInterval(forFrameRate frameRate: Int) -> Double {
        1.0 / Double(normalizedFrameRate(frameRate))
    }

    /// 录制时长（秒）：首帧到尾帧的跨度 + 一帧时长；一帧都没有 → 0
    static func duration(firstPTS: Double, lastPTS: Double, frameCount: Int, frameInterval: Double) -> TimeInterval {
        guard frameCount > 0 else { return 0 }
        return max(0, lastPTS - firstPTS) + frameInterval
    }

    /// 录制计时显示：mm:ss（分钟可超过 99）
    static func formatElapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    // MARK: - 录后预览 / 点击光圈（纯计算，可单测）

    /// 文件大小文案：B / KB / MB / GB
    static func formatByteCount(_ bytes: Int64) -> String {
        let value = max(0, bytes)
        if value < 1024 { return "\(value) B" }
        let kb = Double(value) / 1024
        if kb < 1024 { return String(format: "%.0f KB", kb) }
        let mb = kb / 1024
        if mb < 1024 { return String(format: "%.1f MB", mb) }
        return String(format: "%.2f GB", mb / 1024)
    }

    /// 录后预览窗口上的元信息行：「00:12 · 600 × 300 · 1.5 MB」
    static func previewSummary(duration: TimeInterval, pixelSize: RecordingPixelSize, fileSize: Int64) -> String {
        "\(formatElapsed(duration)) · \(pixelSize.width) × \(pixelSize.height) · \(formatByteCount(fileSize))"
    }

    /// 点击光圈的半径（age 秒内从 startRadius 线性扩散到 endRadius，超出时长后停在 endRadius）
    static func rippleRadius(age: TimeInterval, duration: TimeInterval,
                             startRadius: CGFloat, endRadius: CGFloat) -> CGFloat {
        guard duration > 0 else { return endRadius }
        let progress = min(max(age / duration, 0), 1)
        return startRadius + (endRadius - startRadius) * CGFloat(progress)
    }

    /// 点击光圈的不透明度（1 → 0 线性淡出）
    static func rippleAlpha(age: TimeInterval, duration: TimeInterval) -> CGFloat {
        guard duration > 0 else { return 0 }
        return CGFloat(min(max(1 - age / duration, 0), 1))
    }

    /// 默认输出文件名：`tShot yyyy-MM-dd HH.mm.ss.<扩展名>`（与截图命名规则一致；默认 mp4）
    static func defaultOutputFileName(date: Date = Date(),
                                      timeZone: TimeZone = .current,
                                      format: VideoFormat = .mp4) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "tShot \(formatter.string(from: date)).\(format.fileExtension)"
    }

    /// 默认输出路径：桌面（或指定目录）+ 默认文件名
    static func defaultOutputURL(date: Date = Date(),
                                 timeZone: TimeZone = .current,
                                 directory: URL? = nil,
                                 format: VideoFormat = .mp4) -> URL {
        let folder = directory
            ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return folder.appendingPathComponent(defaultOutputFileName(date: date, timeZone: timeZone, format: format))
    }
}
