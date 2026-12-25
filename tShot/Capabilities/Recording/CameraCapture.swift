import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation

/// 摄像头采集接口：录制画中画用。启动后最新画面经 `onFrame` 回调成 CGImage（回调线程由实现决定）。
protocol CameraCapturing: AnyObject {
    /// 采集回调（最新一帧摄像头画面）
    var onFrame: ((CGImage) -> Void)? { get set }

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

        // 4. 启动：startRunning 是阻塞调用；起不来就清掉配置并报错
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
        guard wasRunning else { return }

        if session.isRunning {
            session.stopRunning()
        }
        output.setSampleBufferDelegate(nil, queue: nil)
        teardownSession()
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
