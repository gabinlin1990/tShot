import CoreGraphics
import Foundation

/// 录屏能力层的纯几何 / 纯计算（不依赖 ScreenCaptureKit、AVFoundation，可单测）。
enum RecordingGeometry {
    static let minFrameRate = 1
    static let maxFrameRate = 60
    static let defaultFrameRate = 15

    /// 帧率夹在 1...60
    static func normalizedFrameRate(_ frameRate: Int) -> Int {
        min(max(frameRate, minFrameRate), maxFrameRate)
    }

    /// 选区是否有效（宽高至少 1 点，scale > 0）
    static func isValid(region: RecordingRegion) -> Bool {
        region.scale > 0 && region.selection.width >= 1 && region.selection.height >= 1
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
    static func pixelSize(for region: RecordingRegion) -> RecordingPixelSize {
        func evenPixels(_ points: CGFloat) -> Int {
            let raw = max(2, Int((points * region.scale).rounded()))
            return raw - (raw % 2)
        }
        return RecordingPixelSize(
            width: evenPixels(region.selection.width),
            height: evenPixels(region.selection.height)
        )
    }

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

    /// 默认输出文件名：`tShot yyyy-MM-dd HH.mm.ss.mp4`（与截图的命名规则一致）
    static func defaultOutputFileName(date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "tShot \(formatter.string(from: date)).mp4"
    }

    /// 默认输出路径：桌面（或指定目录）+ 默认文件名
    static func defaultOutputURL(date: Date = Date(), timeZone: TimeZone = .current, directory: URL? = nil) -> URL {
        let folder = directory
            ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return folder.appendingPathComponent(defaultOutputFileName(date: date, timeZone: timeZone))
    }
}
