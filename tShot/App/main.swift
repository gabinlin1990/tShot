

import Cocoa

// OCR 子进程隔离入口：必须在 NSApplication 初始化之前（helper 只跑识别、不启动 UI/事件循环）
if OCRHelper.shouldRun() {
    OCRHelper.runAsHelperAndExit()
}

// 导出子进程入口：必须在主进程的 NSApplication 初始化之前
// （helper 只跑一次 GIF / HEIC 导出：读 stdin 请求 → RecordingTrimmer → 写 stdout 终态 → 退出，不启动 UI / 事件循环）
if ExportHelper.shouldRun() {
    ExportHelper.runAsHelperAndExit()
}

// 贴图子进程入口：必须在主进程的 NSApplication 初始化之前
// （helper 只跑贴图窗口：自己起一个 accessory 的 NSApplication，不建 AppDelegate / 状态栏 / 热键）
if PinHelper.shouldRun() {
    PinHelper.runAsHelperAndExit()
}

// 长截图子进程入口：抓帧 / 配准 / 画布都在 helper 里（不开窗，不初始化 NSApplication，只跑主队列 + NSScreen）
if LongCaptureHelper.shouldRun() {
    LongCaptureHelper.runAsHelperAndExit()
}

// 录屏子进程入口：必须在主进程的 NSApplication 初始化之前
// （helper 只跑录屏主体 ScreenRecorder：自己起一个 accessory 的 NSApplication，不建 AppDelegate / 状态栏 / 热键）
if RecordHelper.shouldRun() {
    RecordHelper.runAsHelperAndExit()
}

// 选字 helper 子进程入口：必须在主进程的 NSApplication 初始化之前
// （helper 只跑一次选字面板：自己起一个 accessory 的 NSApplication，建无边框面板 + VisionKit Live Text 覆盖层，
// 用户复制 / Esc / 点外面 / 空闲超时后退出，VisionKit 的进程内缓存随进程退出整块回收）
if LiveTextHelper.shouldRun() {
    MainActor.assumeIsolated {
        LiveTextHelper.runAsHelperAndExit()
    }
}

// 界面 helper 子进程入口：必须在主进程的 NSApplication 初始化之前
// （helper 只跑设置窗 / 历史窗 / 首次引导 / OCR 结果面板这四个标准 AppKit 控件窗口：
// 自己起一个 accessory 的 NSApplication，不建 AppDelegate / 状态栏 / 热键）
if UIHelper.shouldRun() {
    UIHelper.runAsHelperAndExit()
}

let app = NSApplication.shared
// 双变体（direct 非沙盒 / store 沙盒）：非沙盒首次启动把旧沙盒容器里的偏好与数据一次性复制过来。
// 必须在 AppDelegate() 之前：AppDelegate 的存储属性初始化（HotKeyConfig.load 等）就要读用户偏好，
// 晚于这里（例如 applicationDidFinishLaunching）会先把旧值读丢；也早于任何 ShelfStore / 字体缓存 / 通知读取。
// 沙盒运行、没有旧容器、已迁移过都直接跳过；读取被 TCC 拒绝时只在日志里记一笔，不阻塞启动。
SandboxMigration.runAtLaunch()
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
