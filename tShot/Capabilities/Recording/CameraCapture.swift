import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation

/// 摄像头采集接口：录制画中画用。启动后最新画面经 `onFrame` 回调成 CGImage（回调线程由实现决定）。
protocol CameraCapturing: AnyObject {
    /// 采集回调（最新一帧摄像头画面）
    var onFrame: ((CGImage) -> Void)? { get set }

    /// 运行中断开 / 会话出错回调（原因文案；之后不会再出帧，采集实现自行收好会话）。
    /// 不影响整次录制：上层清掉画中画帧继续录，只是不再叠摄像头。
    var onFailure: ((String) -> Void)? { get set }

    /// 启动采集；没设备 / 没权限 / 会话启动失败抛清晰错误
    func start() throws

    /// 停止采集（幂等）
    func stop()
}

/// 摄像头采集生命周期状态机（纯逻辑，可单测）：把「空闲 / 启动中 / 运行中 / 已失败」的迁移收拢到一处，
/// 保证：同一时间只有一次 start；启动中的失败交给 `start()` 抛出（不回调 onFailure）、运行中的失败
/// 只回调一次 onFailure；失败只记一次；`stop()` 幂等。真实采集类 `AVCaptureCameraCapture` 在锁内驱动它，
/// AVCaptureSession 的访问另由串行队列 `sessionQueue` 串行化。
struct CameraCaptureLifecycle: Equatable {
    enum Phase: Equatable {
        case idle
        case starting
        case running
        case failed
    }

    /// 一次失败通知的结论
    struct Failure: Equatable {
        let message: String
        /// true = 已进入 running 后失败（需要回调 onFailure）；
        /// false = 还在 starting 就失败（记下来由 start() 抛出错误，不重复回调）
        let notify: Bool
    }

    private(set) var phase: Phase = .idle
    private(set) var failureMessage: String?

    /// 尝试开始：只有 idle 能进入 starting（并发 / 重复 start 被拒）
    mutating func beginStart() -> Bool {
        guard phase == .idle else { return false }
        phase = .starting
        failureMessage = nil
        return true
    }

    /// `startRunning` 返回且会话确实在跑：starting → running；期间已失败 / 被停止 → false
    mutating func finishStartRunning() -> Bool {
        guard phase == .starting else { return false }
        phase = .running
        return true
    }

    /// 设备断开 / 会话运行出错：只有第一次有效（第二次起返回 nil，保证只处理 / 回调一次）
    mutating func recordFailure(_ message: String) -> Failure? {
        switch phase {
        case .starting:
            phase = .failed
            failureMessage = message
            return Failure(message: message, notify: false)
        case .running:
            phase = .failed
            failureMessage = message
            return Failure(message: message, notify: true)
        case .idle, .failed:
            return nil
        }
    }

    /// 记录启动期失败（例如 startRunning 返回但会话没跑起来；已有第一条原因时保留第一条）
    mutating func recordStartFailure(_ message: String) {
        guard phase == .starting || phase == .failed else { return }
        if failureMessage == nil { failureMessage = message }
        phase = .failed
    }

    /// 启动失败收尾完成后回到 idle（允许之后重新尝试 start）
    mutating func resetAfterStartFailure() {
        guard phase == .failed || phase == .starting else { return }
        phase = .idle
        failureMessage = nil
    }

    /// 停止（幂等）：返回之前是否处于活动状态（需要收尾会话）
    mutating func stop() -> Bool {
        let wasActive = phase != .idle
        phase = .idle
        failureMessage = nil
        return wasActive
    }
}

