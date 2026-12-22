import Foundation

extension ScreenRecorder {
    /// App 里用的一份：ScreenCaptureKit 取帧 + 按格式选写入器（MP4 = AVFoundation H.264 / GIF = ImageIO）+ 可选 AVFoundation 麦克风采集
    static func live() -> ScreenRecorder {
        ScreenRecorder(
            stream: ScreenCaptureKitStream(),
            makeWriter: { format in
                switch format {
                case .mp4: return AssetWriterVideoWriter()
                case .gif: return GIFVideoWriter()
                }
            },
            makeMicrophone: { AVCaptureMicrophoneCapture() }
        )
    }
}
