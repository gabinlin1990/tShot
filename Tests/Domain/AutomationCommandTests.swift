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
    tb.expect(AutomationCommand.pinLatest.requiresIdleFlows, "贴图在流程占用时也拒绝")
    tb.expect(AutomationCommand.history.requiresIdleFlows, "历史窗口在流程占用时也拒绝")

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
    tb.expect(AutomationPolicy.rejection(for: .history, busy: idle) == nil, "空闲时历史窗口放行")
    for busy in [AutomationBusyState(capture: true), AutomationBusyState(recording: true),
                 AutomationBusyState(colorPicker: true)] {
        for command in AutomationCommand.allCases {
            tb.expectEqual(AutomationPolicy.rejection(for: command, busy: busy), .busy,
                           "流程占用时 \(command.rawValue) 拒绝")
        }
    }
    tb.expectEqual(AutomationBusyState(capture: true, recording: false, colorPicker: false).isAnyBusy, true,
                   "任一流忙 = isAnyBusy")
    tb.expectEqual(AutomationBusyState().isAnyBusy, false, "全闲 = 不忙")

    // MARK: 4.1) 待发队列：上限 8、超限丢最旧、保留原始来源与顺序
    tb.expectEqual(PendingAutomationQueue.defaultCapacity, 8, "待发自动化命令上限 8 条")
    let queuedCommands: [AutomationCommand] = [.capture, .captureFullScreen, .captureWindow, .ocr,
                                               .colorPicker, .pinLatest, .history, .repeatLast]
    var queue = PendingAutomationQueue()
    var unexpectedDrops: [PendingAutomationCommand] = []
    for (index, command) in queuedCommands.enumerated() {
        let source: AutomationSource = index.isMultiple(of: 2) ? .url : .shortcut
        if let dropped = queue.enqueue(command, source: source) {
            unexpectedDrops.append(dropped)
        }
    }
    tb.expect(unexpectedDrops.isEmpty, "未超过 8 条不丢弃")
    tb.expectEqual(queue.entries.count, 8, "上限内保留全部 8 条")
    let overflowDrop = queue.enqueue(.capture, source: .shortcut)
    tb.expectEqual(overflowDrop, PendingAutomationCommand(command: .capture, source: .url),
                   "第 9 条入队丢弃最旧命令并保留它的原始来源 .url")
    tb.expectEqual(queue.entries.count, 8, "超出上限后仍只保留 8 条")
    let drained = queue.drain()
    tb.expectEqual(drained.count, 8, "drain 取出全部待发命令")
    tb.expectEqual(drained.first, PendingAutomationCommand(command: .captureFullScreen, source: .shortcut),
                   "丢弃最旧后首条为原第 2 条，原始来源 .shortcut 保留")
    tb.expectEqual(drained.last, PendingAutomationCommand(command: .capture, source: .shortcut),
                   "drain 末条为新入队命令，原始来源 .shortcut 保留")
    tb.expect(queue.entries.isEmpty, "drain 后队列清空")
    tb.expectEqual(drained.filter { $0.source == .url }.count, 3, "drain 后保留 3 条 URL 来源")
    tb.expectEqual(drained.filter { $0.source == .shortcut }.count, 5, "drain 后保留 5 条快捷指令来源")

    // MARK: 4.2) URL 来源确认策略：快捷指令不弹；URL 默认需确认；仅「总是允许」持久化
    let defaults = UserDefaults.standard
    let oldAllowAlways = defaults.object(forKey: AutomationURLPolicy.allowAlwaysDefaultsKey)
    defer {
        if let oldAllowAlways {
            defaults.set(oldAllowAlways, forKey: AutomationURLPolicy.allowAlwaysDefaultsKey)
        } else {
            defaults.removeObject(forKey: AutomationURLPolicy.allowAlwaysDefaultsKey)
        }
    }
    AutomationURLPolicy.allowAlwaysEnabled = false
    for command in AutomationCommand.allCases {
        tb.expectEqual(AutomationURLPolicy.decision(for: command, source: .url, allowAlways: false),
                       .needConfirm, "URL 来源默认必须确认：\(command.rawValue)")
        tb.expectEqual(AutomationURLPolicy.decision(for: command, source: .url, allowAlways: true),
                       .allowed, "URL 来源已总是允许直接放行：\(command.rawValue)")
        tb.expectEqual(AutomationURLPolicy.decision(for: command, source: .shortcut, allowAlways: false),
                       .allowed, "快捷指令来源不弹确认：\(command.rawValue)")
        tb.expectEqual(AutomationURLPolicy.decision(for: command, source: .shortcut, allowAlways: true),
                       .allowed, "快捷指令来源已总是允许也不受影响：\(command.rawValue)")
        tb.expect(!command.localizedName.isEmpty, "动作有本地化名称：\(command.rawValue)")
    }
    for command in AutomationCommand.allCases {
        tb.expectEqual(AutomationURLPolicy.decision(for: command, source: .url, allowAlways: false, choice: .allowOnce),
                       .allowed, "允许一次仅放行当次：\(command.rawValue)")
        tb.expectEqual(AutomationURLPolicy.decision(for: command, source: .url, allowAlways: false, choice: .alwaysAllow),
                       .allowed, "总是允许放行：\(command.rawValue)")
        tb.expectEqual(AutomationURLPolicy.decision(for: command, source: .url, allowAlways: false, choice: .deny),
                       .denied, "拒绝不执行：\(command.rawValue)")
        tb.expectEqual(AutomationURLPolicy.decision(for: command, source: .shortcut, allowAlways: false, choice: .deny),
                       .allowed, "快捷指令即使带拒绝选择也不受影响：\(command.rawValue)")
    }
    tb.expect(!AutomationURLPolicy.persistsAlwaysAllow(.allowOnce), "允许一次不持久化")
    tb.expect(AutomationURLPolicy.persistsAlwaysAllow(.alwaysAllow), "总是允许持久化")
    tb.expect(!AutomationURLPolicy.persistsAlwaysAllow(.deny), "拒绝不持久化")
    tb.expectEqual(AutomationURLPolicy.decision(for: .capture, source: .url, allowAlways: true, choice: .deny),
                   .allowed, "已总是允许后不再走到确认选择")
    tb.expectEqual(AutomationURLPolicy.allowAlwaysDefaultsKey, "tShot.automation.urlAllowAlways",
                   "总是允许的 UserDefaults 键名明确唯一")
    tb.expectEqual(AutomationURLPolicy.allowAlwaysEnabled, false, "默认不是总是允许")
    AutomationURLPolicy.allowAlwaysEnabled = true
    tb.expect(AutomationURLPolicy.allowAlwaysEnabled, "总是允许写入 UserDefaults")
    tb.expectEqual(AutomationURLPolicy.decision(for: .capture, source: .url,
                                                allowAlways: AutomationURLPolicy.allowAlwaysEnabled),
                   .allowed, "持久化后后续 URL 来源不再确认")
    AutomationURLPolicy.allowAlwaysEnabled = false
    tb.expectEqual(AutomationURLPolicy.decision(for: .capture, source: .url,
                                                allowAlways: AutomationURLPolicy.allowAlwaysEnabled),
                   .needConfirm, "关闭持久化后恢复逐次确认")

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
