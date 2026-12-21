import Cocoa

extension NSScreen {
    /// 这块屏对应的 CGDirectDisplayID，用来和 ScreenCaptureKit 的 SCDisplay 对上号
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
