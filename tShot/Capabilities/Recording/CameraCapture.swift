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

/// CameraCapturing 的 AVFoundation 实现：AVCaptureSession + 默认摄像头 + AVCaptureVideoDataOutput，
/// 输出 32BGRA 帧并转成 CGImage（画中画合成时直接画进视频帧）。
/// 回调在私有串行队列上发生；`alwaysDiscardsLateVideoFrames` 丢掉来不及处理的旧帧。
final class AVCaptureCameraCapture: NSObject, CameraCapturing, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let sampleQueue = DispatchQueue(label: "tShot.recording.camera")
    private let lock = NSLock()
    private let ciContext = CIContext(options: [.workingColorSpace: NSNull()])

    private var running = false
    private var callback: ((CGImage) -> Void)?
    private var failureCallback: ((String) -> Void)?
    /// 采集会话 / 设备断开观察者（start 注册，stop / 断开时摘掉）
    private var observers: [NSObjectProtocol] = []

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
        return running
    }

    func start() throws {
        guard !isRunning else { return }

        // 1. 摄像头设备：默认视频设备 → 内置广角 → 任意视频设备
        let device = AVCaptureDevice.default(for: .video)
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
        guard let device else {
            throw RecordingError.cameraUnavailable
        }

        // 2. 构造输入
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw RecordingError.cameraFailed(error.localizedDescription)
        }

        // 3. 配置输出：32BGRA 便于转 CGImage 与合成；丢旧帧不堵队列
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
            throw RecordingError.cameraFailed(L10n.t("采集会话不接受摄像头输入", "Capture session rejected the camera input"))
        }
        session.addInput(input)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            teardownSession()
            throw RecordingError.cameraFailed(L10n.t("采集会话不接受摄像头输出", "Capture session rejected the camera output"))
        }
        session.addOutput(output)
        session.commitConfiguration()

        // 4. 录制中摄像头被拔掉 / 会话运行出错：收掉会话并回调 onFailure（录制照常，只少画中画），
        //    不能把旧帧留在画面上一直冻结着烧进视频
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
        lock.unlock()

        // 5. 启动：startRunning 是阻塞调用；起不来就清掉配置并报错
        lock.lock()
        running = true
        lock.unlock()
        session.startRunning()
        guard session.isRunning else {
            stop()
            throw RecordingError.cameraFailed(L10n.t("摄像头会话启动失败", "Camera session failed to start"))
        }
    }

    func stop() {
        lock.lock()
        let wasRunning = running
        running = false
        lock.unlock()
        removeObservers()
        guard wasRunning else { return }

        if session.isRunning {
            session.stopRunning()
        }
        output.setSampleBufferDelegate(nil, queue: nil)
        teardownSession()
    }

    /// 运行中失败（设备被拔掉 / 会话运行出错）：只处理一次，清掉会话并在主线程回调 onFailure。
    /// 不改 onFrame（上层负责摘掉回调并清画中画帧）。
    private func handleRuntimeFailure(_ message: String) {
        lock.lock()
        let wasRunning = running
        running = false
        let callback = failureCallback
        lock.unlock()
        guard wasRunning else { return }
        removeObservers()
        // 会话收尾放到采集队列（不在系统通知线程 / 主线程上做阻塞的 stopRunning / 配置变更）
        sampleQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.output.setSampleBufferDelegate(nil, queue: nil)
            self.teardownSession()
            DispatchQueue.main.async {
                callback?(message)
            }
        }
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

    /// 拆掉会话里的输入 / 输出，避免会话与摄像头残留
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


/// 本机当前摄像头探测（AVFoundation 实查；纯逻辑决策见 `CameraRecordingPolicy`）
enum RecordingCameraProbe {
    /// 有没有可用的视频采集设备（与 `AVCaptureCameraCapture.start()` 的挑设备顺序一致）
    static func isCameraAvailable() -> Bool {
        AVCaptureDevice.default(for: .video) != nil
            || AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified) != nil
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
