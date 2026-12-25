import Foundation

private let tb = TestBed("AutomationCommandTests.swift")

// 系统级自动化入口纯逻辑单测：动作表 / URL 解析 / 互斥策略 / 错误文案（中英文）。
func runAutomationCommandTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let oldRaw = UserDefaults.standard.string(forKey: L10n.defaultsKey)
    defer {
        if let oldRaw {
            UserDefaults.standard.set(oldRaw, forKey: L10n.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: L10n.defaultsKey)
        }
    }

    // MARK: 1) 动作表
    tb.expectEqual(AutomationCommand.allCases.count, 8, "v1 共 8 个自动化动作")
    tb.expectEqual(AutomationCommand.urlScheme, "tshot", "URL scheme = tshot")
    for command in AutomationCommand.allCases {
        let url = URL(string: "tshot://\(command.rawValue)")!
        tb.expectEqual(AutomationURLParser.command(from: url), .success(command), "动作 \(command.rawValue) URL 往返")
    }
    tb.expectEqual(AutomationCommand.captureFullScreen.rawValue, "capture-fullscreen", "多词动作 kebab-case")
    tb.expectEqual(AutomationCommand.colorPicker.rawValue, "color-picker", "取色动作 kebab-case")
    tb.expectEqual(AutomationCommand.pinLatest.rawValue, "pin-latest", "贴图动作 kebab-case")
    tb.expectEqual(AutomationCommand.ocr.rawValue, "ocr", "OCR 动作")
    tb.expectEqual(AutomationCommand.history.rawValue, "history", "历史动作")
    tb.expectEqual(AutomationCommand.repeatLast.rawValue, "repeat-last", "重复上次动作")

    // 是否占用交互流程
    tb.expect(AutomationCommand.capture.requiresIdleFlows, "截图需要空闲流程")
    tb.expect(AutomationCommand.captureFullScreen.requiresIdleFlows, "全屏截图需要空闲流程")
    tb.expect(AutomationCommand.captureWindow.requiresIdleFlows, "窗口截图需要空闲流程")
    tb.expect(AutomationCommand.ocr.requiresIdleFlows, "OCR 需要空闲流程")
    tb.expect(AutomationCommand.colorPicker.requiresIdleFlows, "取色需要空闲流程")
    tb.expect(AutomationCommand.repeatLast.requiresIdleFlows, "重复上次需要空闲流程")
    tb.expect(!AutomationCommand.pinLatest.requiresIdleFlows, "贴图不占用交互流程")
    tb.expect(!AutomationCommand.history.requiresIdleFlows, "历史窗口不占用交互流程")

    // MARK: 2) URL 解析：合法变体
    tb.expectEqual(AutomationURLParser.command(from: URL(string: "TSHOT://CAPTURE")!), .success(.capture),
                   "scheme / host 大小写不敏感")
    tb.expectEqual(AutomationURLParser.command(from: URL(string: "tshot://capture/")!), .success(.capture),
                   "允许末尾单个斜杠")
    tb.expectEqual(AutomationURLParser.command(from: URL(string: "tshot:capture")!), .success(.capture),
                   "省略 host 的 tshot:capture 也接受")
    tb.expectEqual(AutomationURLParser.command(from: URL(string: "tshot:///capture")!), .success(.capture),
                   "省略 host 的 tshot:///capture 也接受")
    tb.expectEqual(AutomationURLParser.command(from: URL(string: "tshot://capture?")!), .success(.capture),
                   "空 query 不算参数")

    // MARK: 3) URL 解析：拒绝路径
    tb.expectEqual(AutomationURLParser.command(from: URL(string: "https://capture")!),
                   .failure(.unknownScheme("https")), "非 tshot scheme 拒绝")
    tb.expectEqual(AutomationURLParser.command(from: URL(string: "tshot://unknown")!),
                   .failure(.unknownAction("unknown")), "未知动作拒绝")
    tb.expectEqual(AutomationURLParser.command(from: URL(string: "tshot://")!),
                   .failure(.unknownAction("")), "空动作拒绝")
    tb.expectEqual(AutomationURLParser.command(from: URL(string: "tshot://capture?delay=3")!),
                   .failure(.unsupportedParameter("delay")), "带 query 参数拒绝")
    tb.expectEqual(AutomationURLParser.command(from: URL(string: "tshot://capture?x=1")!),
                   .failure(.unsupportedParameter("x")), "带未知参数拒绝")
    tb.expectEqual(AutomationURLParser.command(from: URL(string: "tshot://capture#frag")!),
                   .failure(.unsupportedParameter("fragment")), "带 fragment 拒绝")
    tb.expectEqual(AutomationURLParser.command(from: URL(string: "tshot://capture/extra")!),
                   .failure(.unsupportedParameter("path")), "额外路径拒绝")
    tb.expectEqual(AutomationURLParser.command(from: URL(string: "tshot://capture:8080")!),
                   .failure(.malformedURL), "带端口拒绝")
    tb.expectEqual(AutomationURLParser.command(from: URL(string: "tshot://user@capture")!),
                   .failure(.malformedURL), "带 user 拒绝")

    // MARK: 4) 互斥策略
    let idle = AutomationBusyState()
    tb.expect(AutomationPolicy.rejection(for: .capture, busy: idle) == nil, "空闲时截图放行")
    tb.expect(AutomationPolicy.rejection(for: .pinLatest, busy: idle) == nil, "空闲时贴图放行")
    for busy in [AutomationBusyState(capture: true), AutomationBusyState(recording: true),
                 AutomationBusyState(colorPicker: true)] {
        for command in AutomationCommand.allCases where command.requiresIdleFlows {
            tb.expectEqual(AutomationPolicy.rejection(for: command, busy: busy), .busy,
                           "流程占用时 \(command.rawValue) 拒绝")
        }
        tb.expect(AutomationPolicy.rejection(for: .pinLatest, busy: busy) == nil, "贴图不受流程占用影响")
        tb.expect(AutomationPolicy.rejection(for: .history, busy: busy) == nil, "历史窗口不受流程占用影响")
    }
    tb.expectEqual(AutomationBusyState(capture: true, recording: false, colorPicker: false).isAnyBusy, true,
                   "任一流忙 = isAnyBusy")
    tb.expectEqual(AutomationBusyState().isAnyBusy, false, "全闲 = 不忙")

    // MARK: 5) 错误文案中英文
    L10n.language = .simplifiedChinese
    tb.expectEqual(AutomationError.unknownAction("bogus").errorDescription, "未知的自动化动作：bogus",
                   "中文：未知动作文案")
    tb.expectEqual(AutomationError.unsupportedParameter("delay").errorDescription, "自动化动作不支持参数：delay",
                   "中文：不支持参数文案")
    tb.expectEqual(AutomationError.busy.errorDescription, "tShot 正有其它操作在进行，请稍后再试", "中文：忙碌文案")
    tb.expectEqual(AutomationError.appNotReady.errorDescription, "tShot 尚未准备好", "中文：未就绪文案")
    tb.expectEqual(AutomationError.unknownScheme("https").errorDescription, "不支持的自动化协议：https",
                   "中文：协议文案")
    tb.expectEqual(AutomationError.malformedURL.errorDescription, "自动化链接格式无效", "中文：格式文案")

    L10n.language = .english
    tb.expectEqual(AutomationError.unknownAction("bogus").errorDescription, "Unknown automation action: bogus",
                   "英文：未知动作文案")
    tb.expectEqual(AutomationError.unsupportedParameter("delay").errorDescription,
                   "Automation action does not support parameter: delay", "英文：不支持参数文案")
    tb.expectEqual(AutomationError.busy.errorDescription,
                   "tShot is busy with another action. Try again when it finishes.", "英文：忙碌文案")
    tb.expectEqual(AutomationError.appNotReady.errorDescription, "tShot is not ready yet", "英文：未就绪文案")
    tb.expectEqual(AutomationError.unknownScheme("https").errorDescription, "Unsupported automation scheme: https",
                   "英文：协议文案")
    tb.expectEqual(AutomationError.malformedURL.errorDescription, "Invalid automation URL", "英文：格式文案")
    for error in [AutomationError.malformedURL, .unknownScheme("https"), .unknownAction("bogus"),
                  .unsupportedParameter("x"), .busy, .appNotReady] {
        let english = error.errorDescription ?? ""
        let leaked = english.unicodeScalars.contains {
            (0x3400...0x4DBF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value)
        }
        tb.expect(!leaked, "英文自动化错误文案无中文残留（\(english)）")
    }

    if tb.failures == 0 {
        print("✅ 系统级自动化入口（动作表 / URL 解析 / 互斥策略） \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 系统级自动化入口 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
