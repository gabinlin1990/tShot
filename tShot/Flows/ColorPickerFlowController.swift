import Cocoa
import os

private let colorPickerLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "ColorPicker")

/// 全局取色流程（热键 / 菜单「取色」触发，不进截图选区）：
/// 直接调系统颜色采集器 `NSColorSampler` —— 不冻结画面、天然跨屏，吸得到 hover 态 / 动画中间色；
/// 不用自己抓屏，也不需要屏幕录制权限。
/// 选到颜色后按当前取色格式（HEX / RGB / HSL）写剪贴板、记进最近取色、顶部轻提示；
/// Esc / 右键取消由系统采集器处理（回调 nil）。
/// 截图遮罩里的 `C`（冻结画面上取光标处颜色）仍走遮罩内置放大镜，不经过这里。
final class ColorPickerFlowController {
    /// 系统采集器（持有到回调返回；nil = 当前没在取色）
    private var sampler: NSColorSampler?

    /// 是否有取色流程在进行（系统采集器开着）——截图 / 录屏入口据此互斥
    var isBusy: Bool { sampler != nil }

    // MARK: - 入口

    /// 开始一次全局取色（热键 / 菜单都走这里）；正在取色时忽略
    func start() {
        guard sampler == nil else { return }
        let sampler = NSColorSampler()
        self.sampler = sampler
        colorPickerLogger.info("全局取色：打开系统颜色采集器")
        sampler.show { [weak self] color in
            if Thread.isMainThread {
                self?.finish(color: color)
            } else {
                DispatchQueue.main.async { self?.finish(color: color) }
            }
        }
    }

    /// 系统采集器回调（选到颜色 / nil = 取消）：写剪贴板 + 记最近取色 + 轻提示
    func finish(color: NSColor?) {
        sampler = nil
        guard let color else {
            colorPickerLogger.info("全局取色：已取消")
            return
        }
        guard let sample = ColorMagnifier.sample(from: color) else {
            colorPickerLogger.error("全局取色：颜色转换失败")
            NSSound.beep()
            return
        }
        let value = ColorCopyFormatStore.load().string(for: sample)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        RecentColorStore.record(sample)
        colorPickerLogger.info("已取色并复制: \(value, privacy: .public)")
        AutomationToastPresenter.shared.show(message: L10n.t("已复制颜色 %@", "Color copied: %@", String(describing: (value))))
    }
}
