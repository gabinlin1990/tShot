import Foundation

extension ScreenRecorder {
    /// App 里用的一份：ScreenCaptureKit 取帧 + AVFoundation H.264 MP4 写入
    static func live() -> ScreenRecorder {
        ScreenRecorder(
            stream: ScreenCaptureKitStream(),
            makeWriter: { AssetWriterVideoWriter() }
        )
    }
}
