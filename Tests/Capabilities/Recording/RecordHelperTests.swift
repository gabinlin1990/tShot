import Cocoa
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation

private let tb = TestBed("RecordHelperTests.swift")

/// 录屏 helper（`--record-helper`）的纯逻辑单测：
/// JSON Lines 消息编解码 / 增量切行、错误载荷跨进程往返、
/// 主进程侧会话状态机（生命周期 / 并发 stop-cancel / helper 意外退出）、
/// 叠加层状态柜的导出 / 应用 / 变化回调。
func runRecordHelperTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: - 1) 消息编解码（JSON Lines）
    // ============================================================

    let region = RecordingRegion(
        displayID: 5,
        selection: CGRect(x: 10.5, y: 20.25, width: 300, height: 200),
        screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        scale: 2
    )
    let options = RecordingOptions(
        frameRate: 30, showsCursor: false, capturesSystemAudio: true, capturesMicrophone: true,
        quality: .hd, countdownSeconds: 3, microphoneDeviceID: "mic-1",
        liveAnnotation: true, displaysKeystrokes: true, showsCamera: true
    )
    let annotation = Annotation(
        shape: .arrow(from: CGPoint(x: 1, y: 2), to: CGPoint(x: 30, y: 40)),
        color: NSColor(srgbRed: 0.25, green: 0.5, blue: 0.75, alpha: 1),
        lineWidth: 3
    )
    let keystroke = KeystrokeEntry(label: "⌘ C", timestamp: Date(timeIntervalSince1970: 1_700_000_000.5))
    let result = RecordingResult(
        url: URL(fileURLWithPath: "/tmp/tShot-recording-x.mp4"),
        duration: 12.5, frameCount: 300,
        pixelSize: RecordingPixelSize(width: 1280, height: 720), audioFrameCount: 44
    )

    let startCommand = RecordHelperMessage(
        command: .start, id: 7, region: region, outputPath: "/tmp/x.mp4", options: options,
        format: .hevc, gifSampleRate: 12, annotations: [annotation], keystrokes: [keystroke]
    )
    let startLine = RecordHelperWire.encode(startCommand)
    tb.expect(startLine.last == 0x0A, "encode 以换行结尾")
    let decodedStart = RecordHelperWire.decode(line: Data(startLine.dropLast()))
    tb.expectEqual(decodedStart, startCommand, "start 命令往返（区域 / 参数 / 格式 / 采样率 / 标注 / 按键）")
    tb.expectEqual(decodedStart?.region, region, "RecordingRegion 往返（displayID / 选区 / 屏幕 frame / scale）")
    tb.expectEqual(decodedStart?.options, options, "RecordingOptions 全字段往返")
    tb.expectEqual(decodedStart?.annotations, [annotation], "Annotation 往返（同一套 Codable 保留 id / 形状 / 颜色）")
    tb.expectEqual(decodedStart?.keystrokes, [keystroke], "KeystrokeEntry 往返（含时间戳）")
    tb.expectEqual(decodedStart?.format, .hevc, "VideoFormat 往返")
    tb.expectEqual(decodedStart?.gifSampleRate, 12, "gifSampleRate 往返")

    // 纯命令消息（只有 command / 少量字段）
    let pause = RecordHelperMessage(command: .pause)
    tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(pause).dropLast()), pause, "pause 命令往返")
    let shutdown = RecordHelperMessage(command: .shutdown)
    tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(shutdown).dropLast()), shutdown, "shutdown 命令往返")
    let overlayCommand = RecordHelperMessage(command: .overlay, annotations: [], keystrokes: [keystroke])
    tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(overlayCommand).dropLast()), overlayCommand,
                   "overlay 命令往返（空标注 + 按键）")

    // 回应事件
    let okStart = RecordHelperMessage(event: .startResult, id: 7, ok: true,
                                      microphoneFailure: "没有麦克风权限", cameraFailure: nil)
    tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(okStart).dropLast()), okStart,
                   "startResult 成功事件往返（带麦克风降级原因）")
    let failedStart = RecordHelperMessage(event: .startResult, id: 8, ok: false,
                                          error: RecordHelperErrorPayload(kind: .displayUnavailable, displayID: 42))
    tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(failedStart).dropLast()), failedStart,
                   "startResult 失败事件往返（displayUnavailable 带 displayID）")
    let okStop = RecordHelperMessage(event: .stopResult, id: 9, ok: true, result: result)
    tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(okStop).dropLast()), okStop,
                   "stopResult 成功事件往返（RecordingResult）")
    let failedStop = RecordHelperMessage(event: .stopResult, id: 10, ok: false,
                                         error: RecordHelperErrorPayload(kind: .streamFailed, message: "系统收回权限"))
    tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(failedStop).dropLast()), failedStop,
                   "stopResult 失败事件往返（streamFailed 带 message）")
    let cancelDone = RecordHelperMessage(event: .cancelDone, id: 11)
    tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(cancelDone).dropLast()), cancelDone, "cancelDone 往返")
    let streamFailure = RecordHelperMessage(event: .streamFailure, streamFailure: "stream stopped")
    tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(streamFailure).dropLast()), streamFailure,
                   "streamFailure 事件往返")
    let audioLevel = RecordHelperMessage(event: .audioLevel, audioLevel: 0.42)
    let decodedLevel = RecordHelperWire.decode(line: RecordHelperWire.encode(audioLevel).dropLast())
    tb.expectEqual(decodedLevel?.event, .audioLevel, "audioLevel 事件往返")
    tb.expectClose(decodedLevel?.audioLevel ?? 0, 0.42, "audioLevel 数值往返", tolerance: 0.0001)
    tb.expectEqual(decodedLevel?.id, nil, "audioLevel 没有请求 id")

    // 坏输入
    tb.expect(RecordHelperWire.decode(line: Data()) == nil, "空行解不出消息")
    tb.expect(RecordHelperWire.decode(line: Data("not json".utf8)) == nil, "坏 JSON 解不出消息")
    tb.expect(RecordHelperWire.decode(line: Data("{}".utf8)) != nil, "空对象解码成全 nil 字段（交给上层忽略）")
    tb.expectEqual(RecordHelperWire.decode(line: Data(#"{"command":"fly"}"#.utf8))?.command, nil,
                   "未知 command 值解码失败（返回 nil）")

    // ============================================================
    // MARK: - 2) 增量切行（管道任意切分）
    // ============================================================

    var buffer = RecordHelperLineBuffer()
    let second = RecordHelperMessage(command: .stop, id: 21)
    let firstLine = RecordHelperWire.encode(startCommand)
    let secondLine = RecordHelperWire.encode(second)
    // 第一行拆成两次喂
    let half = firstLine.count / 2
    buffer.append(firstLine.prefix(half))
    tb.expect(buffer.nextMessage() == nil, "半行不吐消息")
    buffer.append(firstLine.suffix(firstLine.count - half))
    tb.expectEqual(buffer.nextMessage(), startCommand, "凑齐第一行后吐出第一条")
    tb.expect(buffer.nextMessage() == nil, "第二行还没喂 → nil")
    // 第二行拆成更碎的三段喂
    for chunk in [secondLine.prefix(3), secondLine.dropFirst(3).prefix(5), secondLine.dropFirst(8)] {
        buffer.append(chunk)
    }
    tb.expectEqual(buffer.nextMessage(), second, "补齐后吐出第二条")
    tb.expect(buffer.nextMessage() == nil, "没有更多消息 → nil")

    // 一次喂多行 + 中间夹坏行 / 空行（坏行丢掉，后面的好行照吐）
    var multi = RecordHelperLineBuffer()
    multi.append(Data("\n".utf8))
    multi.append(Data("garbage\n".utf8))
    multi.append(RecordHelperWire.encode(startCommand))
    multi.append(Data("\n".utf8))
    multi.append(RecordHelperWire.encode(second))
    var collected: [RecordHelperMessage] = []
    while let message = multi.nextMessage() {
        collected.append(message)
    }
    tb.expectEqual(collected, [startCommand, second], "空行 / 坏行被跳过，好行按顺序吐出")

    // 一条消息里带换行的字符串（标注文本 / 错误说明）经 JSON 编码后不破坏切行
    let multiline = RecordHelperMessage(command: .overlay, annotations: [
        Annotation(shape: .text(rect: CGRect(x: 0, y: 0, width: 100, height: 40), text: "第一行\n第二行", fontFamily: "PingFang SC"),
                   color: .white, lineWidth: 16)
    ], keystrokes: [])
    var tricky = RecordHelperLineBuffer()
    let trickyLine = RecordHelperWire.encode(multiline)
    tb.expectEqual(trickyLine.filter { $0 == 0x0A }.count, 1, "正文里的换行被 JSON 转义，一行里只有一个换行符")
    tricky.append(trickyLine)
    let decodedMultiline = tricky.nextMessage()
    tb.expectEqual(decodedMultiline?.annotations?.first?.shape,
                   Annotation.Shape.text(rect: CGRect(x: 0, y: 0, width: 100, height: 40), text: "第一行\n第二行", fontFamily: "PingFang SC"),
                   "带换行的文本标注往返")

    // ============================================================
    // MARK: - 3) 错误载荷（RecordingError ↔ JSON 载荷）
    // ============================================================

    let allErrors: [RecordingError] = [
        .alreadyRecording, .notRecording, .invalidRegion, .displayUnavailable(7),
        .streamFailed("抓屏失败原因"), .writerFailed("写盘失败原因"), .emptyRecording,
        .microphoneUnavailable, .microphoneFailed("麦克风原因"), .cameraUnavailable,
        .cameraFailed("摄像头原因"), .trimFailed("裁剪原因"), .helperUnavailable("helper 原因")
    ]
    for error in allErrors {
        let payload = RecordHelperErrorPayload(error: error)
        let restored = payload.toError() as? RecordingError
        tb.expectEqual(restored, error, "RecordingError.\(error) 编码 / 还原一致")
        // 再走一遍 JSON Lines 往返
        let message = RecordHelperMessage(event: .stopResult, id: 1, ok: false, error: payload)
        let roundTripped = RecordHelperWire.decode(line: RecordHelperWire.encode(message).dropLast())
        tb.expectEqual(roundTripped?.error, payload, "错误载荷 JSON 往返（\(error)）")
    }
    let cancelledPayload = RecordHelperErrorPayload(error: RecordingCancelledError())
    tb.expectEqual(cancelledPayload.kind, .cancelled, "启动取消单独成 cancelled 载荷")
    tb.expect(cancelledPayload.toError() is RecordingCancelledError, "cancelled 还原成 RecordingCancelledError")
    tb.expect(ScreenRecorder.isCancellation(cancelledPayload.toError()), "还原的取消错误被 isCancellation 认出")
    tb.expectEqual(cancelledPayload.message, nil, "取消不带 message")

    struct OopsError: LocalizedError { var errorDescription: String? { "意外错误" } }
    let unknownPayload = RecordHelperErrorPayload(error: OopsError())
    tb.expectEqual(unknownPayload.kind, .unknown, "非 RecordingError 归 unknown")
    tb.expectEqual(unknownPayload.message, "意外错误", "unknown 保留本地化描述")
    let unknownRestored = unknownPayload.toError() as? RecordingError
    tb.expectEqual(unknownRestored, .helperUnavailable("意外错误"), "unknown 还原成 helperUnavailable")

    let helperPayload = RecordHelperErrorPayload(kind: .helperUnavailable, message: "被信号终止")
    tb.expectEqual(helperPayload.toError() as? RecordingError, .helperUnavailable("被信号终止"),
                   "helperUnavailable 载荷还原")
    tb.expect(!ScreenRecorder.isCancellation(helperPayload.toError()), "helper 崩溃不算正常取消（要弹错误框）")
    tb.expect(ScreenRecorder.isCancellation(RecordingCancelledError()), "RecordingCancelledError 算正常取消")
    tb.expect(ScreenRecorder.isCancellation(RecordingError.notRecording), "notRecording 算正常取消")

    // 新增错误 / 取消文案（中英文都要有，L10n.t 走当前语言设置）
    L10n.language = .simplifiedChinese
    tb.expectEqual(RecordingError.helperUnavailable("退出码 9").errorDescription, "录屏进程意外退出：退出码 9",
                   "helper 崩溃错误中文文案")
    tb.expectEqual(RecordingCancelledError().errorDescription, "录制已取消", "取消错误中文文案")
    L10n.language = .english
    tb.expectEqual(RecordingError.helperUnavailable("exit 9").errorDescription, "Recording process exited unexpectedly: exit 9",
                   "helper 崩溃错误英文文案")
    tb.expectEqual(RecordingCancelledError().errorDescription, "Recording canceled", "取消错误英文文案")
    L10n.language = .system

    // ============================================================
    // MARK: - 4) 主进程侧会话状态机（RecordHelperSessionState）
    // ============================================================

    var state = RecordHelperSessionState()
    tb.expectEqual(state.phase, .idle, "初始 idle")
    tb.expect(!state.isRecording, "初始不在录制")
    tb.expect(!state.isPaused, "初始未暂停")
    tb.expectEqual(state.beginStop(), nil, "idle 时 stop 不发请求（直接按 notRecording 处理）")
    tb.expectEqual(state.beginCancel(), nil, "idle 时 cancel 不发请求")
    tb.expect(!state.requestPause(), "idle 时 pause 不生效")
    tb.expect(!state.requestResume(), "idle 时 resume 不生效")

    // 正常 start → recording → stop → idle
    let startID = state.beginStart()
    tb.expectEqual(startID, 1, "第一个请求 id = 1")
    tb.expectEqual(state.phase, .starting, "start 发出后进入 starting")
    tb.expect(!state.isRecording, "starting 期间 isRecording 还是 false（与 ScreenRecorder 同口径）")
    tb.expect(state.hasPendingRequests, "start 在途")
    tb.expect(!state.completeStart(id: 99, ok: true, error: nil, microphoneFailure: nil, cameraFailure: nil),
              "id 不匹配的 start 回应被忽略")
    tb.expect(state.completeStart(id: startID, ok: true, error: nil,
                                  microphoneFailure: "没有麦克风权限", cameraFailure: "没有摄像头"),
              "id 对上的 start 回应被接受")
    tb.expectEqual(state.phase, .recording, "start 成功 → recording")
    tb.expect(state.isRecording, "isRecording")
    tb.expectEqual(state.microphoneFailure, "没有麦克风权限", "麦克风降级原因从 startResult 记下")
    tb.expectEqual(state.cameraFailure, "没有摄像头", "摄像头降级原因从 startResult 记下")
    tb.expect(!state.hasPendingRequests, "start 回应后没有在途请求")

    // 暂停 / 继续（只在录制中、只在状态翻转时发命令）
    tb.expect(state.requestPause(), "录制中第一次 pause 生效")
    tb.expect(state.isPaused, "isPaused")
    tb.expect(!state.requestPause(), "已暂停再 pause 不重复发")
    tb.expect(state.requestResume(), "暂停中 resume 生效")
    tb.expect(!state.isPaused, "恢复后未暂停")
    tb.expect(!state.requestResume(), "未暂停再 resume 不重复发")

    // 并发：start 还没回来就收到 stop（用户开录立刻点停止）
    var concurrent = RecordHelperSessionState()
    let cStart = concurrent.beginStart()
    let cStop = concurrent.beginStop()
    tb.expectEqual(cStop, 2, "starting 期间 stop 发请求")
    tb.expectEqual(concurrent.phase, .stopping, "stop 发出后 stopping")
    tb.expectEqual(concurrent.pending, [cStart: .start, cStop!: .stop], "两条请求都在途")
    tb.expect(concurrent.completeStart(id: cStart, ok: false,
                                       error: RecordHelperErrorPayload(kind: .cancelled),
                                       microphoneFailure: nil, cameraFailure: nil),
              "start 被取消的回应被接受")
    tb.expectEqual(concurrent.phase, .stopping, "stop 回应还没来 → 仍是 stopping（不提前回 idle）")
    tb.expect(concurrent.completeStop(id: cStop!, ok: false, error: RecordHelperErrorPayload(kind: .notRecording)),
              "stop 回应被接受")
    tb.expectEqual(concurrent.phase, .idle, "两条回应都到 → idle")
    tb.expectEqual(concurrent.streamFailure, nil, "notRecording 不算流失败")

    // 录制中 push 一个 streamFailure 事件：记原因、只在录制中触发回调
    var startingFail = RecordHelperSessionState()
    _ = startingFail.beginStart()
    tb.expect(!startingFail.streamFailureReported("启动期间收到流失败"),
              "starting 期间收到流失败事件不直接触发回调（走 start 失败路径）")
    tb.expectEqual(startingFail.streamFailure, "启动期间收到流失败", "starting 期间仍记下原因（同 ScreenRecorder）")

    var failing = RecordHelperSessionState()
    let fStart = failing.beginStart()
    _ = failing.completeStart(id: fStart, ok: true, error: nil, microphoneFailure: nil, cameraFailure: nil)
    tb.expect(failing.streamFailureReported("系统收回屏幕录制权限"), "录制中流失败 → 应触发 onStreamFailure")
    tb.expectEqual(failing.streamFailure, "系统收回屏幕录制权限", "流失败原因记进 streamFailureDescription")
    tb.expect(failing.streamFailureReported("第二条原因"), "再次上报仍触发回调")
    tb.expectEqual(failing.streamFailure, "系统收回屏幕录制权限", "第一次的原因保留（同 ScreenRecorder）")
    // stop 回应 streamFailed → 错误上抛 + 镜像里记下原因
    let fStop = failing.beginStop()
    tb.expect(failing.completeStop(id: fStop!, ok: false,
                                   error: RecordHelperErrorPayload(kind: .streamFailed, message: "系统收回屏幕录制权限")),
              "stop 失败回应被接受")
    tb.expectEqual(failing.phase, .idle, "stop 失败也回 idle（可再次 start）")
    tb.expectEqual(failing.streamFailure, "系统收回屏幕录制权限", "stop 的 streamFailed 也记进 streamFailureDescription")

    // 启动中 cancel：cancel 回应先到、start 回应后到（顺序可换）也能回 idle
    var cancelling = RecordHelperSessionState()
    let kStart = cancelling.beginStart()
    let kCancel = cancelling.beginCancel()
    tb.expectEqual(kCancel, 2, "starting 期间 cancel 发请求")
    tb.expect(cancelling.completeCancel(id: kCancel!), "cancel 回应被接受")
    tb.expectEqual(cancelling.phase, .stopping, "start 回应还没来 → 仍 stopping")
    _ = cancelling.completeStart(id: kStart, ok: false, error: RecordHelperErrorPayload(kind: .cancelled),
                                 microphoneFailure: nil, cameraFailure: nil)
    tb.expectEqual(cancelling.phase, .idle, "start 取消回应到达 → idle")
    tb.expectEqual(cancelling.pending.count, 0, "没有残留在途请求")
    tb.expect(!cancelling.completeCancel(id: kCancel!), "重复 cancel 回应被忽略")

    // helper 录制中意外退出：清空在途、回 idle、要求按流异常通知上层
    var crashing = RecordHelperSessionState()
    let crashStart = crashing.beginStart()
    _ = crashing.completeStart(id: crashStart, ok: true, error: nil, microphoneFailure: nil, cameraFailure: nil)
    let resolution = crashing.helperExited(reason: "录屏子进程退出（退出码 9）")
    tb.expect(resolution.notifyStreamFailure, "录制中丢 helper → 通知上层走停止收尾")
    tb.expectEqual(resolution.error.kind, .helperUnavailable, "给出 helperUnavailable 错误载荷")
    tb.expectEqual(resolution.error.message, "录屏子进程退出（退出码 9）", "保留退出原因")
    tb.expectEqual(crashing.phase, .idle, "helper 退出后回 idle")
    tb.expect(!crashing.hasPendingRequests, "在途请求清空")
    tb.expect(!crashing.isPaused, "暂停状态清掉")

    // helper 启动中意外退出：不直接通知流异常（start 的 continuation 会抛错）
    var startCrash = RecordHelperSessionState()
    _ = startCrash.beginStart()
    let startResolution = startCrash.helperExited(reason: "退出码 1")
    tb.expect(!startResolution.notifyStreamFailure, "启动中丢 helper 不额外调 onStreamFailure")
    tb.expectEqual(startResolution.error.kind, .helperUnavailable, "启动中丢 helper 也给 helperUnavailable")

    // ============================================================
    // MARK: - 5) 叠加层状态柜：主进程导出 / helper 应用 / 变化回调
    // ============================================================

    let sharedOverlay = RecordingOverlayState()
    tb.expect(!sharedOverlay.snapshot(now: Date()).hasContent, "空叠加层没有内容")
    var changes: [([Annotation], [KeystrokeEntry])] = []
    sharedOverlay.onChange = { annotations, keystrokes in
        changes.append((annotations, keystrokes))
    }
    sharedOverlay.addAnnotation(annotation)
    tb.expectEqual(changes.count, 1, "addAnnotation 触发一次 onChange")
    tb.expectEqual(changes.last?.0, [annotation], "回调里带最新标注")
    sharedOverlay.addKeystroke(keystroke)
    tb.expectEqual(changes.count, 2, "addKeystroke 触发一次 onChange")
    tb.expectEqual(changes.last?.1, [keystroke], "回调里带最新按键")
    tb.expect(sharedOverlay.undoLastAnnotation(), "撤销成功")
    tb.expectEqual(changes.count, 3, "undoLastAnnotation 触发一次 onChange")
    tb.expectEqual(changes.last?.0, [], "撤销后回调里的标注为空")
    tb.expect(!sharedOverlay.undoLastAnnotation(), "没有可撤销的")
    tb.expectEqual(changes.count, 3, "无可撤销时不触发 onChange")
    sharedOverlay.clearAnnotations()
    tb.expectEqual(changes.count, 3, "本来就空：clearAnnotations 不触发 onChange")
    sharedOverlay.clearKeystrokes()
    tb.expectEqual(changes.count, 4, "清空按键触发一次 onChange")
    tb.expectEqual(changes.last?.1, [], "清空后按键为空")
    sharedOverlay.clearKeystrokes()
    tb.expectEqual(changes.count, 4, "本来就空：clearKeystrokes 不触发 onChange")

    // 摄像头帧变化不触发 onChange（摄像头帧在 helper 侧采集，主进程不该拿空快照覆盖它）
    let pixel = makePixel(width: 4, height: 4)
    sharedOverlay.setCameraFrame(pixel)
    tb.expectEqual(changes.count, 4, "setCameraFrame 不触发 onChange")
    sharedOverlay.clearCameraFrame()
    tb.expectEqual(changes.count, 4, "clearCameraFrame 不触发 onChange")

    // 主进程导出（不含摄像头帧）→ helper 应用（保留 helper 自己的摄像头帧、不回调）
    sharedOverlay.addAnnotation(annotation)
    sharedOverlay.addKeystroke(keystroke)
    let exported = sharedOverlay.exportedContent()
    tb.expectEqual(exported.annotations, [annotation], "导出标注")
    tb.expectEqual(exported.keystrokes, [keystroke], "导出按键")

    let helperOverlay = RecordingOverlayState()
    var helperCallbacks = 0
    helperOverlay.onChange = { _, _ in helperCallbacks += 1 }
    helperOverlay.setCameraFrame(pixel)
    helperOverlay.applyRemoteContent(annotations: exported.annotations, keystrokes: exported.keystrokes)
    tb.expectEqual(helperCallbacks, 0, "applyRemoteContent 不触发 onChange（不会回灌主进程）")
    let helperSnapshot = helperOverlay.snapshot(now: keystroke.timestamp.addingTimeInterval(0.1))
    tb.expectEqual(helperSnapshot.annotations, [annotation], "helper 侧拿到主进程的标注")
    tb.expectEqual(helperSnapshot.keystrokes.map(\.label), ["⌘ C"], "helper 侧拿到主进程的按键")
    tb.expect(helperSnapshot.cameraFrame != nil, "applyRemoteContent 不清掉 helper 自己采集的摄像头帧")
    // 主进程清空后再同步 → helper 标注 / 按键清掉，摄像头帧仍在
    helperOverlay.applyRemoteContent(annotations: [], keystrokes: [])
    let clearedSnapshot = helperOverlay.snapshot(now: keystroke.timestamp.addingTimeInterval(0.1))
    tb.expectEqual(clearedSnapshot.annotations, [], "清空标注同步到 helper")
    tb.expectEqual(clearedSnapshot.keystrokes.count, 0, "清空按键同步到 helper")
    tb.expect(clearedSnapshot.cameraFrame != nil, "清空标注 / 按键不影响 helper 的摄像头帧")

    // reset 清空全部（含摄像头帧）并通知一次；空状态 reset 不通知
    sharedOverlay.setCameraFrame(pixel)
    let beforeReset = changes.count
    sharedOverlay.reset()
    tb.expectEqual(changes.count, beforeReset + 1, "有内容时 reset 触发一次 onChange")
    tb.expectEqual(changes.last?.0, [], "reset 后标注为空")
    tb.expectEqual(changes.last?.1, [], "reset 后按键为空")
    tb.expect(!sharedOverlay.snapshot(now: Date()).hasContent, "reset 后含摄像头帧在内全清空")
    sharedOverlay.reset()
    tb.expectEqual(changes.count, beforeReset + 1, "空状态 reset 不触发 onChange")

    // 关掉回调后不再通知
    sharedOverlay.onChange = nil
    sharedOverlay.addAnnotation(annotation)
    tb.expectEqual(changes.count, beforeReset + 1, "摘掉 onChange 后不再回调")
    tb.expectEqual(sharedOverlay.annotationCount, 1, "标注本身照常持有")

    if tb.failures == 0 {
        print("✅ 录屏 helper \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 录屏 helper \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}

/// 造一张指定像素尺寸的纯色 CGImage（测试摄像头帧 / 摄像头帧保留用）
private func makePixel(width: Int, height: Int) -> CGImage {
    let space = CGColorSpaceCreateDeviceRGB()
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width * 4, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}
