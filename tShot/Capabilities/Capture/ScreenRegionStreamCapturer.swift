import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

/// `SCStream` 给的 32BGRA 帧（`CVPixelBuffer`）与长截图拼接管线之间的桥：
/// 借像素区造一张 CGImage（不拷贝），只在加锁的作用域内有效 —— 画完 / 判完立刻失效，不长期持有像素。
enum StreamFrameImage {
    /// 把流帧画进一块复用的 mmap 帧缓冲（`CGContext` 顺手把 BGRA 换成 RGBA 布局，
    /// 与轮询抓帧交给 `LongCaptureSession` 的像素布局完全一致）
    /// - Parameter crop: `sourceRect` 没生效（拿回来的是整屏）时按选区裁一次；`nil` = 直接用整帧
    static func draw(_ pixelBuffer: CVPixelBuffer, into buffer: CanvasBuffer,
                     crop: ((CGImage) -> CGImage?)? = nil) -> Bool {
        locked(pixelBuffer) { image in
            if let crop {
                guard let cropped = crop(image) else { return false }
                return buffer.replace(with: cropped)
            }
            return buffer.replace(with: image)
        }
    }

    /// 首帧边框自检：这一帧边缘是否带自家选区边框蓝线（排除窗口没生效时才命中，见 `ScreenRegionCapturer`）
    static func hasOwnBorder(_ pixelBuffer: CVPixelBuffer) -> Bool {
        locked(pixelBuffer) { ScreenRegionCapturer.hasOwnBorderEdge($0) }
    }

    /// 流帧的行指纹（选帧估位移用）：不拷像素，直接在锁住的像素区上抽样。
    /// 32BGRA 的字节序与 mmap 帧缓冲（RGBA）不同，但同一路流内部布局一致，比位移没问题。
    static func lineSignatures(_ pixelBuffer: CVPixelBuffer) -> [UInt64]? {
        signatures(pixelBuffer, horizontal: false)
    }

    /// 流帧的列指纹（横向滚动选帧估位移用）：列索引当「线号」，向右滚为正。
    static func columnSignatures(_ pixelBuffer: CVPixelBuffer) -> [UInt64]? {
        signatures(pixelBuffer, horizontal: true)
    }

    private static func signatures(_ pixelBuffer: CVPixelBuffer, horizontal: Bool) -> [UInt64]? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else { return nil }
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let pointer = base.assumingMemoryBound(to: UInt8.self)
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let signatures = horizontal
            ? FrameChangeProbe.columnSignatures(base: pointer, width: width, height: height, bytesPerRow: bytesPerRow)
            : FrameChangeProbe.lineSignatures(base: pointer, width: width, height: height, bytesPerRow: bytesPerRow)
        return signatures.isEmpty ? nil : signatures
    }

    /// 在像素区加锁的作用域内造一张 CGImage（零拷贝借用像素区；出作用域后这张图不可再用）
    private static func locked(_ pixelBuffer: CVPixelBuffer, _ body: (CGImage) -> Bool) -> Bool {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else { return false }
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let image = makeImage(pixelBuffer) else { return false }
        return body(image)
    }

    private static func makeImage(_ pixelBuffer: CVPixelBuffer) -> CGImage? {
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 0, height > 0, width <= Int.max / 4, bytesPerRow >= width * 4 else { return nil }
        let (byteCount, overflow) = bytesPerRow.multipliedReportingOverflow(by: height)
        guard !overflow, byteCount > 0 else { return nil }
        guard let provider = CGDataProvider(dataInfo: nil,
                                            data: UnsafeRawPointer(base),
                                            size: byteCount,
                                            releaseData: { _, _, _ in }) else { return nil }
        // 32BGRA 在内存里是 B,G,R,A：小端 32 位读作 A,R,G,B → premultipliedFirst + byteOrder32Little
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue).union(.byteOrder32Little)
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: info, provider: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// 长截图会话期间的连续抓帧源：一条 `SCStream` 只抓选区（`sourceRect` / 32BGRA / `.best` / 不拍光标）。
///
/// 回调侧**不做像素拷贝**：只挑 `SCFrameStatus == .complete` 的完整帧，把 `(PTS, CVPixelBuffer)`
/// 原样交给上层 —— 上层放进有界 PTS 环（`StreamFrameRing`），需要时才拷进 mmap 帧缓冲，
/// 这样 60fps 下不会每帧都白拷 9MB。
///
/// 排除窗口 / 尺寸口径与轮询抓帧共用 `ScreenRegionCapturer.preparePlan`；首帧同样做
/// 「自家边框蓝线」自检（命中说明排除没生效：丢帧 + 重建 filter 再起一次流）。
/// 起流失败（权限 / 系统错误）与中途 `didStopWithError` 都通过 `onStop` 通知上层回退轮询抓帧。
final class ScreenRegionStreamCapturer: NSObject, SCStreamOutput, SCStreamDelegate {
    /// 一帧完整选区画面（PTS + 像素缓冲；像素缓冲由 CoreVideo 池复用，不要跨帧持有太久）
    struct Frame {
        let pts: CMTime
        let pixelBuffer: CVPixelBuffer
    }

