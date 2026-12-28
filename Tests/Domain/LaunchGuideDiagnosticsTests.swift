import Carbon.HIToolbox
import Foundation

private let tb = TestBed("LaunchGuideDiagnosticsTests.swift")

// 发布向单测：FirstLaunchGuide（首次启动标记 + 引导文案）、LaunchAtLoginStore（支持判定 / 状态映射）、
// DiagnosticsReport（诊断信息纯文本拼装）

func runLaunchGuideDiagnosticsTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: - 1) 首次启动标记
    // ============================================================

    let suiteName = "tShot.tests.firstLaunchGuide"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)

    tb.expect(FirstLaunchGuide.shouldShow(defaults: defaults), "没标记 → 首次启动要弹引导")
    FirstLaunchGuide.markSeen(defaults: defaults)
    tb.expect(!FirstLaunchGuide.shouldShow(defaults: defaults), "写过标记 → 不再弹")
    FirstLaunchGuide.markSeen(defaults: defaults)
    tb.expect(!FirstLaunchGuide.shouldShow(defaults: defaults), "重复写标记仍然是不弹")
    FirstLaunchGuide.reset(defaults: defaults)
    tb.expect(FirstLaunchGuide.shouldShow(defaults: defaults), "清标记 → 又能弹（排查 / 单测用）")

    // 标记键带版本号，方便以后想重新引导时换键
    tb.expect(FirstLaunchGuide.seenKey.contains(".v1"), "标记键带版本后缀")
    defaults.set(true, forKey: FirstLaunchGuide.seenKey)
    tb.expect(!FirstLaunchGuide.shouldShow(defaults: defaults), "键名对得上（写裸 key 也生效）")

    // ============================================================
    // MARK: - 2) 引导文案
    // ============================================================

    tb.expect(!FirstLaunchGuide.title().isEmpty, "引导标题非空")
    tb.expect(!FirstLaunchGuide.subtitle().isEmpty, "引导副标题非空")
    tb.expect(!FirstLaunchGuide.footer().isEmpty, "引导底部说明非空")

    let rows = FirstLaunchGuide.hotkeyRows(capture: .defaultValue, recording: .recordingDefaultValue, pin: .pinDefaultValue)
    tb.expectEqual(rows.count, 10, "引导列出 10 个热键（截图 / 全屏 / 窗口 / 录屏 / 全屏录屏 / 窗口录屏 / 贴图 / 历史截图 / 文字识别 / 取色）")
    tb.expectEqual(rows.count, FirstLaunchGuide.hotkeyRowCount, "引导热键行数与窗口高度计数一致")
    tb.expectEqual(rows[0].value, HotKeyConfig.defaultValue.displayString, "第一行 = 截图热键")
    tb.expectEqual(rows[1].value, HotKeyConfig.fullScreenDefaultValue.displayString, "第二行 = 全屏截图热键")
    tb.expectEqual(rows[2].value, HotKeyConfig.windowDefaultValue.displayString, "第三行 = 窗口截图热键")
    tb.expectEqual(rows[3].value, HotKeyConfig.recordingDefaultValue.displayString, "第四行 = 录屏热键")
    tb.expectEqual(rows[4].value, HotKeyConfig.fullScreenRecordingDefaultValue.displayString, "第五行 = 全屏录屏热键")
    tb.expectEqual(rows[5].value, HotKeyConfig.windowRecordingDefaultValue.displayString, "第六行 = 窗口录屏热键")
    tb.expectEqual(rows[6].value, HotKeyConfig.pinDefaultValue.displayString, "第七行 = 贴图热键")
    tb.expectEqual(rows[7].value, HotKeyConfig.historyDefaultValue.displayString, "第八行 = 历史截图热键")
    tb.expectEqual(rows[8].value, HotKeyConfig.ocrDefaultValue.displayString, "第九行 = 文字识别热键")
    tb.expectEqual(rows[9].value, HotKeyConfig.colorPickerDefaultValue.displayString, "第十行 = 取色热键")
    tb.expect(rows.allSatisfy { !$0.title.isEmpty }, "热键行名字都非空")
    tb.expectEqual(Set(rows.map(\.title)).count, 10, "十行名字互不相同")
    // 换成自定义热键 → 引导跟着显示新的
    let custom = HotKeyConfig(keyCode: UInt32(kVK_ANSI_9), modifiers: UInt32(controlKey | shiftKey))
    let customRows = FirstLaunchGuide.hotkeyRows(capture: custom, recording: .recordingDefaultValue, pin: .pinDefaultValue)
    tb.expectEqual(customRows[0].value, custom.displayString, "引导显示当前生效的热键（改过就跟新值）")
    let customWindow = FirstLaunchGuide.hotkeyRows(capture: .defaultValue, window: custom,
                                                   recording: .recordingDefaultValue, pin: .pinDefaultValue)
    tb.expectEqual(customWindow[2].value, custom.displayString, "窗口截图自定义热键也跟着显示")
    let customRecordingRows = FirstLaunchGuide.hotkeyRows(capture: .defaultValue, recording: .recordingDefaultValue,
                                                          fullScreenRecording: custom, windowRecording: custom,
                                                          pin: .pinDefaultValue)
    tb.expectEqual(customRecordingRows[4].value, custom.displayString, "全屏录屏自定义热键也跟着显示")
    tb.expectEqual(customRecordingRows[5].value, custom.displayString, "窗口录屏自定义热键也跟着显示")
    let customColorRows = FirstLaunchGuide.hotkeyRows(capture: .defaultValue, recording: .recordingDefaultValue,
                                                      pin: .pinDefaultValue, colorPicker: custom)
    tb.expectEqual(customColorRows[9].value, custom.displayString, "取色自定义热键也跟着显示")

    let grantedText = FirstLaunchGuide.permissionText(granted: true)
    let deniedText = FirstLaunchGuide.permissionText(granted: false)
    tb.expect(!grantedText.isEmpty && !deniedText.isEmpty, "权限状态文案都非空")
    tb.expect(grantedText != deniedText, "已授权 / 未授权文案不同")

    // 引导窗要明确：菜单栏图标可显示 / 设置在哪 / 权限怎么给
    let menuBarHint = FirstLaunchGuide.menuBarIconHint()
    tb.expect(!menuBarHint.isEmpty, "菜单栏图标说明非空")
    tb.expect(menuBarHint.contains(L10n.t("通用", "General")), "菜单栏图标说明写明 设置 → 通用")
    tb.expect(menuBarHint.contains(L10n.t("状态栏", "Menu Bar")), "菜单栏图标说明写明 状态栏 分区")
    let settingsHint = FirstLaunchGuide.settingsHint()
    tb.expect(!settingsHint.isEmpty, "设置入口说明非空")
    tb.expect(settingsHint.contains("⌘,") && settingsHint.contains("tShot.app"),
              "设置入口说明写明 ⌘, 与再次打开 tShot.app")
    let howTo = FirstLaunchGuide.screenRecordingHowTo()
    tb.expect(!howTo.isEmpty, "屏幕录制授权步骤非空")
    tb.expect(howTo.contains(L10n.t("隐私与安全性", "Privacy & Security")) && howTo.contains("tShot"),
              "屏幕录制步骤写明 系统设置 → 隐私与安全性 → 屏幕录制 并勾选 tShot")
    let otherPermissions = FirstLaunchGuide.otherPermissionsHint()
    tb.expect(!otherPermissions.isEmpty, "其他权限说明非空")
    tb.expect(otherPermissions.contains(L10n.t("麦克风", "Microphone")), "其他权限说明写明麦克风")
    tb.expect(!StatusBarVisibility.checkboxTitle().isEmpty, "菜单栏图标开关文案非空")

    // ============================================================
    // MARK: - 3) 开机自启：支持判定（非 .app 环境安全降级）
    // ============================================================

    tb.expect(LaunchAtLoginStore.isSupported(bundlePath: "/Applications/tShot.app"),
              "位于 /Applications 的 .app 包 → 支持")
    tb.expect(LaunchAtLoginStore.isSupported(bundlePath: "/Applications/tShot.app/Contents/MacOS/tShot"),
              ".app 包里的可执行文件 → 支持")
    tb.expect(!LaunchAtLoginStore.isSupported(bundlePath: "/Users/x/tShot/.build-tests/tests"),
              "单测可执行文件（非 .app）→ 不支持")
    tb.expect(!LaunchAtLoginStore.isSupported(bundlePath: "/tmp/apple-script"),
              "路径里带 app 字样但不是 .app 包 → 不支持")

    // 状态映射
    tb.expectEqual(LaunchAtLoginStore.state(supported: false, status: .enabled), .unsupported,
                   "非 .app 环境 → 一律 unsupported（开关禁用）")
    tb.expectEqual(LaunchAtLoginStore.state(supported: true, status: .notRegistered), .disabled, "未注册 → 关")
    tb.expectEqual(LaunchAtLoginStore.state(supported: true, status: .enabled), .enabled, "已注册 → 开")
    tb.expectEqual(LaunchAtLoginStore.state(supported: true, status: .requiresApproval), .requiresApproval,
                   "待用户允许 → requiresApproval")
    tb.expectEqual(LaunchAtLoginStore.state(supported: true, status: .notFound), .disabled, "找不到 → 关")

    tb.expect(LaunchAtLoginStore.State.enabled.isOn, "enabled → 开关为开")
    tb.expect(LaunchAtLoginStore.State.requiresApproval.isOn, "requiresApproval → 开关为开")
    tb.expect(!LaunchAtLoginStore.State.disabled.isOn, "disabled → 开关为关")
    tb.expect(!LaunchAtLoginStore.State.unsupported.isOn, "unsupported → 开关为关")

    // 说明文字：每个状态都有、且可用/不可用文案不同
    let hints = [
        LaunchAtLoginStore.hintText(for: .unsupported),
        LaunchAtLoginStore.hintText(for: .disabled),
        LaunchAtLoginStore.hintText(for: .enabled),
        LaunchAtLoginStore.hintText(for: .requiresApproval)
    ]
    tb.expect(hints.allSatisfy { !$0.isEmpty }, "每个状态都有说明文字")
    tb.expect(hints[0] != hints[1], "不支持 / 可用两种状态的说明不同")
    tb.expect(hints[3] != hints[1], "待用户允许的说明与普通关闭不同")

    // 系统状态整数映射（与 SMAppService.Status rawValue 对齐）
    tb.expectEqual(LaunchAtLoginStore.SystemStatus(rawValue: 0), .notRegistered, "rawValue 0 → notRegistered")
    tb.expectEqual(LaunchAtLoginStore.SystemStatus(rawValue: 1), .enabled, "rawValue 1 → enabled")
    tb.expectEqual(LaunchAtLoginStore.SystemStatus(rawValue: 2), .requiresApproval, "rawValue 2 → requiresApproval")
    tb.expectEqual(LaunchAtLoginStore.SystemStatus(rawValue: 3), .notFound, "rawValue 3 → notFound")
    tb.expect(LaunchAtLoginStore.SystemStatus(rawValue: 99) == nil, "未知 rawValue → nil（调用方回退）")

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
    input.autoSaveDirectory = "/Users/x/Desktop/private-project"
    input.imageFormat = "JPEG"
    input.imageQuality = "Low"
    input.recordingSaveBehavior = "Folder"
    input.recordingDirectory = "/Users/x/Movies/tShot"
    input.recordingVideoFormat = "MP4"
    input.launchAtLogin = .enabled

    let text = DiagnosticsReport.text(input)
    let lines = text.split(separator: "\n").map(String.init)

    tb.expect(text.contains("tShot 2.3 (45)"), "含版本号与 build（实际首行 \(lines.first ?? "")）")
    tb.expect(text.contains("macOS 26.0"), "含 macOS 版本")
    tb.expect(text.contains("简体中文"), "含界面语言")
    tb.expect(text.contains(L10n.t("已授权", "granted")), "含屏幕录制权限状态（已授权）")
    tb.expect(text.contains(HotKeyConfig.defaultValue.displayString), "含截图热键")
    tb.expect(text.contains(HotKeyConfig.fullScreenDefaultValue.displayString), "含全屏截图热键")
    tb.expect(text.contains(HotKeyConfig.windowDefaultValue.displayString), "含窗口截图热键")
    tb.expect(text.contains(HotKeyConfig.recordingDefaultValue.displayString), "含录屏热键")
    tb.expect(text.contains(HotKeyConfig.fullScreenRecordingDefaultValue.displayString), "含全屏录屏热键")
    tb.expect(text.contains(HotKeyConfig.windowRecordingDefaultValue.displayString), "含窗口录屏热键")
    tb.expect(text.contains(HotKeyConfig.pinDefaultValue.displayString), "含贴图热键")
    tb.expect(text.contains(HotKeyConfig.historyDefaultValue.displayString), "含历史截图热键")
    tb.expect(text.contains(HotKeyConfig.ocrDefaultValue.displayString), "含文字识别热键")
    tb.expect(text.contains(HotKeyConfig.colorPickerDefaultValue.displayString), "含取色热键")
    tb.expect(text.contains("HSL"), "含取色格式")
    tb.expect(text.contains(ConfirmAction.pin.shortTitle), "含确认动作")
    tb.expect(text.contains(L10n.t("开", "on")), "含自动保存开关状态")
    tb.expect(text.contains("~/…"), "家目录路径脱敏为 ~/…")
    tb.expect(!text.contains("/Users/x"), "诊断信息不泄露用户名 / 家目录绝对路径")
    tb.expect(!text.contains("Desktop") && !text.contains("private-project"), "诊断信息不泄露具体目录名")
    tb.expect(!text.contains("/Users/x/Movies/tShot"), "录屏保存目录同样脱敏")
    tb.expect(text.contains("JPEG"), "含图片格式")
    tb.expect(text.contains("Low"), "含图片质量")
    tb.expect(text.contains("MP4"), "含视频格式")
    tb.expect(text.contains(input.ocrAccuracy), "含 OCR 精度")
    tb.expect(text.contains("3 / 12"), "含暂存当前 / 上限")
    tb.expect(text.contains("2"), "含贴图数量")
    tb.expect(text.contains(DiagnosticsReport.launchAtLoginText(.enabled)), "含开机自启状态")
    tb.expectEqual(lines.count, 14, "共 14 行（都是有标签的信息行）")

    // 未授权 / 自动保存关 → 文案跟着变
    var offInput = input
    offInput.screenRecordingGranted = false
    offInput.autoSaveEnabled = false
    offInput.autoSaveDirectory = ""
    offInput.launchAtLogin = .unsupported
    let offText = DiagnosticsReport.text(offInput)
    tb.expect(offText.contains(L10n.t("未授权", "not granted")), "未授权时显示未授权")
    tb.expect(offText.contains(L10n.t("关", "off")), "自动保存关时显示关")
    tb.expect(offText.contains("-"), "目录为空时用 - 占位")
    tb.expect(offText.contains(DiagnosticsReport.launchAtLoginText(.unsupported)), "非 .app 环境标不可用")

    // 路径脱敏纯逻辑：空 / 家目录 / 其它绝对路径 / 相对路径
    tb.expectEqual(DiagnosticsReport.redactedPath(""), "-", "空路径 → -")
    tb.expectEqual(DiagnosticsReport.redactedPath("   "), "-", "空白路径 → -")
    tb.expectEqual(DiagnosticsReport.redactedPath("~/Pictures/tShot"), "~/…", "~ 开头路径脱敏")
    tb.expectEqual(DiagnosticsReport.redactedPath("/Users/alice/Desktop"), "~/…", "/Users 路径脱敏")
    tb.expectEqual(DiagnosticsReport.redactedPath("/home/bob/work"), "~/…", "/home 路径脱敏")
    tb.expectEqual(DiagnosticsReport.redactedPath("/tmp/rec"), "…", "其它绝对路径脱敏为 …")
    tb.expectEqual(DiagnosticsReport.redactedPath("/Volumes/Private Disk/out"), "…", "外置卷路径脱敏为 …")
    tb.expectEqual(DiagnosticsReport.redactedPath("relative/path"), "…", "相对路径脱敏为 …")
    // 非家目录路径在整段诊断信息里也不泄露细节
    var otherDirInput = input
    otherDirInput.autoSaveDirectory = "/tmp/secret-folder"
    otherDirInput.recordingDirectory = "/Volumes/MyDisk/private"
    let otherDirText = DiagnosticsReport.text(otherDirInput)
    tb.expect(!otherDirText.contains("secret-folder") && !otherDirText.contains("MyDisk"),
              "非家目录路径也不泄露目录名")
    tb.expect(otherDirText.contains("(…)"), "非家目录路径显示 …")

    // 四种开机自启状态都有文字，且互不相同
    let states: [LaunchAtLoginStore.State] = [.unsupported, .disabled, .enabled, .requiresApproval]
    let texts = states.map { DiagnosticsReport.launchAtLoginText($0) }
    tb.expect(texts.allSatisfy { !$0.isEmpty }, "每种开机自启状态都有文字")
    tb.expectEqual(Set(texts).count, 4, "四种状态文字互不相同")

    // 空的可选字段（语言 / OCR 精度）不产生空行
    var bare = DiagnosticsReport.Input()
    bare.macOSVersion = "macOS 26.0"
    let bareLines = DiagnosticsReport.text(bare).split(separator: "\n").map(String.init)
    tb.expectEqual(bareLines.count, 9, "语言 / OCR 精度为空时少两行（不出现空标签行）")
    tb.expect(bareLines.allSatisfy { !$0.trimmingCharacters(in: .whitespaces).hasSuffix(":") },
              "没有「标签: 」这种空值行")

    defaults.removePersistentDomain(forName: suiteName)

    // ============================================================
    // MARK: - 4) 屏幕录制权限提示策略（ScreenPermissionPromptPolicy）
    // ============================================================

    let permSuite = "tShot.tests.screenPermissionPrompt"
    let permDefaults = UserDefaults(suiteName: permSuite)!
    permDefaults.removePersistentDomain(forName: permSuite)

    tb.expect(ScreenPermissionPromptPolicy.shouldRequestSystemPrompt(granted: false, defaults: permDefaults),
              "没请求过、未授权 → 第一次允许弹系统授权弹窗")
    tb.expect(!ScreenPermissionPromptPolicy.shouldRequestSystemPrompt(granted: true, defaults: permDefaults),
              "已授权 → 不弹系统授权弹窗")
    ScreenPermissionPromptPolicy.markRequested(defaults: permDefaults)
    tb.expect(!ScreenPermissionPromptPolicy.shouldRequestSystemPrompt(granted: false, defaults: permDefaults),
              "已请求过且仍未授权（用户拒绝）→ 不再弹系统授权弹窗")
    tb.expect(ScreenPermissionPromptPolicy.shouldRequestSystemPrompt(granted: true, defaults: permDefaults)
                == false && permDefaults.object(forKey: ScreenPermissionPromptPolicy.requestedKey) == nil,
              "授权成功 → 清掉「已请求」标记（以后权限被关掉还能再弹一次）")
    ScreenPermissionPromptPolicy.markRequested(defaults: permDefaults)
    ScreenPermissionPromptPolicy.clearRequested(defaults: permDefaults)
    tb.expect(ScreenPermissionPromptPolicy.shouldRequestSystemPrompt(granted: false, defaults: permDefaults),
              "清掉标记后、未授权 → 又能弹一次系统弹窗")
    tb.expect(ScreenPermissionPromptPolicy.requestedKey.contains(".v1"), "标记键带版本后缀")

    permDefaults.removePersistentDomain(forName: permSuite)

    // ============================================================
    // MARK: - 5) 遮罩焦点看门狗策略（MaskFocusPolicy）
    // ============================================================

    let selfID = "com.tshot.app"
    // 自己已经 active → 不用做任何事
    tb.expect(!MaskFocusPolicy.shouldReactivate(frontmostBundleID: selfID, isSelfActive: true, selfBundleID: selfID),
              "自己已 active → 不重激活")
    tb.expect(!MaskFocusPolicy.shouldReactivate(frontmostBundleID: "com.apple.finder", isSelfActive: true,
                                                selfBundleID: selfID),
              "已 active 时不看前台是谁，都不动")
    // 普通 App 抢了焦点（或前台查不到 / 前台是自己但没激活）→ 抢回来，让 Esc 重新生效
    tb.expect(MaskFocusPolicy.shouldReactivate(frontmostBundleID: "com.apple.finder", isSelfActive: false,
                                               selfBundleID: selfID),
              "前台是别的普通 App → 重激活（夺回 Esc）")
    tb.expect(MaskFocusPolicy.shouldReactivate(frontmostBundleID: selfID, isSelfActive: false, selfBundleID: selfID),
              "前台是自己但没激活 → 重激活")
    tb.expect(MaskFocusPolicy.shouldReactivate(frontmostBundleID: nil, isSelfActive: false, selfBundleID: selfID),
              "拿不到前台信息（前台进程刚退出）→ 重激活")
    // 系统弹窗类进程在前台 → 绝不抢（抢了用户点不动弹窗，整屏像卡死）
    for dialog in ["com.apple.UserNotificationCenter", "com.apple.systemuiserver", "com.apple.loginwindow",
                   "com.apple.notificationcenterui", "com.apple.SecurityAgent"] {
        tb.expect(MaskFocusPolicy.isSystemDialog(bundleID: dialog), "\(dialog) 算系统弹窗")
        tb.expect(!MaskFocusPolicy.shouldReactivate(frontmostBundleID: dialog, isSelfActive: false,
                                                    selfBundleID: selfID),
                  "\(dialog) 在前台 → 不重激活（不抢系统弹窗的焦点）")
    }
    tb.expect(MaskFocusPolicy.isSystemDialog(bundleID: "com.apple.SystemUIServer"), "bundle id 大小写不敏感")
    tb.expect(!MaskFocusPolicy.isSystemDialog(bundleID: nil), "nil 不算系统弹窗")
    tb.expect(!MaskFocusPolicy.isSystemDialog(bundleID: ""), "空串不算系统弹窗")
    // 不按 com.apple. 前缀一刀切：Finder / Dock 这类普通系统 UI 仍然可以抢回焦点
    tb.expect(!MaskFocusPolicy.isSystemDialog(bundleID: "com.apple.finder") && !MaskFocusPolicy.isSystemDialog(bundleID: "com.apple.dock"),
              "Finder / Dock 不算系统弹窗")
    tb.expect(!MaskFocusPolicy.isSystemDialog(bundleID: "com.example.app"), "普通第三方 App 不算系统弹窗")
    tb.expect(!MaskFocusPolicy.isSystemDialog(bundleID: "com.apple.UserNotificationCenterX"),
              "白名单是精确匹配，不是前缀匹配")
    tb.expect(MaskFocusPolicy.systemDialogBundleIDs.count >= 5
                && MaskFocusPolicy.systemDialogBundleIDs.allSatisfy { !$0.isEmpty },
              "白名单非空且没有空项")

    if tb.failures == 0 {
        print("✅ 首次引导 / 开机自启 / 诊断信息 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 首次引导 / 开机自启 / 诊断信息 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
