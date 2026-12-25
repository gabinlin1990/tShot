import Foundation

/// 可选麦克风输入设备（纯数据；真实枚举见 MicrophoneCapture.swift 的 MicrophoneDeviceCatalog）
struct MicrophoneDevice: Equatable, Sendable {
    /// 设备唯一 ID（AVCaptureDevice.uniqueID）
    var id: String
    /// 面向用户的名字（AVCaptureDevice.localizedName）
    var name: String
}

/// 麦克风权限状态（纯 Swift 映射 AVAuthorizationStatus，便于单测；真实状态在 MicrophoneCapture.swift 里读）
enum MicrophoneAuthorizationStatus: Equatable, Sendable {
    case authorized
    case notDetermined
    case denied
    case restricted
}

/// 开始录制前对麦克风选项的处理方式
enum MicrophoneAuthorizationAction: Equatable, Sendable {
    /// 已授权：正常采集麦克风
    case capture
    /// 还没问过：异步 requestAccess 等结果再决定
    case requestAccess
    /// 拒绝 / 受限：弹提示引导去系统设置，本次录制剔除麦克风继续（不中止录制）
    case skipWithAlert
    /// 选项没开：完全不碰麦克风（不查权限、不弹提示）
    case skip
}

/// 麦克风权限 + 选项的纯决策（不依赖 AVFoundation，可单测）
enum MicrophoneCapturePolicy {
    /// 这次开始录制该怎么处理麦克风
    static func action(capturesMicrophone: Bool,
                       authorization: MicrophoneAuthorizationStatus) -> MicrophoneAuthorizationAction {
        guard capturesMicrophone else { return .skip }
        switch authorization {
        case .authorized: return .capture
        case .notDetermined: return .requestAccess
        case .denied, .restricted: return .skipWithAlert
        }
    }

    /// 本次录制最终是否带麦克风（权限不够 / 选项关 → false，画面与系统声音照常录）
    static func effectiveCapturesMicrophone(capturesMicrophone: Bool,
                                            authorization: MicrophoneAuthorizationStatus) -> Bool {
        action(capturesMicrophone: capturesMicrophone, authorization: authorization) == .capture
    }
}
