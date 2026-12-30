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
