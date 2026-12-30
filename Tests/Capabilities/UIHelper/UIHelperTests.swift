import Cocoa
import Foundation

private let tb = TestBed("UIHelperTests.swift")

/// ui-helper（`--ui-helper`：设置窗 / 历史窗 / 首次引导 / OCR 结果面板搬进按需拉起的子进程）的纯逻辑单测：
/// 入口判定、协议常量、JSON Lines 消息编解码（全部命令 / 事件 / 回应）、坏输入拒收、
/// 增量切行、矩形 / OCR 档位 / 开机自启状态的线上换算、窗口开合状态机、同步请求回应等待盒。
func runUIHelperTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: - 1) 入口判定与协议常量
    // ============================================================

    tb.expectEqual(UIHelperProtocol.flag, "--ui-helper", "隐藏参数名")
    tb.expectEqual(UIHelperProtocol.envKey, "TSHOT_UI_HELPER", "环境标记名")
    tb.expectEqual(UIHelperProtocol.idleExitDelay, 3.0, "空闲退出延时 3 秒")
    tb.expect(UIHelperProtocol.requestTimeout > 0 && UIHelperProtocol.requestTimeout <= 5, "同步请求超时在 0~5 秒内")
    tb.expect(UIHelperProtocol.shouldRun(arguments: ["tShot", "--ui-helper"],
                                 environment: ["TSHOT_UI_HELPER": "1"]), "参数 + 环境标记都满足才启动")
    tb.expect(!UIHelperProtocol.shouldRun(arguments: ["tShot", "--ui-helper"], environment: [:]), "缺环境标记不启动（防手敲参数）")
    tb.expect(!UIHelperProtocol.shouldRun(arguments: ["tShot", "--ui-helper"],
                                  environment: ["TSHOT_UI_HELPER": "0"]), "环境标记不是 1 不启动")
    tb.expect(!UIHelperProtocol.shouldRun(arguments: ["tShot"], environment: ["TSHOT_UI_HELPER": "1"]), "缺参数不启动")
    tb.expect(!UIHelperProtocol.shouldRun(arguments: ["tShot", "--record-helper"], environment: ["TSHOT_UI_HELPER": "1"]),
              "别的 helper 参数不误触")

    // ============================================================
    // MARK: - 2) 消息 JSON Lines 往返（主进程 → helper 命令）
    // ============================================================

    let openSettingsGeneral = UIHelperMessage(command: .openSettings, page: "general")
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(openSettingsGeneral).dropLast()), openSettingsGeneral,
                   "openSettings 带页往返")
    let openSettingsDefault = UIHelperMessage(command: .openSettings)
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(openSettingsDefault).dropLast()), openSettingsDefault,
                   "openSettings 不带页往返（page = nil）")
    let openHistory = UIHelperMessage(command: .openHistory)
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(openHistory).dropLast()), openHistory, "openHistory 往返")
    let openGuide = UIHelperMessage(command: .openGuide)
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(openGuide).dropLast()), openGuide, "openGuide 往返")
    let shelfChanged = UIHelperMessage(command: .shelfDidChange)
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(shelfChanged).dropLast()), shelfChanged,
                   "shelfDidChange 往返")

    let showOCR = UIHelperMessage(command: .showOCRResult, session: 7, text: "第一行\n第二行", level: "fast",
                                  accuratePending: true, linkURL: "https://example.com/a?b=1", isBarcode: true,
                                  barcodeNotice: "识别到二维码（QR）", displayID: 5,
                                  frame: [0, 0, 1920, 1080])
    let decodedShowOCR = UIHelperWire.decode(line: UIHelperWire.encode(showOCR).dropLast())
    tb.expectEqual(decodedShowOCR, showOCR, "showOCRResult 全字段往返（含换行文本 / 精确识别中 / 链接 / displayID / 屏幕 frame）")
    tb.expectEqual(decodedShowOCR?.displayID, 5, "displayID 往返")
    tb.expectEqual(decodedShowOCR?.frame, [0, 0, 1920, 1080], "屏幕 frame 往返")
    tb.expectEqual(decodedShowOCR?.accuratePending, true, "accuratePending（两段式等精确档）往返")

    let showOCRBare = UIHelperMessage(command: .showOCRResult, session: 1, text: "", level: "accurate")
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(showOCRBare).dropLast()), showOCRBare,
                   "showOCRResult 只带必填字段往返（其余 nil，accuratePending 为 nil）")
    tb.expect(UIHelperWire.decode(line: UIHelperWire.encode(showOCRBare).dropLast())?.accuratePending == nil,
              "非两段式 showOCRResult 不带 accuratePending")

    let refineBegin = UIHelperMessage(command: .ocrRefineState, session: 3, refineState: .begin)
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(refineBegin).dropLast()), refineBegin,
                   "ocrRefineState(begin) 往返")
    let refineDone = UIHelperMessage(command: .ocrRefineState, session: 3, text: "精确结果", linkURL: "https://a.b",
                                     isBarcode: false, barcodeNotice: "", refineState: .done)
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(refineDone).dropLast()), refineDone,
                   "ocrRefineState(done) 往返")
    let refineFailed = UIHelperMessage(command: .ocrRefineState, session: 3, refineState: .failed, message: "精确识别没有识别到文字")
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(refineFailed).dropLast()), refineFailed,
                   "ocrRefineState(failed) 往返")
    let ocrError = UIHelperMessage(command: .ocrError, message: "没有识别到文字")
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(ocrError).dropLast()), ocrError, "ocrError 往返")

    // ============================================================
    // MARK: - 3) 消息往返（helper → 主进程事件）
    // ============================================================

    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(UIHelperMessage(event: .windowOpened, window: .settings)).dropLast()),
                   UIHelperMessage(event: .windowOpened, window: .settings), "windowOpened(settings) 往返")
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(UIHelperMessage(event: .windowClosed, window: .ocr)).dropLast()),
                   UIHelperMessage(event: .windowClosed, window: .ocr), "windowClosed(ocr) 往返")
    tb.expectEqual(UIHelperWindow.allCases.count, 4, "四个窗口（设置 / 历史 / 引导 / OCR 面板）")
    for window in UIHelperWindow.allCases {
        let message = UIHelperMessage(event: .windowClosed, window: window)
        tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(message).dropLast()), message,
                       "windowClosed(\(window.rawValue)) 往返")
    }

    let config = HotKeyConfig(keyCode: 0, modifiers: 0x0500)
    let applyHotKey = UIHelperMessage(event: .applyHotKey, requestID: 11, slot: "capture", hotKey: config)
    let decodedApply = UIHelperWire.decode(line: UIHelperWire.encode(applyHotKey).dropLast())
    tb.expectEqual(decodedApply, applyHotKey, "applyHotKey 往返（槽位 / requestID / HotKeyConfig）")
    tb.expectEqual(decodedApply?.hotKey, config, "HotKeyConfig 往返后 keyCode / modifiers 不变")
    tb.expectEqual(decodedApply?.requestID, 11, "requestID 往返")

    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(UIHelperMessage(event: .setHotKeysSuspended, stateOn: true)).dropLast()),
                   UIHelperMessage(event: .setHotKeysSuspended, stateOn: true), "setHotKeysSuspended(true) 往返")
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(UIHelperMessage(event: .setHotKeysSuspended, stateOn: false)).dropLast()),
                   UIHelperMessage(event: .setHotKeysSuspended, stateOn: false), "setHotKeysSuspended(false) 往返")

    let simpleEvents: [UIHelperMessage] = [
        UIHelperMessage(event: .resetToolStyles),
        UIHelperMessage(event: .checkForUpdates),
        UIHelperMessage(event: .statusBarVisibilityChanged),
        UIHelperMessage(event: .languageChanged),
        UIHelperMessage(event: .enforceSourceBudget),
        UIHelperMessage(event: .cancelPermissionResume)
    ]
    for message in simpleEvents {
        tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(message).dropLast()), message,
                       "\(message.event?.rawValue ?? "?") 往返")
    }

    let deleteEntry = UIHelperMessage(event: .deleteShelfEntry, requestID: 4, entryID: "abc-123")
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(deleteEntry).dropLast()), deleteEntry,
                   "deleteShelfEntry 往返（requestID + entryID）")
    let editEntry = UIHelperMessage(event: .editShelfEntry, entryID: "abc-123")
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(editEntry).dropLast()), editEntry, "editShelfEntry 往返")
    let ocrEntry = UIHelperMessage(event: .ocrShelfEntry, entryID: "abc-123", frame: [10, 20, 760, 540])
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(ocrEntry).dropLast()), ocrEntry,
                   "ocrShelfEntry 往返（带历史窗 frame）")
    let pinEntry = UIHelperMessage(event: .pinShelfEntry, entryID: "abc-123")
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(pinEntry).dropLast()), pinEntry, "pinShelfEntry 往返")
    let revealEntry = UIHelperMessage(event: .revealShelfEntry, entryID: "abc-123")
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(revealEntry).dropLast()), revealEntry, "revealShelfEntry 往返")
    let refineEvent = UIHelperMessage(event: .ocrRefine, session: 9)
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(refineEvent).dropLast()), refineEvent, "ocrRefine 往返")
    let cancelEvent = UIHelperMessage(event: .ocrCancel, session: 9)
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(cancelEvent).dropLast()), cancelEvent,
                   "ocrCancel 往返（面板点取消 → 主进程停精确档 / 杀 helper）")
    tb.expectEqual(UIHelperWire.decode(line: Data("{\"event\":\"ocrCancel\",\"session\":9}".utf8))?.event, .ocrCancel,
                   "ocrCancel 线上名固定")
    let panelClosed = UIHelperMessage(event: .ocrPanelClosed, session: 9)
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(panelClosed).dropLast()), panelClosed, "ocrPanelClosed 往返")
    let requestQuit = UIHelperMessage(event: .requestQuit)
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(requestQuit).dropLast()), requestQuit,
                   "requestQuit 往返（helper 窗口里按 ⌘Q 转主进程退出）")

    let launchQuery = UIHelperMessage(event: .setLaunchAtLogin, requestID: 5)
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(launchQuery).dropLast()), launchQuery,
                   "setLaunchAtLogin(只查状态 stateOn = nil) 往返")
    let launchSet = UIHelperMessage(event: .setLaunchAtLogin, requestID: 6, stateOn: true)
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(launchSet).dropLast()), launchSet,
                   "setLaunchAtLogin(设置) 往返")

    let responseOK = UIHelperMessage(event: .response, requestID: 11, ok: true)
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(responseOK).dropLast()), responseOK, "response(ok) 往返")
    let responseFail = UIHelperMessage(event: .response, requestID: 11, message: "该快捷键已被其它应用占用", ok: false)
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(responseFail).dropLast()), responseFail,
                   "response(失败带文案) 往返")
    let responseLaunch = UIHelperMessage(event: .response, requestID: 6, launchState: "enabled", ok: true)
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(responseLaunch).dropLast()), responseLaunch,
                   "response(带 launchState) 往返")

    // ============================================================
    // MARK: - 4) 线上编解码的拒收 / 容错
    // ============================================================

    tb.expect(UIHelperWire.encode(openSettingsGeneral).last == 0x0A, "encode 以换行结尾")
    tb.expect(UIHelperWire.decode(line: Data()) == nil, "空行 → nil")
    tb.expect(UIHelperWire.decode(line: Data("not json".utf8)) == nil, "非 JSON → nil")
    tb.expect(UIHelperWire.decode(line: Data("{\"command\":\"unknownCommand\"}".utf8)) == nil, "未知 command → nil")
    tb.expect(UIHelperWire.decode(line: Data("{\"event\":\"unknownEvent\"}".utf8)) == nil, "未知 event → nil")
    tb.expect(UIHelperWire.decode(line: Data("{\"event\":" .utf8)) == nil, "半截 JSON → nil")
    tb.expect(UIHelperWire.decode(line: Data("{\"command\":\"openHistory\",\"extra\":1}".utf8)) != nil,
              "未知字段忽略（前向兼容）")
    tb.expect(UIHelperWire.decode(line: Data("{\"command\":123}".utf8)) == nil, "字段类型不对 → nil")
    tb.expect(UIHelperWire.decode(line: Data("{\"event\":\"windowOpened\",\"window\":\"bogus\"}".utf8)) == nil,
              "未知窗口名 → nil")
    let noKindLine = UIHelperWire.decode(line: Data("{\"session\":1}".utf8))
    tb.expect(noKindLine != nil && noKindLine?.command == nil && noKindLine?.event == nil,
              "没有 command / event 的消息照常解出（由两端的处理分支丢弃）")
    tb.expectEqual(UIHelperWire.decode(line: Data("{\"event\":\"ocrRefine\"}".utf8))?.event, .ocrRefine,
                   "只带 event 的消息可解出")
    tb.expect(UIHelperWire.decode(line: Data("{\"event\":\"ocrRefineState\"}".utf8)) == nil,
              "放进 event 字段的 command 名不认（枚举分开）")

    // ============================================================
    // MARK: - 5) 增量切行
    // ============================================================

    var buffer = UIHelperLineBuffer()
    let lineA = UIHelperWire.encode(UIHelperMessage(event: .windowClosed, window: .settings))
    let lineB = UIHelperWire.encode(UIHelperMessage(command: .openHistory))
    let lineC = UIHelperWire.encode(UIHelperMessage(command: .showOCRResult, session: 2, text: "x", level: "fast"))

    buffer.append(lineA)
    tb.expectEqual(buffer.nextMessage(), UIHelperMessage(event: .windowClosed, window: .settings), "一整行直接取出")
    tb.expect(buffer.nextMessage() == nil, "取完没剩")

    buffer.append(lineB + lineC)
    tb.expectEqual(buffer.nextMessage()?.command, .openHistory, "一次喂多行：先吐第一条")
    tb.expectEqual(buffer.nextMessage()?.command, .showOCRResult, "一次喂多行：再吐第二条")
    tb.expect(buffer.nextMessage() == nil, "取完后为空（没有半行残留）")

    // 一条消息拆三段（跨 append 边界）
    let cut1 = lineC.count / 3
    let cut2 = lineC.count * 2 / 3
    buffer.append(lineC.prefix(cut1))
    tb.expect(buffer.nextMessage() == nil, "半行不吐")
    buffer.append(lineC.dropFirst(cut1).prefix(cut2 - cut1))
    tb.expect(buffer.nextMessage() == nil, "两段还凑不出完整一行")
    buffer.append(lineC.dropFirst(cut2))
    tb.expectEqual(buffer.nextMessage()?.command, .showOCRResult, "三段凑齐吐出这一行")
    tb.expect(buffer.nextMessage() == nil, "取完为空")

    // 逐字节喂
    for byte in lineA {
        buffer.append(Data([byte]))
    }
    tb.expectEqual(buffer.nextMessage()?.window, .settings, "逐字节喂也能切出一行")

    // 坏行 / 空行夹在中间：跳过，后面的正常消息照样解出
    buffer.append(Data("\n".utf8))
    buffer.append(Data("garbage\n".utf8))
    buffer.append(Data("{\"command\":\"openGuide\"}\n".utf8))
    buffer.append(Data("{\"command\":123}\n".utf8))
    buffer.append(lineB)
    tb.expectEqual(buffer.nextMessage()?.command, .openGuide, "跳过空行 / 坏行，取到第一条好消息")
    tb.expectEqual(buffer.nextMessage()?.command, .openHistory, "再跳过坏行，取到下一条好消息")
    tb.expect(buffer.nextMessage() == nil, "没有更多")

    // 带换行的文本字段编码后仍是一行
    let newlineText = UIHelperMessage(command: .showOCRResult, session: 1, text: "a\nb\nc", level: "accurate")
    var buffer2 = UIHelperLineBuffer()
    buffer2.append(UIHelperWire.encode(newlineText))
    tb.expectEqual(buffer2.nextMessage(), newlineText, "带换行的文本经 JSON 转义后仍是一条消息")

    // ============================================================
    // MARK: - 6) 矩形数组换算
    // ============================================================

    let rect = CGRect(x: -100, y: 20, width: 760, height: 540)
    tb.expectEqual(UIHelperMessage.array(from: rect), [-100, 20, 760, 540], "CGRect → [x,y,w,h]")
    tb.expectEqual(UIHelperMessage.rect(from: [-100, 20, 760, 540]), rect, "[x,y,w,h] → CGRect")
    tb.expect(UIHelperMessage.rect(from: nil) == nil, "nil → nil")
    tb.expect(UIHelperMessage.rect(from: [1, 2, 3]) == nil, "个数不够 → nil")
    tb.expect(UIHelperMessage.rect(from: [1, 2, 3, 4, 5]) == nil, "个数多了 → nil")
    tb.expect(UIHelperMessage.rect(from: [Double.nan, 0, 10, 10]) == nil, "NaN → nil")
    tb.expect(UIHelperMessage.rect(from: [0, 0, Double.infinity, 10]) == nil, "无穷 → nil")
    tb.expect(UIHelperMessage.rect(from: []) == nil, "空数组 → nil")

    // ============================================================
    // MARK: - 7) OCR 档位 / 开机自启状态 / 回应的线上换算
    // ============================================================

    tb.expectEqual(UIHelperOCRLevel.wire(.fast), "fast", "OCR 档位 fast → 线上")
    tb.expectEqual(UIHelperOCRLevel.wire(.accurate), "accurate", "OCR 档位 accurate → 线上")
    tb.expectEqual(UIHelperOCRLevel.parse("fast"), .fast, "线上 fast → 档位")
    tb.expectEqual(UIHelperOCRLevel.parse("accurate"), .accurate, "线上 accurate → 档位")
    tb.expect(UIHelperOCRLevel.parse(nil) == nil, "nil 档位（结果面板不显示档位）")
    tb.expect(UIHelperOCRLevel.parse("medium") == nil, "未知档位 → nil")
    tb.expect(UIHelperOCRLevel.parse("FAST") == nil, "档位大小写敏感")

    let allLaunchStates: [LaunchAtLoginStore.State] = [.unsupported, .disabled, .enabled, .requiresApproval]
    for state in allLaunchStates {
        let wire = UIHelperLaunchState(state)
        tb.expectEqual(wire.state, state, "登录项状态 \(wire.rawValue) 往返一致")
        tb.expectEqual(UIHelperLaunchState(rawValue: wire.rawValue)?.state, state, "登录项状态经线上字符串还原")
        tb.expect(UIHelperLaunchState(rawValue: wire.rawValue)?.state.isOn == state.isOn,
                  "登录项开关值一致（\(wire.rawValue)）")
    }
    tb.expectEqual(UIHelperLaunchState(.enabled).rawValue, "enabled", "enabled 原始值")
    tb.expectEqual(UIHelperLaunchState(.requiresApproval).rawValue, "requiresApproval", "requiresApproval 原始值")
    tb.expectEqual(UIHelperLaunchState(.unsupported).rawValue, "unsupported", "unsupported 原始值")
    tb.expectEqual(UIHelperLaunchState(.disabled).rawValue, "disabled", "disabled 原始值")

    let request = UIHelperMessage(event: .applyHotKey, requestID: 42, slot: "capture", hotKey: config)
    let failResponse = UIHelperMessage.response(to: request, reply: UIHelperReply(ok: false, message: "冲突"))
    tb.expectEqual(failResponse, UIHelperMessage(event: .response, requestID: 42, message: "冲突", ok: false),
                   "response 装配：requestID 照抄、ok / message 带入")
    tb.expect(failResponse?.rollbackFailed == nil, "普通失败 response 不带 rollbackFailed")
    let rollbackReply = UIHelperReply(ok: false, message: "原快捷键也未能重新注册", rollbackFailed: true)
    let rollbackResponse = UIHelperMessage.response(to: request, reply: rollbackReply)
    tb.expectEqual(rollbackResponse?.rollbackFailed, true, "response 装配带 rollbackFailed")
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(rollbackResponse ?? UIHelperMessage()).dropLast())?.rollbackFailed,
                   true, "rollbackFailed 走 JSON Lines 往返不丢")
    let launchReply = UIHelperMessage.response(to: UIHelperMessage(event: .setLaunchAtLogin, requestID: 8),
                                               reply: UIHelperReply(ok: true, message: nil, launchState: "enabled"))
    tb.expectEqual(launchReply?.launchState, "enabled", "response 装配带 launchState")
    tb.expect(UIHelperMessage.response(to: UIHelperMessage(event: .resetToolStyles), reply: .success) == nil,
              "没有 requestID 的事件不产生 response")

    // ============================================================
    // MARK: - 8) 窗口开合状态机（helper 侧决定空闲退出 / 主进程侧镜像）
    // ============================================================

    var windows = UIHelperWindowState()
    tb.expect(windows.isEmpty, "初始没有窗口")
    tb.expect(!windows.isOpen(.settings) && !windows.isOpen(.ocr), "初始各窗口都没开")
    windows.markOpened(.settings)
    tb.expect(!windows.isEmpty, "开了设置窗就不空")
    tb.expect(windows.isOpen(.settings), "设置窗开着")
    tb.expect(!windows.isOpen(.history), "历史窗没开")
    windows.markOpened(.settings)
    tb.expectEqual(windows.open.count, 1, "重复记同一个窗口不重复计数")
    windows.markOpened(.ocr)
    tb.expectEqual(windows.open.count, 2, "再开 OCR 面板 → 两个窗口")
    windows.markClosed(.settings)
    tb.expect(!windows.isEmpty, "关掉设置窗但面板还开着 → 不空")
    windows.markClosed(.settings)
    windows.markClosed(.history)
    tb.expectEqual(windows.open, [.ocr], "重复关闭 / 关没开过的窗口无副作用")
    windows.markClosed(.ocr)
    tb.expect(windows.isEmpty, "全部关掉 → 空（安排空闲退出）")
    windows.markOpened(.history)
    windows.markOpened(.guide)
    tb.expectEqual(windows.open.count, 2, "关完全部后再开两个")
    windows.reset()
    tb.expect(windows.isEmpty, "reset 清空")

    // ============================================================
    // MARK: - 9) 同步请求回应等待盒（register → 发 → wait）
    // ============================================================

    let waiter = UIHelperReplyWaiter()

    // 回应早于 wait 到达（发送后主进程回得比 wait 调用快）也不能丢
    waiter.register(requestID: 1)
    waiter.deliver(requestID: 1, reply: UIHelperReply(ok: true))
    tb.expectEqual(waiter.wait(requestID: 1, timeout: 0.5), UIHelperReply(ok: true), "早到的回应照样拿到")

    // 没登记的回应直接丢掉
    waiter.deliver(requestID: 99, reply: UIHelperReply(ok: false, message: "stale"))
    waiter.register(requestID: 99)
    tb.expect(waiter.wait(requestID: 99, timeout: 0.02) == nil, "迟到且未登记的回应不会被缓存")

    // 回应在另一个线程晚一点到
    let gate = DispatchSemaphore(value: 0)
    let delivery = DispatchQueue(label: "uihelper.test.waiter")
    delivery.async {
        gate.wait()
        waiter.deliver(requestID: 2, reply: UIHelperReply(ok: false, message: "冲突"))
    }
    waiter.register(requestID: 2)
    gate.signal()
    let blockingReply = waiter.wait(requestID: 2, timeout: 1.0)
    tb.expectEqual(blockingReply, UIHelperReply(ok: false, message: "冲突"), "后台线程送来的回应唤醒等待")

    // 只唤醒对的编号
    waiter.register(requestID: 3)
    waiter.register(requestID: 4)
    waiter.deliver(requestID: 4, reply: UIHelperReply(ok: true, launchState: "enabled"))
    tb.expectEqual(waiter.wait(requestID: 4, timeout: 0.2)?.launchState, "enabled", "两个请求同时在等：各拿各的回应")
    waiter.deliver(requestID: 3, reply: UIHelperReply(ok: true))
    tb.expectEqual(waiter.wait(requestID: 3, timeout: 0.2), UIHelperReply(ok: true), "另一个请求的回应也到位")

    // 超时：返回 nil，之后迟到的回应被丢弃（不能污染下一次同编号的等待）
    waiter.register(requestID: 5)
    let start = Date()
    tb.expect(waiter.wait(requestID: 5, timeout: 0.05) == nil, "超时返回 nil")
    tb.expect(Date().timeIntervalSince(start) < 1.0, "超时按给定上限返回（不会挂死）")
    waiter.deliver(requestID: 5, reply: UIHelperReply(ok: false, message: "太晚"))
    waiter.register(requestID: 5)
    tb.expect(waiter.wait(requestID: 5, timeout: 0.02) == nil, "超时后迟到的回应不会污染下一轮等待")

    // cancel 清登记：之后的回应丢掉
    waiter.register(requestID: 6)
    waiter.cancel(requestID: 6)
    waiter.deliver(requestID: 6, reply: UIHelperReply(ok: true))
    waiter.register(requestID: 6)
    tb.expect(waiter.wait(requestID: 6, timeout: 0.02) == nil, "cancel 后同编号新登记的等待拿不到旧回应")

    if tb.failures == 0 {
        print("✅ 界面 helper 协议（UIHelper） \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 界面 helper 协议（UIHelper） \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
