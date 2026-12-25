import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import os

private let screenCaptureLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "ScreenCapture")

/// ScreenStreaming 的 ScreenCaptureKit 实现：SCStream 抓屏幕画面，只取 .screen 帧。
/// 自己 App 的窗口（遮罩/控制条/设置窗）一律排除，避免录进去；
/// 帧回调在私有串行队列上发生。
final class ScreenCaptureKitStream: NSObject, ScreenStreaming, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private var onFrame: ((CMSampleBuffer) -> Void)?
    private var onAudio: ((CMSampleBuffer) -> Void)?
    private let sampleQueue = DispatchQueue(label: "tShot.recording.frames")

    func start(region: RecordingRegion,
               options: RecordingOptions,
               excludingWindowNumbers: Set<CGWindowID>,
               onFrame: @escaping (CMSampleBuffer) -> Void,
               onAudio: @escaping (CMSampleBuffer) -> Void) async throws {
        await stop()
        self.onFrame = onFrame
        self.onAudio = onAudio

        // 1. 找这块屏对应的 SCDisplay（按 CGDirectDisplayID 匹配）
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw RecordingError.streamFailed(L10n.t("读取屏幕内容失败：%@", "Failed to read screen contents: %@", String(describing: (error.localizedDescription))))
        }
        guard let display = content.displays.first(where: { $0.displayID == region.displayID }) else {
            throw RecordingError.displayUnavailable(region.displayID)
        }

        // 2. 排除自家 App 的窗口：显式浮窗 ID（调用方从 NSWindow.windowNumber 直接拿，不受 CGWindowList 延迟影响）
        //    ∪ CGWindowList 按 PID 列出的在屏窗口号 ∪ Bundle ID 兜底；
        //    优先按整个 App 排除（覆盖透明 / .screenSaver 层级 overlay 以及流启动后新建的自家窗），
        //    应用列表里找不到自家 App 时再用上述并集按窗口逐个排除。
        let ownWindowIDs = OwnWindowListing.onScreenWindowIDs()
        let exclusion = OwnWindowExclusion(
            explicitWindowIDs: excludingWindowNumbers,
            listedWindowIDs: ownWindowIDs,
            ownBundleID: Bundle.main.bundleIdentifier
        )
        let ownWindows = content.windows.filter { window in
            exclusion.excludes(windowID: window.windowID,
                               bundleID: window.owningApplication?.bundleIdentifier)
        }
        let filter: SCContentFilter
        let filterMode: String
        if let ownBundleID = exclusion.ownBundleID,
           let ownApp = content.applications.first(where: { $0.bundleIdentifier == ownBundleID }) {
            filter = SCContentFilter(display: display, excludingApplications: [ownApp], exceptingWindows: [])
            filterMode = "excludingApplications"
        } else {
            filter = SCContentFilter(display: display, excludingWindows: ownWindows)
            filterMode = "excludingWindows(\(ownWindows.count))"
        }
        screenCaptureLogger.info("屏幕采集排除自家窗口：mode=\(filterMode, privacy: .public) explicit=\(excludingWindowNumbers.count) listed=\(ownWindowIDs.count) matched=\(ownWindows.count)")

        // 3. 只采选区：sourceRect 用屏幕左上原点点坐标；宽高用偶数像素尺寸
        let pixelSize = RecordingGeometry.pixelSize(for: region, quality: options.quality)
        let frameRate = options.normalizedFrameRate
        let config = SCStreamConfiguration()
        config.sourceRect = RecordingGeometry.sourceRect(for: region)
        config.width = pixelSize.width
        config.height = pixelSize.height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(frameRate))
        // 固定 32BGRA：录制叠加层（标注 / 按键 / 画中画）合成器直接在这份像素格式上画
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = options.showsCursor
        config.capturesAudio = options.capturesSystemAudio
        if options.capturesSystemAudio {
            config.sampleRate = 48_000
            config.channelCount = 2
            // 只录「别的 App 放出来的声音」：tShot 自己（提示音等）的声音不进视频，避免回授
            config.excludesCurrentProcessAudio = true
        }
        config.queueDepth = 5

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
            if options.capturesSystemAudio {
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
            }
            try await stream.startCapture()
        } catch {
            throw RecordingError.streamFailed(L10n.t("启动录屏失败：%@", "Failed to start screen capture: %@", String(describing: (error.localizedDescription))))
        }
        self.stream = stream
    }

    func stop() async {
        guard let stream else { return }
        self.stream = nil
        onFrame = nil
        onAudio = nil
        do {
            try await stream.stopCapture()
        } catch {
            // 已经停了 / 系统收回了流：忽略
        }
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        if type == .audio {
            onAudio?(sampleBuffer)
            return
        }
        guard type == .screen else { return }
        // SCStream 会反复给状态帧（idle / blank 等），只接受完整画面帧
        guard let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let attachments = attachmentsArray.first,
              let rawStatus = attachments[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus),
              status == .complete else { return }
        onFrame?(sampleBuffer)
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        // 系统中断（权限被收回、屏幕配置变化等）：当前实现不在这里重连，
        // 上层调用 stop() 时能正常收尾已有帧；后续需要重连提示再扩展。
    }
}