    /// 采集帧率上限：60fps（位移按帧挑，越密越容易挑到「位移约 1/4 帧高」那一帧）
    static let frameRate = 60
    /// SCK 侧队列深度：小值即可（环本身有界，不必在 SCK 那边再堆帧）
    static let queueDepth = 3

    private let screen: NSScreen
    private let selection: CGRect
    private let includingOwnWindowNumbers: Set<CGWindowID>
    private let excludingOwnWindowNumbers: Set<CGWindowID>
    /// 帧回调队列（SCStream 的 sampleHandlerQueue）：只做过滤 + 转交，不拷像素
    private let sampleQueue = DispatchQueue(label: "tShot.longcapture.stream.frames", qos: .userInitiated)
    private let lock = NSLock()
    private var stream: SCStream?
    private var onFrame: ((Frame) -> Void)?
    private var onStop: ((String) -> Void)?
    /// 选区像素尺寸（`preparePlan` 算出来的）：在 `startCapture` **之前**就交给上层
    private var onReady: ((CGSize) -> Void)?
    private var stopped = false
    /// 首帧边框自检还没做
    private var needsBorderCheck = true
    /// 已经为「首帧带边框」重建过一次 filter（只重建一次，不无限重试）
    private var didRebuildForBorder = false
    /// 流停摆看门狗（只在 sampleQueue 上读写）：超过阈值没收到任何 sample 回调 → 通知上层回退轮询
    private var watchdog = StreamWatchdog(startedAt: 0)
    /// 看门狗的定时器（stop / 通知停止时取消；`lock` 保护）
    private var watchdogTimer: DispatchSourceTimer?

    init(screen: NSScreen,
         selection: CGRect,
         includingOwnWindowNumbers: Set<CGWindowID> = [],
         excludingOwnWindowNumbers: Set<CGWindowID> = []) {
        self.screen = screen
        self.selection = selection
        self.includingOwnWindowNumbers = includingOwnWindowNumbers
        self.excludingOwnWindowNumbers = excludingOwnWindowNumbers
        super.init()
    }

    /// 起流：建 filter + 配置（与轮询抓帧同一套排除 / 尺寸口径）→ `startCapture`。
    /// 抛错时调用方负责回退到轮询抓帧。
    /// - Parameter onReady: 选区像素尺寸就绪回调，**在 `startCapture` 之前**调用（可能在任意线程）。
    ///   为什么必须提前：`startCapture` 一返回系统就可能立刻回调第一帧，上层若到那时才知道选区尺寸，
    ///   `sourceRect` 没生效（拿回整屏）时的兜底裁剪会落空，整屏帧就被当成首帧拼进画布。
    func start(onFrame: @escaping (Frame) -> Void,
               onStop: @escaping (String) -> Void,
               onReady: @escaping (CGSize) -> Void) async throws {
        lock.withLock {
            self.onFrame = onFrame
            self.onStop = onStop
            self.onReady = onReady
        }
        let plan = try await ScreenRegionCapturer.preparePlan(
            screen: screen,
            selection: selection,
            includingOwnWindowNumbers: includingOwnWindowNumbers,
            excludingOwnWindowNumbers: excludingOwnWindowNumbers
        )
        try await startCapture(with: plan)
    }

    /// 停流（同步返回；`stopCapture` 在内部异步收尾）。调用后不会再有任何回调。
    func stop() {
        lock.lock()
        stopped = true
        let active = stream
        stream = nil
        onFrame = nil
        onStop = nil
        onReady = nil
        watchdogTimer?.cancel()
        watchdogTimer = nil
        lock.unlock()
        guard let active else { return }
        Task { try? await active.stopCapture() }
    }

    // MARK: - 起流 / 重建

