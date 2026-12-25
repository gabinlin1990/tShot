import Foundation

extension ScreenRecorder {
    /// App 里用的一份：ScreenCaptureKit 取帧 + 按格式选写入器（MP4 = AVFoundation H.264/HEVC / GIF、HEIC 动图 = ImageIO）
    /// + 可选 AVFoundation 麦克风采集（按所选设备 ID）+ 可选 AVFoundation 摄像头采集（画中画）
    static func live(overlay: RecordingOverlayState = RecordingOverlayState()) -> ScreenRecorder {
        ScreenRecorder(
            stream: ScreenCaptureKitStream(),
            makeWriter: { format in
                switch format {
                case .mp4, .hevc: return AssetWriterVideoWriter()
                case .gif, .heics: return AnimatedImageVideoWriter()
                }
            },
            makeMicrophone: { deviceID in AVCaptureMicrophoneCapture(deviceID: deviceID) },
            makeCamera: { AVCaptureCameraCapture() },
            overlay: overlay
        )
    }
}
