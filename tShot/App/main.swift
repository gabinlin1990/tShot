

import Cocoa

// OCR 子进程隔离入口：必须在 NSApplication 初始化之前（helper 只跑识别、不启动 UI/事件循环）
if OCRHelper.shouldRun() {
    OCRHelper.runAsHelperAndExit()
}

// 贴图子进程入口：必须在主进程的 NSApplication 初始化之前
// （helper 只跑贴图窗口：自己起一个 accessory 的 NSApplication，不建 AppDelegate / 状态栏 / 热键）
if PinHelper.shouldRun() {
    PinHelper.runAsHelperAndExit()
}

// 长截图子进程入口：抓帧 / 配准 / 画布都在 helper 里（同样自己起一个 accessory 的 NSApplication）
if LongCaptureHelper.shouldRun() {
    LongCaptureHelper.runAsHelperAndExit()
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
