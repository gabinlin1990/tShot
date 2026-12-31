import Foundation

/// 摄像头权限状态（纯 Swift 映射 AVAuthorizationStatus，便于单测；真实状态见 `RecordingCameraProbe`）
enum CameraRecordingAuthorization: Equatable, Sendable {
    case authorized
    case notDetermined
    case denied
    case restricted
}

/// 开始录制前对摄像头画中画选项的处理方式（纯逻辑，可单测）
enum CameraRecordingAction: Equatable, Sendable {
    /// 选项没开：完全不碰摄像头（不查权限、不弹提示）
    case skip
    /// 有摄像头且已授权：照常叠画中画
    case capture
    /// 有摄像头但还没问过：异步 requestAccess 等结果再决定
    case requestAccess
    /// 本机没有可用摄像头：本次录制不叠画中画继续，**不请求摄像头权限**，非阻塞轻提示一次
    case skipNoCameraNotice
    /// 有摄像头但拒绝 / 受限：本次录制不叠画中画继续，弹提示引导去系统设置
    case skipPermissionAlert
}

/// 摄像头画中画 + 选项的纯决策（不依赖 AVFoundation，可单测）。
/// 顺序很重要：先看有没有摄像头，再看权限——本机根本没摄像头时不去 requestAccess，
/// 避免对着不存在的设备弹系统摄像头授权框（或拿一份无意义的权限状态去弹「没有摄像头权限」）。
enum CameraRecordingPolicy {
    static func action(showsCamera: Bool,
                       cameraAvailable: Bool,
                       authorization: CameraRecordingAuthorization) -> CameraRecordingAction {
        guard showsCamera else { return .skip }
        guard cameraAvailable else { return .skipNoCameraNotice }
        switch authorization {
        case .authorized: return .capture
        case .notDetermined: return .requestAccess
        case .denied, .restricted: return .skipPermissionAlert
        }
    }

    /// 这次录制最终是否会尝试叠画中画（没有摄像头 / 权限拒绝 / 选项关 → false，画面与声音照常录）
    static func effectiveShowsCamera(showsCamera: Bool,
                                     cameraAvailable: Bool,
                                     authorization: CameraRecordingAuthorization) -> Bool {
        switch action(showsCamera: showsCamera, cameraAvailable: cameraAvailable, authorization: authorization) {
        case .capture, .requestAccess: return true
        case .skip, .skipNoCameraNotice, .skipPermissionAlert: return false
        }
    }
}

/// 控制条上「镜头」开关的呈现（纯逻辑，可单测）：
/// - 有可用摄像头：开关可点，按用户保存的偏好显示开 / 关；
/// - 没有可用摄像头：开关置灰（不可点）显示为关，**本次录制**不叠画中画（`effectiveShowsCamera = false`），
///   但用户保存的偏好 `preferredShowsCamera` 原样保留 —— 下次插上摄像头再打开选项仍按原偏好恢复。
struct CameraOptionPresentation: Equatable, Sendable {
    /// 开关能否点（没摄像头时置灰）
    let isEnabled: Bool
    /// 开关显示为开（带 ✓；没摄像头时恒为关）
    let isOn: Bool
    /// 本次录制实际是否叠画中画
    let effectiveShowsCamera: Bool
    /// 用户保存的偏好（不因没摄像头被改掉）
    let preferredShowsCamera: Bool
}

/// 「镜头」选项 + 摄像头可用性的纯决策（不依赖 AVFoundation，可单测）
enum RecordingCameraOption {
    static func presentation(preferredShowsCamera: Bool, cameraAvailable: Bool) -> CameraOptionPresentation {
        let enabled = cameraAvailable
        return CameraOptionPresentation(isEnabled: enabled,
                                        isOn: enabled && preferredShowsCamera,
                                        effectiveShowsCamera: enabled && preferredShowsCamera,
                                        preferredShowsCamera: preferredShowsCamera)
    }

    /// 按开关呈现得到「本次录制用」的选项（没摄像头时 showsCamera 强制 false）
    static func effectiveOptions(from options: RecordingOptions,
                                 cameraAvailable: Bool) -> RecordingOptions {
        var result = options
        result.showsCamera = presentation(preferredShowsCamera: options.showsCamera,
                                          cameraAvailable: cameraAvailable).effectiveShowsCamera
        return result
    }

    /// 「开始录制」时写回偏好的选项：本次可能因没摄像头把 showsCamera 降级成 false，
    /// 但存盘的偏好要保留用户上次的选择（下次有摄像头时按原偏好恢复），其它字段照本次的存。
    static func optionsToPersistOnStart(startOptions: RecordingOptions,
                                        savedPreference: RecordingOptions) -> RecordingOptions {
        var result = startOptions
        result.showsCamera = savedPreference.showsCamera
        return result
    }
}

/// 「每次打开录屏选项（就绪控制条）重新探测摄像头」的状态机（探针可注入、可计次，纯逻辑可单测）。
/// 语义：每次打开（`willShow`）都现探一次、不缓存上次结果；已打开期间重复 showReady（拖选区时重新贴放）
/// 不重复探测；`didClose()`（起倒计时 / 开始录制 / 关闭）后下次打开会重新探测。
final class RecordingCameraAvailabilityModel {
    private let probe: () -> Bool
    /// 已探测次数（测试用它确认每次重新打开都重探）
    private(set) var probeCount = 0
    private(set) var isCameraAvailable = false
    private var isOpen = false

    init(probe: @escaping () -> Bool) {
        self.probe = probe
    }

    /// 打开录屏选项时调用：本次打开第一次 → 重新探测；已开着再调 → 沿用本次结果
    @discardableResult
    func willShow() -> Bool {
        guard !isOpen else { return isCameraAvailable }
        isOpen = true
        probeCount += 1
        isCameraAvailable = probe()
        return isCameraAvailable
    }

    /// 选项界面收起 / 开始录制 / 关闭：下次打开重新探测
    func didClose() {
        isOpen = false
    }

    /// 按当前探测结果给出「镜头」开关呈现
    func presentation(preferredShowsCamera: Bool) -> CameraOptionPresentation {
        RecordingCameraOption.presentation(preferredShowsCamera: preferredShowsCamera,
                                           cameraAvailable: isCameraAvailable)
    }
}