/// CameraCapturing 的 AVFoundation 实现：AVCaptureSession + 默认摄像头 + AVCaptureVideoDataOutput，
/// 输出 32BGRA 帧并转成 CGImage（画中画合成时直接画进视频帧）。
/// 回调在私有串行队列上发生；`alwaysDiscardsLateVideoFrames` 丢掉来不及处理的旧帧。
///
/// 并发约定：
/// - 生命周期状态（`lifecycle`，锁保护）决定谁该收尾、要不要回调 onFailure；
/// - 所有 `AVCaptureSession` 变更（配置 / startRunning / stopRunning / 拆会话 / 观察者注册与摘除）只跑在
///   串行队列 `sessionQueue` 上——AVCaptureSession 非线程安全，stop() 与失败收尾不再并发拆同一个会话；
/// - 观察者在 `startRunning` 之前注册（不晚于启动）：启动过程中到达的失败通知也会被状态机记下，
///   `startRunning` 返回后统一判定（失败就抛出，不会出现「onFailure 已回调但 start 返回成功」）。
final class AVCaptureCameraCapture: NSObject, CameraCapturing, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let sampleQueue = DispatchQueue(label: "tShot.recording.camera")
    /// AVCaptureSession 生命周期串行队列（配置 / startRunning / stopRunning / teardown 都在这上面）
    private let sessionQueue = DispatchQueue(label: "tShot.recording.camera.session")
    private let sessionQueueKey = DispatchSpecificKey<Bool>()
    private let lock = NSLock()
    private let ciContext = CIContext(options: [.workingColorSpace: NSNull()])

    /// 生命周期状态（锁保护）
    private var lifecycle = CameraCaptureLifecycle()
    private var callback: ((CGImage) -> Void)?
    private var failureCallback: ((String) -> Void)?
    /// 采集会话 / 设备断开观察者（start 在 sessionQueue 上注册，收尾时摘掉）
    private var observers: [NSObjectProtocol] = []
    /// 会话是否已配置了输入 / 输出（仅 sessionQueue 上读写；保证 teardown 只拆一次）
    private var sessionActive = false

    override init() {
        super.init()
        sessionQueue.setSpecific(key: sessionQueueKey, value: true)
    }

    /// 线程安全读写：主线程设置、采集队列读取
    var onFrame: ((CGImage) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return callback
        }
        set {
            lock.lock()
            callback = newValue
            lock.unlock()
        }
    }

    /// 线程安全读写：主线程设置，失败回调读取
    var onFailure: ((String) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return failureCallback
        }
        set {
            lock.lock()
            failureCallback = newValue
            lock.unlock()
        }
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return lifecycle.phase == .running
    }

    func start() throws {
        lock.lock()
        let didBegin = lifecycle.beginStart()
        lock.unlock()
        guard didBegin else { return }

        do {
            // 1. 摄像头设备：默认视频设备 → 内置广角 → 任意视频设备
            let device = AVCaptureDevice.default(for: .video)
                ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
            guard let device else {
                throw RecordingError.cameraUnavailable
            }

            // 2. 构造输入（可能在设备刚断开时失败）
            let input: AVCaptureDeviceInput
            do {
                input = try AVCaptureDeviceInput(device: device)
            } catch {
                throw RecordingError.cameraFailed(error.localizedDescription)
            }

            // 3-5. 配置会话 / 注册观察者 / startRunning 全部串行在 sessionQueue 上
            var outcome: Result<Void, Error> = .success(())
            sessionQueue.sync {
                outcome = self.configureAndStartSession(device: device, input: input)
            }
            switch outcome {
            case .success:
                return
            case .failure(let error):
                lock.lock()
                lifecycle.resetAfterStartFailure()
                lock.unlock()
                throw error
            }
        } catch {
            lock.lock()
            lifecycle.resetAfterStartFailure()
            lock.unlock()
            throw error
        }
    }

    /// 在 sessionQueue 上配置并启动会话（同步返回结论）：
    /// 配置前先确认仍处于 starting（并发 stop 后不再启动）；观察者注册不晚于 startRunning；
    /// 启动期间收到的失败通知由状态机记下，这里返回失败（交给 start() 抛出），不会再回调 onFailure。
    private func configureAndStartSession(device: AVCaptureDevice,
                                          input: AVCaptureDeviceInput) -> Result<Void, Error> {
        lock.lock()
        let stillStarting = lifecycle.phase == .starting
        lock.unlock()
        guard stillStarting else {
            return .failure(RecordingError.cameraFailed(L10n.t("摄像头会话启动失败", "Camera session failed to start")))
        }

        // 32BGRA 便于转 CGImage 与合成；丢旧帧不堵队列
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: sampleQueue)

        session.beginConfiguration()
        // 画中画不需要高分辨率：中等预设够用还省电（设备不支持就保持默认）
        if session.canSetSessionPreset(.medium) {
            session.sessionPreset = .medium
        }
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            return .failure(RecordingError.cameraFailed(L10n.t("采集会话不接受摄像头输入",
                                                                 "Capture session rejected the camera input")))
        }
        session.addInput(input)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            teardownSession()
            return .failure(RecordingError.cameraFailed(L10n.t("采集会话不接受摄像头输出",
                                                                 "Capture session rejected the camera output")))
        }
        session.addOutput(output)
        session.commitConfiguration()
        sessionActive = true

        // 4. 录制中摄像头被拔掉 / 会话运行出错：收掉会话并回调 onFailure（录制照常，只少画中画），
        //    不能把旧帧留在画面上一直冻结着烧进视频。观察者在 startRunning 之前注册。
        let center = NotificationCenter.default
        let disconnected = center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification,
                                              object: device, queue: nil) { [weak self] _ in
            self?.handleRuntimeFailure(L10n.t("摄像头已断开连接或不可用", "Camera disconnected or unavailable"))
        }
        let runtimeError = center.addObserver(forName: AVCaptureSession.runtimeErrorNotification,
                                              object: session, queue: nil) { [weak self] _ in
            self?.handleRuntimeFailure(L10n.t("摄像头已断开连接或不可用", "Camera disconnected or unavailable"))
        }
        lock.lock()
        observers = [disconnected, runtimeError]
        let failedDuringConfiguration = (lifecycle.phase != .starting)
        let configuredFailure = lifecycle.failureMessage
        lock.unlock()
        if failedDuringConfiguration {
            cleanupSessionOnQueue()
            return .failure(RecordingError.cameraFailed(configuredFailure
                ?? L10n.t("摄像头已断开连接或不可用", "Camera disconnected or unavailable")))
        }

        // 5. 启动：startRunning 是阻塞调用（本就在 sessionQueue 上，阻塞不会卡主线程 owner）
        session.startRunning()

        // startRunning 返回后统一判定：期间若已收到失败通知（phase 已是 failed）或会话没在跑 → 走启动失败
        lock.lock()
        if lifecycle.phase == .starting, session.isRunning, lifecycle.finishStartRunning() {
            lock.unlock()
            return .success(())
        }
        if lifecycle.phase == .starting {
            lifecycle.recordStartFailure(L10n.t("摄像头会话启动失败", "Camera session failed to start"))
        }
        let failureMessage = lifecycle.failureMessage
            ?? L10n.t("摄像头会话启动失败", "Camera session failed to start")
        lock.unlock()
        cleanupSessionOnQueue()
        return .failure(RecordingError.cameraFailed(failureMessage))
    }

    func stop() {
        let work = { [self] in
            lock.lock()
            let wasActive = lifecycle.stop()
            lock.unlock()
            guard wasActive else { return }
            cleanupSessionOnQueue()
        }
        if DispatchQueue.getSpecific(key: sessionQueueKey) == true {
            work()
        } else {
            sessionQueue.sync(execute: work)
        }
    }

    /// 运行中失败（设备被拔掉 / 会话运行出错）：只处理一次，清掉会话并在主线程回调 onFailure。
    /// 不改 onFrame（上层负责摘掉回调并清画中画帧）。
    /// 启动中（starting）的失败只记进状态机，由 `start()` 在 sessionQueue 上收尾并抛出，不在这里收尾 / 回调。
    private func handleRuntimeFailure(_ message: String) {
        lock.lock()
        guard let failure = lifecycle.recordFailure(message) else {
            lock.unlock()
            return
        }
        let callback = failure.notify ? failureCallback : nil
        lock.unlock()
        guard failure.notify else { return }

        // 会话收尾放到采集会话串行队列（不在系统通知线程 / 主线程上做阻塞的 stopRunning / 配置变更），
        // 与 stop() 串行，保证同一个 AVCaptureSession 只被一个线程动、只拆一次
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.cleanupSessionOnQueue()
            guard let callback else { return }
            DispatchQueue.main.async {
                callback(failure.message)
            }
        }
    }

    /// 摘观察者 + 停会话 + 拆输入输出（只在 sessionQueue 上调用；幂等，teardown 只做一次）
    private func cleanupSessionOnQueue() {
        removeObservers()
        guard sessionActive else { return }
        sessionActive = false
        if session.isRunning {
            session.stopRunning()
        }
        output.setSampleBufferDelegate(nil, queue: nil)
        teardownSession()
    }

    private func removeObservers() {
        lock.lock()
        let pending = observers
        observers = []
        lock.unlock()
        let center = NotificationCenter.default
        for observer in pending {
            center.removeObserver(observer)
        }
    }

    /// 拆掉会话里的输入 / 输出，避免会话与摄像头残留（仅在 sessionQueue 上调用）
    private func teardownSession() {
        session.beginConfiguration()
        for input in session.inputs {
            session.removeInput(input)
        }
        for output in session.outputs {
            session.removeOutput(output)
        }
        session.commitConfiguration()
    }

    deinit {
        removeObservers()
    }

    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard isRunning, sampleBuffer.isValid,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = ciContext.createCGImage(image, from: image.extent) else { return }
        onFrame?(cgImage)
    }
}


