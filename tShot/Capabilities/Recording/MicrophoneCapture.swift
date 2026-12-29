import AVFoundation
import CoreMedia
import Foundation

/// 麦克风采集接口：按需启动 / 停止，采集到的 LPCM 音频样本经 `onSample` 回调（回调线程由实现决定）。
/// 默认实现 AVCaptureMicrophoneCapture（AVCaptureSession）；
/// 单测 / 以后换实现（比如 AudioUnit）只换实现，ScreenRecorder 不用动。
protocol MicrophoneCapturing: AnyObject {
    /// 采集回调（LPCM CMSampleBuffer，自带主机时钟 PTS）
    var onSample: ((CMSampleBuffer) -> Void)? { get set }

    /// 启动采集；无设备 / 输入输出不被接受 / 会话启动失败抛清晰错误（RecordingError.microphoneUnavailable / .microphoneFailed）
    func start() throws

    /// 停止采集（幂等：没启动 / 重复调用都不报错；停完不留会话与设备占用）
    func stop()
}

/// 麦克风输入设备枚举（设置 → 录屏 → 音频输入设备下拉用）
enum MicrophoneDeviceCatalog {
    private static let cacheLock = NSLock()
    /// 上次枚举成功的设备列表（进程内缓存；nil = 还没枚举成功过）
    private static var cached: [MicrophoneDevice]?

    /// 当前可用（已连接）的麦克风设备，按系统顺序
    static func availableDevices() -> [MicrophoneDevice] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        return discovery.devices
            .filter { $0.hasMediaType(.audio) }
            .map { MicrophoneDevice(id: $0.uniqueID, name: $0.localizedName) }
    }

    /// 上次枚举成功的设备列表（同进程缓存；设置页先用它立即渲染，nil = 还没枚举过）
    static func cachedDevices() -> [MicrophoneDevice]? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cached
    }

    /// 后台枚举：首次会冷启动 AVFoundation 并 XPC 问媒体服务（~100–140ms），不能放在设置页构建的主线程上；
    /// 完成后回主线程回调，并把结果写进进程内缓存（之后 `cachedDevices()` 直接可用）
    static func loadDevicesAsync(_ completion: @escaping ([MicrophoneDevice]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let devices = availableDevices()
            cacheLock.lock()
            cached = devices
            cacheLock.unlock()
            DispatchQueue.main.async { completion(devices) }
        }
    }
}

/// MicrophoneCapturing 的 AVFoundation 实现：
/// AVCaptureSession + AVCaptureDevice（按 deviceID 找，找不到 / 没指定用系统默认）+ AVCaptureAudioDataOutput，
/// 输出 48kHz 单声道 Float32 LPCM（与写入器的 AAC 音轨匹配；混音/立体声转换交给 RecordingAudioMixer）。
/// 回调在私有串行队列上发生。
final class AVCaptureMicrophoneCapture: NSObject, MicrophoneCapturing, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()
    private let sampleQueue = DispatchQueue(label: "tShot.recording.microphone")
    private let lock = NSLock()
    /// 指定麦克风的唯一 ID（nil = 系统默认；设备不在了回退默认）
    private let deviceID: String?

    private var running = false
    private var callback: ((CMSampleBuffer) -> Void)?

    init(deviceID: String? = nil) {
        self.deviceID = deviceID
        super.init()
    }

    /// 线程安全读写：flow 主线程设置、采集队列读取
    var onSample: ((CMSampleBuffer) -> Void)? {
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

        // 1. 找麦克风设备：指定了 deviceID 且设备还在就用它，否则回退系统默认（没设备直接报清晰错误）
        let selected = deviceID.flatMap { AVCaptureDevice(uniqueID: $0) }
        guard let device = selected ?? AVCaptureDevice.default(for: .audio) else {
            throw RecordingError.microphoneUnavailable
        }

        // 2. 构造设备输入
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw RecordingError.microphoneFailed(error.localizedDescription)
        }

        // 3. 配置会话：音频输出统一成 48kHz 单声道 Float32 LPCM（混音器会转成立体声 / 与系统声对齐）
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        output.setSampleBufferDelegate(self, queue: sampleQueue)

        session.beginConfiguration()
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw RecordingError.microphoneFailed(L10n.t("采集会话不接受麦克风输入", "Capture session rejected the microphone input"))
        }
        session.addInput(input)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            teardownSession()
            throw RecordingError.microphoneFailed(L10n.t("采集会话不接受音频输出", "Capture session rejected the audio output"))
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
            throw RecordingError.microphoneFailed(L10n.t("麦克风会话启动失败", "Microphone session failed to start"))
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

    /// 拆掉会话里的输入 / 输出，避免会话与设备残留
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

    // MARK: - AVCaptureAudioDataOutputSampleBufferDelegate

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard isRunning, sampleBuffer.isValid else { return }
        onSample?(sampleBuffer)
    }
}

// MARK: - 权限状态映射（纯枚举 → AVFoundation）

extension MicrophoneAuthorizationStatus {
    /// 系统当前的麦克风授权状态（不弹窗，只查询）
    static func current() -> MicrophoneAuthorizationStatus {
        map(AVCaptureDevice.authorizationStatus(for: .audio))
    }

    /// AVAuthorizationStatus → 纯 Swift 枚举
    static func map(_ status: AVAuthorizationStatus) -> MicrophoneAuthorizationStatus {
        switch status {
        case .authorized: return .authorized
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }
}
