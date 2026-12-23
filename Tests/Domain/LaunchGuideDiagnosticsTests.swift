import Carbon.HIToolbox
import Foundation

// 发布向单测：FirstLaunchGuide（首次启动标记 + 引导文案）、LaunchAtLoginStore（支持判定 / 状态映射）、
// DiagnosticsReport（诊断信息纯文本拼装）
private var lgdFailures = 0
private var lgdChecks = 0

private func lgdExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    lgdChecks += 1
    if !condition {
        lgdFailures += 1
        print("  ✗ LaunchGuideDiagnosticsTests.swift:\(line)  \(message)")
    }
}

private func lgdExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    lgdExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

func runLaunchGuideDiagnosticsTests() -> Int {
    lgdFailures = 0
    lgdChecks = 0

    // ============================================================
    // MARK: - 1) 首次启动标记
    // ============================================================

    let suiteName = "tShot.tests.firstLaunchGuide"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)

    lgdExpect(FirstLaunchGuide.shouldShow(defaults: defaults), "没标记 → 首次启动要弹引导")
    FirstLaunchGuide.markSeen(defaults: defaults)
    lgdExpect(!FirstLaunchGuide.shouldShow(defaults: defaults), "写过标记 → 不再弹")
    FirstLaunchGuide.markSeen(defaults: defaults)
    lgdExpect(!FirstLaunchGuide.shouldShow(defaults: defaults), "重复写标记仍然是不弹")
    FirstLaunchGuide.reset(defaults: defaults)
    lgdExpect(FirstLaunchGuide.shouldShow(defaults: defaults), "清标记 → 又能弹（排查 / 单测用）")

    // 标记键带版本号，方便以后想重新引导时换键
    lgdExpect(FirstLaunchGuide.seenKey.contains(".v1"), "标记键带版本后缀")
    defaults.set(true, forKey: FirstLaunchGuide.seenKey)
    lgdExpect(!FirstLaunchGuide.shouldShow(defaults: defaults), "键名对得上（写裸 key 也生效）")

    // ============================================================
    // MARK: - 2) 引导文案
    // ============================================================

    lgdExpect(!FirstLaunchGuide.title().isEmpty, "引导标题非空")
    lgdExpect(!FirstLaunchGuide.subtitle().isEmpty, "引导副标题非空")
    lgdExpect(!FirstLaunchGuide.footer().isEmpty, "引导底部说明非空")

    let rows = FirstLaunchGuide.hotkeyRows(capture: .defaultValue, recording: .recordingDefaultValue, pin: .pinDefaultValue)
    lgdExpectEqual(rows.count, 8, "引导列出 8 个热键（截图 / 全屏 / 窗口 / 录屏 / 贴图 / 历史截图 / 文字识别 / 取色）")
    lgdExpectEqual(rows[0].value, HotKeyConfig.defaultValue.displayString, "第一行 = 截图热键")
    lgdExpectEqual(rows[1].value, HotKeyConfig.fullScreenDefaultValue.displayString, "第二行 = 全屏截图热键")
    lgdExpectEqual(rows[2].value, HotKeyConfig.windowDefaultValue.displayString, "第三行 = 窗口截图热键")
    lgdExpectEqual(rows[3].value, HotKeyConfig.recordingDefaultValue.displayString, "第四行 = 录屏热键")
    lgdExpectEqual(rows[4].value, HotKeyConfig.pinDefaultValue.displayString, "第五行 = 贴图热键")
    lgdExpectEqual(rows[5].value, HotKeyConfig.historyDefaultValue.displayString, "第六行 = 历史截图热键")
    lgdExpectEqual(rows[6].value, HotKeyConfig.ocrDefaultValue.displayString, "第七行 = 文字识别热键")
    lgdExpectEqual(rows[7].value, HotKeyConfig.colorPickerDefaultValue.displayString, "第八行 = 取色热键")
    lgdExpect(rows.allSatisfy { !$0.title.isEmpty }, "热键行名字都非空")
    lgdExpectEqual(Set(rows.map(\.title)).count, 8, "八行名字互不相同")
    // 换成自定义热键 → 引导跟着显示新的
    let custom = HotKeyConfig(keyCode: UInt32(kVK_ANSI_9), modifiers: UInt32(controlKey | shiftKey))
    let customRows = FirstLaunchGuide.hotkeyRows(capture: custom, recording: .recordingDefaultValue, pin: .pinDefaultValue)
    lgdExpectEqual(customRows[0].value, custom.displayString, "引导显示当前生效的热键（改过就跟新值）")
    let customWindow = FirstLaunchGuide.hotkeyRows(capture: .defaultValue, window: custom,
                                                   recording: .recordingDefaultValue, pin: .pinDefaultValue)
    lgdExpectEqual(customWindow[2].value, custom.displayString, "窗口截图自定义热键也跟着显示")
    let customColorRows = FirstLaunchGuide.hotkeyRows(capture: .defaultValue, recording: .recordingDefaultValue,
                                                      pin: .pinDefaultValue, colorPicker: custom)
    lgdExpectEqual(customColorRows[7].value, custom.displayString, "取色自定义热键也跟着显示")

    let grantedText = FirstLaunchGuide.permissionText(granted: true)
    let deniedText = FirstLaunchGuide.permissionText(granted: false)
    lgdExpect(!grantedText.isEmpty && !deniedText.isEmpty, "权限状态文案都非空")
    lgdExpect(grantedText != deniedText, "已授权 / 未授权文案不同")

    // ============================================================
    // MARK: - 3) 开机自启：支持判定（非 .app 环境安全降级）
    // ============================================================

    lgdExpect(LaunchAtLoginStore.isSupported(bundlePath: "/Applications/tShot.app"),
              "位于 /Applications 的 .app 包 → 支持")
    lgdExpect(LaunchAtLoginStore.isSupported(bundlePath: "/Applications/tShot.app/Contents/MacOS/tShot"),
              ".app 包里的可执行文件 → 支持")
    lgdExpect(!LaunchAtLoginStore.isSupported(bundlePath: "/Users/x/tShot/.build-tests/tests"),
              "单测可执行文件（非 .app）→ 不支持")
    lgdExpect(!LaunchAtLoginStore.isSupported(bundlePath: "/tmp/apple-script"),
              "路径里带 app 字样但不是 .app 包 → 不支持")

    // 状态映射
    lgdExpectEqual(LaunchAtLoginStore.state(supported: false, status: .enabled), .unsupported,
                   "非 .app 环境 → 一律 unsupported（开关禁用）")
    lgdExpectEqual(LaunchAtLoginStore.state(supported: true, status: .notRegistered), .disabled, "未注册 → 关")
    lgdExpectEqual(LaunchAtLoginStore.state(supported: true, status: .enabled), .enabled, "已注册 → 开")
    lgdExpectEqual(LaunchAtLoginStore.state(supported: true, status: .requiresApproval), .requiresApproval,
                   "待用户允许 → requiresApproval")
    lgdExpectEqual(LaunchAtLoginStore.state(supported: true, status: .notFound), .disabled, "找不到 → 关")

    lgdExpect(LaunchAtLoginStore.State.enabled.isOn, "enabled → 开关为开")
    lgdExpect(LaunchAtLoginStore.State.requiresApproval.isOn, "requiresApproval → 开关为开")
    lgdExpect(!LaunchAtLoginStore.State.disabled.isOn, "disabled → 开关为关")
    lgdExpect(!LaunchAtLoginStore.State.unsupported.isOn, "unsupported → 开关为关")

    // 说明文字：每个状态都有、且可用/不可用文案不同
    let hints = [
        LaunchAtLoginStore.hintText(for: .unsupported),
        LaunchAtLoginStore.hintText(for: .disabled),
        LaunchAtLoginStore.hintText(for: .enabled),
        LaunchAtLoginStore.hintText(for: .requiresApproval)
    ]
    lgdExpect(hints.allSatisfy { !$0.isEmpty }, "每个状态都有说明文字")
    lgdExpect(hints[0] != hints[1], "不支持 / 可用两种状态的说明不同")
    lgdExpect(hints[3] != hints[1], "待用户允许的说明与普通关闭不同")

    // 系统状态整数映射（与 SMAppService.Status rawValue 对齐）
    lgdExpectEqual(LaunchAtLoginStore.SystemStatus(rawValue: 0), .notRegistered, "rawValue 0 → notRegistered")
    lgdExpectEqual(LaunchAtLoginStore.SystemStatus(rawValue: 1), .enabled, "rawValue 1 → enabled")
    lgdExpectEqual(LaunchAtLoginStore.SystemStatus(rawValue: 2), .requiresApproval, "rawValue 2 → requiresApproval")
    lgdExpectEqual(LaunchAtLoginStore.SystemStatus(rawValue: 3), .notFound, "rawValue 3 → notFound")
    lgdExpect(LaunchAtLoginStore.SystemStatus(rawValue: 99) == nil, "未知 rawValue → nil（调用方回退）")

    // ============================================================
    // MARK: - 4) 诊断信息纯文本
    // ============================================================

    var input = DiagnosticsReport.Input()
    input.appVersion = "2.3"
    input.build = "45"
    input.macOSVersion = "macOS 26.0"
    input.language = "简体中文"
    input.screenRecordingGranted = true
    input.capture = .defaultValue
    input.recording = .recordingDefaultValue
    input.pin = .pinDefaultValue
    input.ocrAccuracy = OCROptionsStore.title(for: .accurate)
    input.colorFormat = ColorValueFormat.hsl.shortName
    input.shelfCount = 3
    input.shelfMaxCount = 12
    input.pinCount = 2
    input.confirmAction = .pin
    input.autoSaveEnabled = true
    input.autoSaveDirectory = "/Users/x/Desktop"
    input.imageFormat = "JPEG"
    input.imageQuality = "Low"
    input.recordingSaveBehavior = "Folder"
    input.recordingDirectory = "/Users/x/Movies/tShot"
    input.recordingVideoFormat = "MP4"
    input.launchAtLogin = .enabled

    let text = DiagnosticsReport.text(input)
    let lines = text.split(separator: "\n").map(String.init)

    lgdExpect(text.contains("tShot 2.3 (45)"), "含版本号与 build（实际首行 \(lines.first ?? "")）")
    lgdExpect(text.contains("macOS 26.0"), "含 macOS 版本")
    lgdExpect(text.contains("简体中文"), "含界面语言")
    lgdExpect(text.contains(L10n.t("已授权", "granted")), "含屏幕录制权限状态（已授权）")
    lgdExpect(text.contains(HotKeyConfig.defaultValue.displayString), "含截图热键")
    lgdExpect(text.contains(HotKeyConfig.fullScreenDefaultValue.displayString), "含全屏截图热键")
    lgdExpect(text.contains(HotKeyConfig.windowDefaultValue.displayString), "含窗口截图热键")
    lgdExpect(text.contains(HotKeyConfig.recordingDefaultValue.displayString), "含录屏热键")
    lgdExpect(text.contains(HotKeyConfig.pinDefaultValue.displayString), "含贴图热键")
    lgdExpect(text.contains(HotKeyConfig.historyDefaultValue.displayString), "含历史截图热键")
    lgdExpect(text.contains(HotKeyConfig.ocrDefaultValue.displayString), "含文字识别热键")
    lgdExpect(text.contains(HotKeyConfig.colorPickerDefaultValue.displayString), "含取色热键")
    lgdExpect(text.contains("HSL"), "含取色格式")
    lgdExpect(text.contains(ConfirmAction.pin.shortTitle), "含确认动作")
    lgdExpect(text.contains(L10n.t("开", "on")), "含自动保存开关状态")
    lgdExpect(text.contains("/Users/x/Desktop"), "含自动保存目录")
    lgdExpect(text.contains("JPEG"), "含图片格式")
    lgdExpect(text.contains("Low"), "含图片质量")
    lgdExpect(text.contains("/Users/x/Movies/tShot"), "含录屏保存目录")
    lgdExpect(text.contains("MP4"), "含视频格式")
    lgdExpect(text.contains(input.ocrAccuracy), "含 OCR 精度")
    lgdExpect(text.contains("3 / 12"), "含暂存当前 / 上限")
    lgdExpect(text.contains("2"), "含贴图数量")
    lgdExpect(text.contains(DiagnosticsReport.launchAtLoginText(.enabled)), "含开机自启状态")
    lgdExpectEqual(lines.count, 14, "共 14 行（都是有标签的信息行）")

    // 未授权 / 自动保存关 → 文案跟着变
    var offInput = input
    offInput.screenRecordingGranted = false
    offInput.autoSaveEnabled = false
    offInput.autoSaveDirectory = ""
    offInput.launchAtLogin = .unsupported
    let offText = DiagnosticsReport.text(offInput)
    lgdExpect(offText.contains(L10n.t("未授权", "not granted")), "未授权时显示未授权")
    lgdExpect(offText.contains(L10n.t("关", "off")), "自动保存关时显示关")
    lgdExpect(offText.contains("-"), "目录为空时用 - 占位")
    lgdExpect(offText.contains(DiagnosticsReport.launchAtLoginText(.unsupported)), "非 .app 环境标不可用")

    // 四种开机自启状态都有文字，且互不相同
    let states: [LaunchAtLoginStore.State] = [.unsupported, .disabled, .enabled, .requiresApproval]
    let texts = states.map { DiagnosticsReport.launchAtLoginText($0) }
    lgdExpect(texts.allSatisfy { !$0.isEmpty }, "每种开机自启状态都有文字")
    lgdExpectEqual(Set(texts).count, 4, "四种状态文字互不相同")

    // 空的可选字段（语言 / OCR 精度）不产生空行
    var bare = DiagnosticsReport.Input()
    bare.macOSVersion = "macOS 26.0"
    let bareLines = DiagnosticsReport.text(bare).split(separator: "\n").map(String.init)
    lgdExpectEqual(bareLines.count, 9, "语言 / OCR 精度为空时少两行（不出现空标签行）")
    lgdExpect(bareLines.allSatisfy { !$0.trimmingCharacters(in: .whitespaces).hasSuffix(":") },
              "没有「标签: 」这种空值行")

    defaults.removePersistentDomain(forName: suiteName)

    // ============================================================
    // MARK: - 4) 屏幕录制权限提示策略（ScreenPermissionPromptPolicy）
    // ============================================================

    let permSuite = "tShot.tests.screenPermissionPrompt"
    let permDefaults = UserDefaults(suiteName: permSuite)!
    permDefaults.removePersistentDomain(forName: permSuite)

    lgdExpect(ScreenPermissionPromptPolicy.shouldRequestSystemPrompt(granted: false, defaults: permDefaults),
              "没请求过、未授权 → 第一次允许弹系统授权弹窗")
    lgdExpect(!ScreenPermissionPromptPolicy.shouldRequestSystemPrompt(granted: true, defaults: permDefaults),
              "已授权 → 不弹系统授权弹窗")
    ScreenPermissionPromptPolicy.markRequested(defaults: permDefaults)
    lgdExpect(!ScreenPermissionPromptPolicy.shouldRequestSystemPrompt(granted: false, defaults: permDefaults),
              "已请求过且仍未授权（用户拒绝）→ 不再弹系统授权弹窗")
    lgdExpect(ScreenPermissionPromptPolicy.shouldRequestSystemPrompt(granted: true, defaults: permDefaults)
                == false && permDefaults.object(forKey: ScreenPermissionPromptPolicy.requestedKey) == nil,
              "授权成功 → 清掉「已请求」标记（以后权限被关掉还能再弹一次）")
    ScreenPermissionPromptPolicy.markRequested(defaults: permDefaults)
    ScreenPermissionPromptPolicy.clearRequested(defaults: permDefaults)
    lgdExpect(ScreenPermissionPromptPolicy.shouldRequestSystemPrompt(granted: false, defaults: permDefaults),
              "清掉标记后、未授权 → 又能弹一次系统弹窗")
    lgdExpect(ScreenPermissionPromptPolicy.requestedKey.contains(".v1"), "标记键带版本后缀")

    permDefaults.removePersistentDomain(forName: permSuite)

    if lgdFailures == 0 {
        print("✅ 首次引导 / 开机自启 / 诊断信息 \(lgdChecks) 项断言全部通过")
    } else {
        print("❌ 首次引导 / 开机自启 / 诊断信息 \(lgdFailures)/\(lgdChecks) 项断言失败")
    }
    return lgdFailures
}