    private func startCapture(with plan: ScreenRegionCapturePlan) async throws {
        let config = plan.configuration
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(Self.frameRate))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = Self.queueDepth
        config.capturesAudio = false
        let stream = SCStream(filter: plan.filter, configuration: config, delegate: self)
        // 先把这条流登记成「当前流」（帧回调据此丢掉旧流的残留帧）：起流期间已经停了就直接返回
        let registration = lock.withLock { () -> (alreadyStopped: Bool, onReady: ((CGSize) -> Void)?) in
            if stopped { return (true, nil) }
            self.stream = stream
            return (false, onReady)
        }
        if registration.alreadyStopped { return }
        // 尺寸先交给上层，再 startCapture：流一起来系统就可能立刻回调帧（首帧边框自检重建 filter 时
        // 也走这里，所以放在 startCapture 里而不是 start 里，重建后换的尺寸同样能送上去）
        registration.onReady?(plan.pixelSize)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
            try await stream.startCapture()
            // 流起来了就把停摆看门狗挂上（只在 sampleQueue 上碰 watchdog 自身）
            sampleQueue.async { [weak self] in self?.armWatchdog() }
        } catch {
            lock.withLock { if self.stream === stream { self.stream = nil } }
            throw CaptureError.captureFailed(error.localizedDescription)
        }
    }

    /// 首帧就带自家边框蓝线：丢掉这一帧，重建 filter 重新起流（这时 SCK 窗口清单已经同步）。
    /// 重建失败（权限 / 系统错误）走 `notifyStop`，由上层回退轮询抓帧。
    private func rebuildAfterBorderHit() {
        lock.lock()
        let shouldRebuild = !stopped && !didRebuildForBorder
        didRebuildForBorder = true
        let previous = stream
        stream = nil
        // 旧流要停掉重建：先撤掉旧的看门狗（新流 startCapture 成功后会重新挂）
        watchdogTimer?.cancel()
        watchdogTimer = nil
        lock.unlock()
        guard shouldRebuild else { return }
        Task { [weak self] in
            guard let self else { return }
            if let previous { try? await previous.stopCapture() }
            do {
                let plan = try await ScreenRegionCapturer.preparePlan(
                    screen: self.screen,
                    selection: self.selection,
                    includingOwnWindowNumbers: self.includingOwnWindowNumbers,
                    excludingOwnWindowNumbers: self.excludingOwnWindowNumbers
                )
                try await self.startCapture(with: plan)
            } catch {
                // 只进日志（不弹界面），不占 L10n 译文表
                self.notifyStop("首帧带自家边框，重建 filter 后起流失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 流停摆看门狗

    /// 挂表（只在 sampleQueue 上调）：从起流时刻重新计时，每 `checkInterval` 查一次有没有静默超时
    private func armWatchdog() {
        // 锁内复查 stopped：startCapture 的 sampleQueue.async 可能在 stop() 之后才执行，
        // 若此时还装定时器会留下停不掉的空转看门狗
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return }
        let timer = DispatchSource.makeTimerSource(queue: sampleQueue)
        timer.schedule(deadline: .now() + StreamWatchdog.checkInterval,
                       repeating: StreamWatchdog.checkInterval)
        timer.setEventHandler { [weak self] in self?.checkWatchdog() }
        watchdog = StreamWatchdog(startedAt: ProcessInfo.processInfo.systemUptime)
        watchdogTimer?.cancel()
        watchdogTimer = timer
        // 锁内激活：stop() 拿锁后一定能看到并取消这个定时器
        timer.activate()
    }

    /// 检查是否已静默满阈值：是就把流停掉并通知上层（走 `notifyStop` → 回退轮询抓帧）
    private func checkWatchdog() {
        let isStopped = lock.withLock { stopped }
        guard !isStopped, watchdog.isSilent(at: ProcessInfo.processInfo.systemUptime) else { return }
        notifyStop("流式抓帧连续 \(Int(StreamWatchdog.silenceTimeout)) 秒没有任何帧回调（流停摆）")
    }

    private func notifyStop(_ reason: String) {
        lock.lock()
        guard !stopped else { lock.unlock(); return }
        stopped = true
        let handler = onStop
        onStop = nil
        onFrame = nil
        onReady = nil
        let active = stream
        stream = nil
        watchdogTimer?.cancel()
        watchdogTimer = nil
        lock.unlock()
        if let active { Task { try? await active.stopCapture() } }
        handler?(reason)
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // 任何 sample 回调（哪怕随后被过滤掉的 idle / 非 screen 帧）都算「流还活着」
        watchdog.noteCallback(at: ProcessInfo.processInfo.systemUptime)
        guard type == .screen, sampleBuffer.isValid else { return }
        // SCStream 会反复给状态帧（idle / blank / suspended 等）：只接受完整画面帧
        guard let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let attachments = attachmentsArray.first,
              let rawStatus = attachments[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus),
              status == .complete else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        lock.lock()
        // 只收「当前这条流」的帧：重建 filter 后旧流在 stopCapture 收尾前可能还会吐几帧，
        // 那些帧带着自家边框，绝不能交给上层拼进画布
        let isCurrent = !stopped && self.stream === stream
        let checkBorder = isCurrent && needsBorderCheck
        if checkBorder { needsBorderCheck = false }
        let handler = isCurrent ? onFrame : nil
        lock.unlock()
        guard let handler else { return }

        // 首帧边框自检（每会话一次）：命中说明自家遮罩被采进了选区 → 丢帧 + 重建 filter 再起流
        if checkBorder, StreamFrameImage.hasOwnBorder(pixelBuffer) {
            rebuildAfterBorderHit()
            return
        }
        handler(Frame(pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer), pixelBuffer: pixelBuffer))
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        // 只有「当前流」的错误才通知上层（重建 filter 时旧流被我们自己停掉的不算）
        let isCurrent = lock.withLock { self.stream === stream }
        guard isCurrent else { return }
        // 系统中断（权限被收回 / 屏幕配置变化等）：通知上层回退轮询抓帧
        notifyStop("流被系统停掉：\(error.localizedDescription)")
    }
}