/// 本机当前摄像头探测（AVFoundation 实查；纯逻辑决策见 `CameraRecordingPolicy` / `RecordingCameraOption`）
enum RecordingCameraProbe {
    /// 有没有可用的视频采集设备（与 `AVCaptureCameraCapture.start()` 的挑设备顺序一致）。
    /// 只用设备枚举 / 发现会话，**不看也不请求权限**（不会触发系统摄像头授权弹窗）；
    /// 控制条每次打开（进入录屏选区 / 重新打开录屏选项）都会现调一次，不缓存。
    static func isCameraAvailable() -> Bool {
        if AVCaptureDevice.default(for: .video) != nil { return true }
        if AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified) != nil { return true }
        // 外接 USB 摄像头 / 接力摄像头（macOS 14+ 的设备类型；老系统上 default(for:) 已覆盖默认摄像头）
        if #available(macOS 14.0, *) {
            let session = AVCaptureDevice.DiscoverySession(deviceTypes: [.external, .continuityCamera],
                                                           mediaType: .video,
                                                           position: .unspecified)
            return !session.devices.isEmpty
        }
        return false
    }

    /// 摄像头权限状态（映射成纯逻辑枚举，不弹系统框）
    static func authorization() -> CameraRecordingAuthorization {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .authorized
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }
}
