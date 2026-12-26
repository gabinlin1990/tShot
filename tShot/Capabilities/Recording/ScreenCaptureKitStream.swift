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
    /// 保护 stream / 回调 / 接受标记 / 代数：主线程 stop() 与 sampleQueue 回调并发读写，一律过锁、不裸写闭包属性。
    private let stateLock = NSLock()
    private var stream: SCStream?
    private var onFrame: ((CMSampleBuffer) -> Void)?
    private var onAudio: ((CMSampleBuffer) -> Void)?
    /// 是否接受样本回调（stop 置 false；回调进锁读到 false 直接丢）
    private var acceptingSamples = false
    /// start / stop 代数：stop 递增，进行中的 start 在每个 await 后发现代数变了就清理自己的流并放弃
    private var generation: UInt64 = 0
    private let sampleQueue = DispatchQueue(label: "tShot.recording.frames")
    private let sampleQueueKey = DispatchSpecificKey<Bool>()

    override init() {
        super.init()
        sampleQueue.setSpecific(key: sampleQueueKey, value: true)
    }

    func start(region: RecordingRegion,
               options: RecordingOptions,
               excludingWindowNumbers: Set<CGWindowID>,
               onFrame: @escaping (CMSampleBuffer) -> Void,
               onAudio: @escaping (CMSampleBuffer) -> Void) async throws {
        await stop()

        let token: UInt64 = stateLock.withLock {
            generation &+= 1
            self.onFrame = onFrame
            self.onAudio = onAudio
            acceptingSamples = true
            return generation
        }

        var createdStream: SCStream?
        do {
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
            createdStream = stream
            let stillCurrent = stateLock.withLock { () -> Bool in
                let current = generation == token && acceptingSamples
                if current {
                    self.stream = stream
                }
                return current
            }
            guard stillCurrent else {
                throw RecordingError.streamFailed(L10n.t("录屏启动已取消", "Screen capture start was cancelled"))
            }

            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
            if options.capturesSystemAudio {
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
            }
            try await stream.startCapture()

            // 启动等待期间可能被 stop() 打断：确认自己仍是当前流，否则停掉刚起的系统流并放弃
            let activeAfterStart = stateLock.withLock {
                generation == token && acceptingSamples && self.stream === stream
            }
            guard activeAfterStart else {
                throw RecordingError.streamFailed(L10n.t("录屏启动已取消", "Screen capture start was cancelled"))
            }
        } catch {
            stateLock.withLock {
                if generation == token {
                    acceptingSamples = false
                    self.onFrame = nil
                    self.onAudio = nil
                    if let createdStream, self.stream === createdStream {
                        self.stream = nil
                    }
                }
            }
            if let createdStream {
                // 已尝试启动 / 被 stop 打断的系统流兜底停掉（尚未启动时会抛错，忽略）
                try? await createdStream.stopCapture()
            }
            if let error = error as? RecordingError { throw error }
            throw RecordingError.streamFailed(L10n.t("启动录屏失败：%@", "Failed to start screen capture: %@", String(describing: (error.localizedDescription))))
        }
    }

    func stop() async {
        let activeStream: SCStream? = stateLock.withLock {
            generation &+= 1
            let active = stream
            stream = nil
            acceptingSamples = false
            self.onFrame = nil
            self.onAudio = nil
            return active
        }

        // 在 sampleQueue 上同步等一个屏障：所有已经进入 / 排队的样本回调都跑完；
        // 之后新来的回调进锁看到 acceptingSamples=false 直接丢，stop 返回后不再回调。
        // 若本就在采集队列上（从回调里调 stop）：不能再 sync 自己，当前回调返回即无在途回调。
        if DispatchQueue.getSpecific(key: sampleQueueKey) != true {
            sampleQueue.sync {}
        }
        guard let activeStream else { return }
        do {
            try await activeStream.stopCapture()
        } catch {
            // 已经停了 / 系统收回了流：忽略
        }
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        // 锁内取接受标记和回调本地引用（闭包本身在锁外调，避免锁内跑外部代码）
        let (accepting, frameHandler, audioHandler) = stateLock.withLock {
            (acceptingSamples, onFrame, onAudio)
        }
        guard accepting else { return }
        if type == .audio {
            audioHandler?(sampleBuffer)
            return
        }
        guard type == .screen else { return }
        // SCStream 会反复给状态帧（idle / blank 等），只接受完整画面帧
        guard let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let attachments = attachmentsArray.first,
              let rawStatus = attachments[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus),
              status == .complete else { return }
        frameHandler?(sampleBuffer)
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        // 系统中断（权限被收回、屏幕配置变化等）：当前实现不在这里重连，
        // 上层调用 stop() 时能正常收尾已有帧；后续需要重连提示再扩展。
    }
}
