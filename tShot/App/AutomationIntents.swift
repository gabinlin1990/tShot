import AppKit
import AppIntents
import Foundation

/// 快捷指令动作的公共执行壳：只把命令交给 `AppDelegate` 的统一自动化路由（不复制流程逻辑）。
private enum AutomationIntentRunner {
    static func run(_ command: AutomationCommand) async throws {
        try await MainActor.run {
            guard let delegate = NSApp.delegate as? AppDelegate else {
                throw AutomationError.appNotReady
            }
            if let error = delegate.handleAutomationFromShortcut(command) {
                throw error
            }
        }
    }
}

/// 每个动作一个 `AppIntent`（按调用时序入口拆分，不做「一个动作加参数切换」）。
/// 标题 / 描述 / 短语走系统本地化资源（en / zh-Hans），运行期界面文案仍走 `L10n`。
private protocol AutomationAppIntent: AppIntent {
    static var automationCommand: AutomationCommand { get }
}

extension AutomationAppIntent {
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await AutomationIntentRunner.run(Self.automationCommand)
        return .result(dialog: "automation.action.dialog")
    }
}

struct CaptureIntent: AutomationAppIntent {
    static let automationCommand: AutomationCommand = .capture
    static let title: LocalizedStringResource = "automation.capture.title"
    static let description: IntentDescription? = "automation.action.description"
    static let openAppWhenRun: Bool = true
}

struct CaptureFullScreenIntent: AutomationAppIntent {
    static let automationCommand: AutomationCommand = .captureFullScreen
    static let title: LocalizedStringResource = "automation.capture-fullscreen.title"
    static let description: IntentDescription? = "automation.action.description"
    static let openAppWhenRun: Bool = true
}

struct CaptureWindowIntent: AutomationAppIntent {
    static let automationCommand: AutomationCommand = .captureWindow
    static let title: LocalizedStringResource = "automation.capture-window.title"
    static let description: IntentDescription? = "automation.action.description"
    static let openAppWhenRun: Bool = true
}

struct OCRIntent: AutomationAppIntent {
    static let automationCommand: AutomationCommand = .ocr
    static let title: LocalizedStringResource = "automation.ocr.title"
    static let description: IntentDescription? = "automation.action.description"
    static let openAppWhenRun: Bool = true
}

struct ColorPickerIntent: AutomationAppIntent {
    static let automationCommand: AutomationCommand = .colorPicker
    static let title: LocalizedStringResource = "automation.color-picker.title"
    static let description: IntentDescription? = "automation.action.description"
    static let openAppWhenRun: Bool = true
}

struct PinLatestIntent: AutomationAppIntent {
    static let automationCommand: AutomationCommand = .pinLatest
    static let title: LocalizedStringResource = "automation.pin-latest.title"
    static let description: IntentDescription? = "automation.action.description"
    static let openAppWhenRun: Bool = true
}

struct OpenHistoryIntent: AutomationAppIntent {
    static let automationCommand: AutomationCommand = .history
    static let title: LocalizedStringResource = "automation.history.title"
    static let description: IntentDescription? = "automation.action.description"
    static let openAppWhenRun: Bool = true
}

struct RepeatLastCaptureIntent: AutomationAppIntent {
    static let automationCommand: AutomationCommand = .repeatLast
    static let title: LocalizedStringResource = "automation.repeat-last.title"
    static let description: IntentDescription? = "automation.action.description"
    static let openAppWhenRun: Bool = true
}

/// 快捷指令 App 自动发现的动作（中英短语都带应用名，供 Siri / 聚焦 / 快捷指令调用）。
struct AutomationShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CaptureIntent(),
                    phrases: ["用 \(.applicationName) 截图", "Capture with \(.applicationName)"],
                    shortTitle: "automation.capture.title",
                    systemImageName: "camera.viewfinder")
        AppShortcut(intent: CaptureFullScreenIntent(),
                    phrases: ["用 \(.applicationName) 全屏截图", "Capture full screen with \(.applicationName)"],
                    shortTitle: "automation.capture-fullscreen.title",
                    systemImageName: "rectangle.dashed")
        AppShortcut(intent: CaptureWindowIntent(),
                    phrases: ["用 \(.applicationName) 窗口截图", "Capture window with \(.applicationName)"],
                    shortTitle: "automation.capture-window.title",
                    systemImageName: "macwindow")
        AppShortcut(intent: OCRIntent(),
                    phrases: ["用 \(.applicationName) 识别文字", "Recognize text with \(.applicationName)"],
                    shortTitle: "automation.ocr.title",
                    systemImageName: "text.viewfinder")
        AppShortcut(intent: ColorPickerIntent(),
                    phrases: ["用 \(.applicationName) 取色", "Pick color with \(.applicationName)"],
                    shortTitle: "automation.color-picker.title",
                    systemImageName: "eyedropper")
        AppShortcut(intent: PinLatestIntent(),
                    phrases: ["用 \(.applicationName) 贴图", "Pin screenshot with \(.applicationName)"],
                    shortTitle: "automation.pin-latest.title",
                    systemImageName: "pin")
        AppShortcut(intent: OpenHistoryIntent(),
                    phrases: ["用 \(.applicationName) 打开历史截图", "Open screenshot history with \(.applicationName)"],
                    shortTitle: "automation.history.title",
                    systemImageName: "clock.arrow.circlepath")
        AppShortcut(intent: RepeatLastCaptureIntent(),
                    phrases: ["用 \(.applicationName) 重复上次截图", "Repeat last capture with \(.applicationName)"],
                    shortTitle: "automation.repeat-last.title",
                    systemImageName: "arrow.counterclockwise")
    }
}
