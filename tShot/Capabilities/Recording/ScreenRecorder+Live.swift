import Foundation

extension ScreenRecorder {
    /// App 里用的一份：ScreenCaptureKit 取帧 + AVFoundation H.264 MP4 写入 + 可选 AVFoundation 麦克风采集
    static func live() -> ScreenRecorder {
        ScreenRecorder(
            stream: ScreenCaptureKitStream(),
            makeWriter: { AssetWriterVideoWriter() },
            makeMicrophone: { AVCaptureMicrophoneCapture() }
        )
    }
}
