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

    // 录制中摄像头断开 / 出错（cameraFailure 事件）：只记原因、不改录制状态；重复只留第一条；非录制中忽略
    var cameraEventState = RecordHelperSessionState()
    let cameraStart = cameraEventState.beginStart()
    tb.expect(!cameraEventState.recordCameraFailure("还没开录"), "start 回应前忽略摄像头失败事件")
    _ = cameraEventState.completeStart(id: cameraStart, ok: true, error: nil, microphoneFailure: nil, cameraFailure: nil)
    tb.expect(cameraEventState.recordCameraFailure("摄像头已断开连接或不可用"), "录制中接受摄像头失败事件")
    tb.expectEqual(cameraEventState.cameraFailure, "摄像头已断开连接或不可用", "摄像头失败原因被记下（供停录后提示）")
    tb.expectEqual(cameraEventState.phase, .recording, "摄像头失败事件不改变录制状态")
    tb.expect(cameraEventState.recordCameraFailure("第二条原因"), "再次上报仍被接受")
    tb.expectEqual(cameraEventState.cameraFailure, "摄像头已断开连接或不可用", "第一次的原因保留")
    let cameraWire = RecordHelperWire.encode(RecordHelperMessage(event: .cameraFailure, cameraFailure: "摄像头已断开连接或不可用"))
    tb.expectEqual(RecordHelperWire.decode(line: cameraWire),
                   RecordHelperMessage(event: .cameraFailure, cameraFailure: "摄像头已断开连接或不可用"),
                   "cameraFailure 事件线协议往返")
    var idleCameraState = RecordHelperSessionState()
    tb.expect(!idleCameraState.recordCameraFailure("空闲时忽略"), "空闲时忽略摄像头失败事件")
    tb.expectEqual(idleCameraState.cameraFailure, nil, "空闲时不留摄像头失败原因")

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

    // 退出分类：exit 0 空闲退出不报错；非 0 / 信号 / 在录 / 在途请求 / 有 UI 才报意外
    do {
        let idle = RecordHelperSessionState()
        tb.expectEqual(idle.exitHandling(closedByUs: true, hasActiveUI: false,
                                         terminationStatus: 0, terminatedBySignal: false),
                       RecordHelperExitHandling.ignore, "我们关了 stdin 且无在途请求 → 忽略")
        tb.expectEqual(idle.exitHandling(closedByUs: false, hasActiveUI: false,
                                         terminationStatus: 0, terminatedBySignal: false),
                       RecordHelperExitHandling.releaseClientQuietly, "空闲 + 没 UI + 退出码 0 → 正常放掉客户端")
        tb.expectEqual(idle.exitHandling(closedByUs: false, hasActiveUI: false,
                                         terminationStatus: 1, terminatedBySignal: false),
                       RecordHelperExitHandling.unexpected, "空闲但退出码 1 → 意外")
        tb.expectEqual(idle.exitHandling(closedByUs: false, hasActiveUI: false,
                                         terminationStatus: 15, terminatedBySignal: true),
                       RecordHelperExitHandling.unexpected, "空闲但被信号终止（哪怕状态 0）→ 意外")
        tb.expectEqual(idle.exitHandling(closedByUs: false, hasActiveUI: true,
                                         terminationStatus: 0, terminatedBySignal: false),
                       RecordHelperExitHandling.unexpected, "还有 UI 挂着时退出码 0 也当意外")
        tb.expectEqual(idle.exitHandling(closedByUs: true, hasActiveUI: false,
                                         terminationStatus: 1, terminatedBySignal: false),
                       RecordHelperExitHandling.ignore, "我们主动关的（正常收尾）不看退出码")

        var recording = RecordHelperSessionState()
        let recStart = recording.beginStart()
        _ = recording.completeStart(id: recStart, ok: true, error: nil, microphoneFailure: nil, cameraFailure: nil)
        tb.expectEqual(recording.exitHandling(closedByUs: false, hasActiveUI: false,
                                              terminationStatus: 0, terminatedBySignal: false),
                       RecordHelperExitHandling.unexpected, "录制中退出码 0 仍算意外退出")

        var pending = RecordHelperSessionState()
        _ = pending.beginStart()
        tb.expectEqual(pending.exitHandling(closedByUs: false, hasActiveUI: false,
                                            terminationStatus: 0, terminatedBySignal: false),
                       RecordHelperExitHandling.unexpected, "start 在途时退出码 0 也算意外（请求要失败）")
        tb.expectEqual(pending.exitHandling(closedByUs: true, hasActiveUI: false,
                                            terminationStatus: 0, terminatedBySignal: false),
                       RecordHelperExitHandling.unexpected, "我们关了 stdin 但还有在途请求 → 也得按失败收尾")
    }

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

    // ============================================================
    // MARK: - 6) 录屏 UI 协议（窗口搬进 helper）：消息往返 / 裁剪区间编解码
    // ============================================================

    let selection = CGRect(x: 40.5, y: 80.25, width: 640, height: 360)
    let visibleFrame = CGRect(x: 0, y: 0, width: 1920, height: 1055)

    let readyCommand = RecordHelperMessage(command: .controlReady, options: options,
                                           selection: selection, visibleFrame: visibleFrame)
    tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(readyCommand).dropLast()),
                   readyCommand, "controlReady 命令往返（选项 + 选区 + 可见区域）")
    let countdownCommand = RecordHelperMessage(command: .controlCountdown, selection: selection,
                                               visibleFrame: visibleFrame, seconds: 3)
    tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(countdownCommand).dropLast()),
                   countdownCommand, "controlCountdown 命令往返（倒计时秒数）")
    let countdownTick = RecordHelperMessage(command: .controlCountdownUpdate, seconds: 2)
    tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(countdownTick).dropLast()),
                   countdownTick, "controlCountdownUpdate 命令往返")
    for command in [RecordHelperMessage.Command.controlClose,
                    .frameClose, .clickHighlightStop, .annotationStop,
                    .audioMeterStop, .keystrokeMonitorStart, .keystrokeMonitorStop, .previewClose] {
        let message = RecordHelperMessage(command: command)
        tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(message).dropLast()), message,
                       "\(command.rawValue) 命令往返")
    }
    for command in [RecordHelperMessage.Command.frameSteady, .frameFlashing,
                    .clickHighlightStart, .annotationStart, .audioMeterStart] {
        let message = RecordHelperMessage(command: command, selection: selection)
        tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(message).dropLast()), message,
                       "\(command.rawValue) 命令往返（带选区）")
    }
    let trimmingOn = RecordHelperMessage(command: .previewSetTrimming, trimming: true)
    tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(trimmingOn).dropLast()), trimmingOn,
                   "previewSetTrimming 命令往返（true）")
    let trimmingOff = RecordHelperMessage(command: .previewSetTrimming, trimming: false)
    tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(trimmingOff).dropLast()), trimmingOff,
                   "previewSetTrimming 命令往返（false）")
    let previewShow = RecordHelperMessage(command: .previewShow, format: .gif, result: result, fileSize: 123_456)
    let decodedPreviewShow = RecordHelperWire.decode(line: RecordHelperWire.encode(previewShow).dropLast())
    tb.expectEqual(decodedPreviewShow, previewShow, "previewShow 命令往返（结果 + 格式 + 文件大小）")
    tb.expectEqual(decodedPreviewShow?.fileSize, 123_456, "previewShow 文件大小往返")
    tb.expectEqual(decodedPreviewShow?.format, .gif, "previewShow 格式往返")

    // UI 回执事件
    let controlStartEvent = RecordHelperMessage(event: .controlStart, options: options)
    tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(controlStartEvent).dropLast()),
                   controlStartEvent, "controlStart 事件往返（带回面板当前选项）")
    let controlOptionsEvent = RecordHelperMessage(event: .controlOptions, options: options)
    tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(controlOptionsEvent).dropLast()),
                   controlOptionsEvent, "controlOptions 事件往返")
    for event in [RecordHelperMessage.Event.controlStop, .controlCancel, .previewDiscard] {
        let message = RecordHelperMessage(event: event)
        tb.expectEqual(RecordHelperWire.decode(line: RecordHelperWire.encode(message).dropLast()), message,
                       "\(event.rawValue) 事件往返")
    }
    let multiTrim = RecordingTrim(segments: [RecordingTrimSegment(start: 0.5, end: 2.25),
                                             RecordingTrimSegment(start: 4, end: 2.5)])
    let previewSaveEvent = RecordHelperMessage(event: .previewSave, trim: multiTrim)
    let decodedPreviewSave = RecordHelperWire.decode(line: RecordHelperWire.encode(previewSaveEvent).dropLast())
    tb.expectEqual(decodedPreviewSave, previewSaveEvent, "previewSave 事件往返（多段裁剪区间）")
    tb.expectEqual(decodedPreviewSave?.trim, multiTrim, "previewSave 带回的裁剪区间逐段一致")
    // 裁剪区间本身 Codable（空数组回退成单段占位；保留段按原样解码）
    let decodedEmptyTrim = try? JSONDecoder().decode(RecordingTrim.self, from: Data(#"{"segments":[]}"#.utf8))
    tb.expectEqual(decodedEmptyTrim, RecordingTrim(segments: []), "空 segments 解码回退成单段占位")
    let decodedTrim = try? JSONDecoder().decode(RecordingTrim.self,
                                                from: Data(#"{"segments":[{"start":1,"end":2.5}]}"#.utf8))
    tb.expectEqual(decodedTrim, RecordingTrim(start: 1, end: 2.5), "单段裁剪区间解码")
    let badTrim = try? JSONDecoder().decode(RecordingTrim.self, from: Data(#"{"segments":"oops"}"#.utf8))
    tb.expect(badTrim == nil, "坏裁剪区间解码失败")

    // 新命令 / 新事件名都认（未知值仍拒收）
    tb.expectEqual(RecordHelperWire.decode(line: Data(#"{"command":"previewShow"}"#.utf8))?.command, .previewShow,
                   "previewShow 命令名可解码")
    tb.expectEqual(RecordHelperWire.decode(line: Data(#"{"event":"previewDiscard"}"#.utf8))?.event, .previewDiscard,
                   "previewDiscard 事件名可解码")
    tb.expect(RecordHelperWire.decode(line: Data(#"{"command":"windowMove"}"#.utf8)) == nil,
              "未知 UI 命令仍拒收")

    // ============================================================
    // MARK: - 7) 主进程侧 UI 会话状态（RecordHelperUIState）
    // ============================================================

    var ui = RecordHelperUIState()
    tb.expect(!ui.isActive, "初始没有任何 UI 挂着")
    tb.expect(ui.control == nil, "初始没有控制条")
    ui.showControlReady()
    tb.expectEqual(ui.control, .ready, "就绪态控制条")
    tb.expect(ui.isActive, "控制条挂着 → UI 活跃")
    ui.showControlCountdown()
    tb.expectEqual(ui.control, .countdown, "切到倒计时控制条")
    tb.expect(ui.isActive, "倒计时控制条也是 UI 活跃")
    ui.closeControl()
    tb.expect(ui.control == nil, "closeControl 收起控制条")
    tb.expect(!ui.isActive, "控制条收起后没有 UI 挂着")

    ui.showFrame()
    tb.expect(ui.isActive, "红框挂着 → UI 活跃")
    ui.closeFrame()
    tb.expect(!ui.isActive, "红框收起后 UI 不活跃")
    ui.startClickHighlight()
    tb.expect(ui.isActive, "点击光圈挂着 → UI 活跃")
    ui.stopClickHighlight()
    tb.expect(!ui.isActive, "点击光圈收起后 UI 不活跃")
    ui.startAnnotation()
    tb.expect(ui.isActive, "实时标注挂着 → UI 活跃")
    ui.stopAnnotation()
    tb.expect(!ui.isActive, "实时标注收起后 UI 不活跃")
    ui.startAudioMeter()
    tb.expect(ui.isActive, "音量表挂着 → UI 活跃")
    ui.stopAudioMeter()
    tb.expect(!ui.isActive, "音量表收起后 UI 不活跃")
    ui.startKeystrokeMonitor()
    tb.expect(ui.isActive, "按键监听挂着 → UI 活跃")
    ui.stopKeystrokeMonitor()
    tb.expect(!ui.isActive, "按键监听停下后 UI 不活跃")
    ui.showPreview()
    tb.expect(ui.isActive, "预览窗开着 → UI 活跃")
    tb.expect(ui.preview, "preview 标志")
    ui.closePreview()
    tb.expect(!ui.isActive, "预览窗关了 → UI 不活跃")

    // 多个叠加同时挂着：关掉一个仍活跃，全关才不活跃
    ui.showControlReady()
    ui.showFrame()
    ui.startClickHighlight()
    tb.expect(ui.isActive, "控制条 + 红框 + 点击光圈同时在")
    ui.closeFrame()
    tb.expect(ui.isActive, "关掉红框，还有控制条 / 点击光圈 → 仍活跃")
    ui.stopClickHighlight()
    tb.expect(ui.isActive, "只剩控制条 → 仍活跃")
    ui.closeControl()
    tb.expect(!ui.isActive, "全关掉 → 不活跃")

    // 预览与叠加同时：预览开着时关掉叠加不影响 preview
    ui.showPreview()
    ui.showFrame()
    ui.closeFrame()
    tb.expect(ui.preview && ui.isActive, "预览还在 → 仍活跃")
    ui.reset()
    tb.expect(!ui.isActive, "reset 后全部清空")
    tb.expect(ui.control == nil && !ui.preview, "reset 清掉控制条与预览")

    // ============================================================
    // MARK: - 8) 录屏客户端（RecordHelperClient）：UI 命令 / 生命周期（假 helper）
    // ============================================================

    // 假 helper：把 stdin 每一行落到日志；按命令回对应事件文件里的那一行；stdin EOF 后写 DONE 文件再退出
    let fakeScript = """
    log="$1"; cs="$2"; start="$3"; stop="$4"; discard="$5"; done="$1.done"
    while IFS= read -r line; do
      printf '%s\\n' "$line" >> "$log"
      case "$line" in
        *'"command":"controlReady"'*) cat "$cs" ;;
        *'"command":"start"'*) cat "$start" ;;
        *'"command":"stop"'*) cat "$stop" ;;
        *'"command":"previewShow"'*) cat "$discard" ;;
      esac
    done
    echo DONE > "$done"
    """

    do {
        let logURL = rhTempFileURL(prefix: "rh-log", ext: "jsonl")
        let doneURL = URL(fileURLWithPath: logURL.path + ".done")
        let csURL = rhTempFileURL(prefix: "rh-cs", ext: "jsonl")
        let startURL = rhTempFileURL(prefix: "rh-start", ext: "jsonl")
        let stopURL = rhTempFileURL(prefix: "rh-stop", ext: "jsonl")
        let discardURL = rhTempFileURL(prefix: "rh-discard", ext: "jsonl")

        let controlOpts = RecordingOptions(frameRate: 24, showsCursor: false, capturesSystemAudio: true,
                                           capturesMicrophone: false, quality: .hd, countdownSeconds: 3,
                                           microphoneDeviceID: nil, liveAnnotation: true, displaysKeystrokes: false,
                                           showsCamera: false)
        let controlStartLine = RecordHelperMessage(event: .controlStart, options: controlOpts)
        let startOKLine = RecordHelperMessage(event: .startResult, id: 1, ok: true)
        let stopOKLine = RecordHelperMessage(event: .stopResult, id: 2, ok: true, result: result)
        let discardLine = RecordHelperMessage(event: .previewDiscard)
        try? RecordHelperWire.encode(controlStartLine).write(to: csURL)
        try? RecordHelperWire.encode(startOKLine).write(to: startURL)
        try? RecordHelperWire.encode(stopOKLine).write(to: stopURL)
        try? RecordHelperWire.encode(discardLine).write(to: discardURL)

        let client = RecordHelperClient(overlay: RecordingOverlayState(),
                                        executableURL: URL(fileURLWithPath: "/bin/sh"),
                                        arguments: ["-c", fakeScript, "sh",
                                                    logURL.path, csURL.path, startURL.path, stopURL.path,
                                                    discardURL.path],
                                        environment: [:])
        let lock = NSLock()
        var gotControlOptions: RecordingOptions?
        var gotPreviewDiscard = 0
        var gotUnexpectedExit: RecordingError?
        var helperClosedCount = 0
        client.onControlStart = { options in
            lock.lock(); gotControlOptions = options; lock.unlock()
        }
        client.onPreviewDiscard = {
            lock.lock(); gotPreviewDiscard += 1; lock.unlock()
        }
        // 这个假 helper 不发 previewSave 事件：保留回调接线，只占位不记录（避免未读变量 warning）
        client.onPreviewSave = { _ in }
        client.onUnexpectedUIExit = { error in
            lock.lock(); gotUnexpectedExit = error; lock.unlock()
        }
        client.onHelperClosed = {
            lock.lock(); helperClosedCount += 1; lock.unlock()
        }

        // 1) 选区就绪控制条：懒拉起 helper，把 controlReady 送到；helper 回的 controlStart 事件带选项回来
        client.showControlReady(selection: selection, visibleFrame: visibleFrame, options: controlOpts)
        let readyExpected = RecordHelperMessage(command: .controlReady, options: controlOpts,
                                                selection: selection, visibleFrame: visibleFrame)
        tb.expect(rhWaitForMessages(logURL, equals: [readyExpected], seconds: 5),
                  "showControlReady 把 controlReady 命令送到 helper")
        tb.expect(client.hasActiveUI, "控制条挂着 → hasActiveUI")
        tb.expect(rhPumpMain(seconds: 5) {
            lock.lock(); defer { lock.unlock() }
            return gotControlOptions != nil
        }, "helper 的 controlStart 事件回到主进程")
        tb.expectEqual(gotControlOptions, controlOpts, "controlStart 事件带回面板当前选项")

        // 2) 倒计时 / 逐秒更新 / 收起控制条：命令按顺序到达，收起后 UI 不再活跃
        client.showControlCountdown(seconds: 3, selection: selection, visibleFrame: visibleFrame)
        client.updateControlCountdown(seconds: 2)
        client.closeControl()
        let countdownExpected = [
            RecordHelperMessage(command: .controlCountdown, selection: selection, visibleFrame: visibleFrame, seconds: 3),
            RecordHelperMessage(command: .controlCountdownUpdate, seconds: 2),
            RecordHelperMessage(command: .controlClose),
        ]
        tb.expect(rhWaitForMessages(logURL, equals: [readyExpected] + countdownExpected, seconds: 5),
                  "控制条倒计时 / 更新 / 收起命令按顺序送达")
        tb.expect(!client.hasActiveUI, "控制条收起后 hasActiveUI 为 false")

        // 3) 红框 + 点击光圈 + 开录 → 停止：stop 完成后 helper 不能被关掉（录后预览还要用同一个 helper）
        client.showFrameSteady(selection: selection)
        client.startClickHighlight(selection: selection)
        let startTaskLock = NSLock()
        var startDone = false
        var startError: Error?
        Task.detached {
            do {
                try await client.start(region: region, outputURL: URL(fileURLWithPath: "/tmp/rh-x.mp4"),
                                       options: controlOpts, format: .mp4, gifSampleRate: 12)
            } catch {
                startTaskLock.withLock { startError = error }
            }
            startTaskLock.withLock { startDone = true }
        }
        tb.expect(rhPumpMain(seconds: 5) {
            startTaskLock.lock(); defer { startTaskLock.unlock() }
            return startDone
        }, "start 收到 startResult")
        tb.expect(startError == nil, "start 成功（无错误）")
        tb.expect(client.hasActiveUI, "红框 / 点击光圈挂着 → hasActiveUI")

        client.closeFrame()
        client.stopClickHighlight()
        client.closeControl()
        var stopDone = false
        var stopResult: RecordingResult?
        Task.detached {
            do {
                let r = try await client.stop()
                startTaskLock.withLock { stopResult = r }
            } catch {
                startTaskLock.withLock { startError = error }
            }
            startTaskLock.withLock { stopDone = true }
        }
        tb.expect(rhPumpMain(seconds: 5) {
            startTaskLock.lock(); defer { startTaskLock.unlock() }
            return stopDone
        }, "stop 收到 stopResult")
        tb.expectEqual(stopResult, result, "stop 带回录制结果")
        tb.expect(!client.hasActiveUI, "红框 / 点击光圈收起后 hasActiveUI 为 false")
        // stop 之后 helper 仍活着：再发一条 UI 命令，日志里能看到（stdin 没被关）
        client.setPreviewTrimming(true)
        let afterStopExpected = [
            RecordHelperMessage(command: .frameSteady, selection: selection),
            RecordHelperMessage(command: .clickHighlightStart, selection: selection),
            RecordHelperMessage(command: .start, id: 1, region: region, outputPath: "/tmp/rh-x.mp4",
                                options: controlOpts, format: .mp4, gifSampleRate: 12,
                                annotations: [], keystrokes: []),
            RecordHelperMessage(command: .frameClose),
            RecordHelperMessage(command: .clickHighlightStop),
            RecordHelperMessage(command: .controlClose),
            RecordHelperMessage(command: .stop, id: 2),
            RecordHelperMessage(command: .previewSetTrimming, trimming: true),
        ]
        tb.expect(rhWaitForMessages(logURL, equals: [readyExpected] + countdownExpected + afterStopExpected, seconds: 5),
                  "stop 完成后 helper 仍活着：后续 UI 命令照常送达（stop 不关 stdin）")

        // 4) 预览窗：开着的时候 closeIfIdle 不能把 helper 关掉；关窗后才真正收掉 helper（EOF → 退）
        let previewShown = client.showPreview(result: result, fileSize: 4096, format: .mp4)
        tb.expect(previewShown, "showPreview 提交成功")
        tb.expect(client.hasActiveUI, "预览窗开着 → hasActiveUI")
        client.closeIfIdle()
        client.setPreviewTrimming(false)
        let previewExpected = afterStopExpected + [
            RecordHelperMessage(command: .previewShow, format: .mp4, result: result, fileSize: 4096),
            RecordHelperMessage(command: .previewSetTrimming, trimming: false),
        ]
        tb.expect(rhWaitForMessages(logURL, equals: [readyExpected] + countdownExpected + previewExpected, seconds: 5),
                  "预览开着时 closeIfIdle 不关 helper（后续命令仍送达）")
        client.closePreview()
        tb.expect(rhWaitForFile(doneURL, seconds: 5), "closePreview 后 helper 收到 EOF 退出（写 DONE）")
        tb.expect(rhPumpMain(seconds: 2) {
            lock.lock(); defer { lock.unlock() }
            return helperClosedCount == 1
        }, "onHelperClosed 回调一次")
        tb.expect(gotUnexpectedExit == nil, "正常收尾不算 helper 意外退出")
        tb.expect(!client.hasActiveUI, "预览关掉后 hasActiveUI 为 false")

        // 清理
        for url in [logURL, doneURL, csURL, startURL, stopURL, discardURL] {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // 预览窗「丢弃」事件：helper 自己关窗并回事件 → 主进程删文件回调 + helper 无 UI 后关 stdin 退出
    do {
        let logURL = rhTempFileURL(prefix: "rh-dlog", ext: "jsonl")
        let doneURL = URL(fileURLWithPath: logURL.path + ".done")
        let csURL = rhTempFileURL(prefix: "rh-dcs", ext: "jsonl")
        let startURL = rhTempFileURL(prefix: "rh-dstart", ext: "jsonl")
        let stopURL = rhTempFileURL(prefix: "rh-dstop", ext: "jsonl")
        let discardURL = rhTempFileURL(prefix: "rh-ddiscard", ext: "jsonl")
        try? RecordHelperWire.encode(RecordHelperMessage(event: .previewDiscard)).write(to: discardURL)
        // 其余响应文件留空（这个场景只发 previewShow，不会用到）
        try? Data().write(to: csURL)
        try? Data().write(to: startURL)
        try? Data().write(to: stopURL)

        let client = RecordHelperClient(overlay: RecordingOverlayState(),
                                        executableURL: URL(fileURLWithPath: "/bin/sh"),
                                        arguments: ["-c", fakeScript, "sh",
                                                    logURL.path, csURL.path, startURL.path, stopURL.path,
                                                    discardURL.path],
                                        environment: [:])
        let lock = NSLock()
        var discarded = 0
        client.onPreviewDiscard = {
            lock.lock(); discarded += 1; lock.unlock()
        }
        tb.expect(client.showPreview(result: result, fileSize: 1, format: .mp4), "showPreview 提交成功")
        tb.expect(rhPumpMain(seconds: 5) {
            lock.lock(); defer { lock.unlock() }
            return discarded == 1
        }, "helper 的 previewDiscard 事件回到主进程")
        tb.expect(rhWaitForFile(doneURL, seconds: 5),
                  "previewDiscard 后没有别的 UI → helper 收到 EOF 退出")
        tb.expect(!client.hasActiveUI, "previewDiscard 后 UI 记账清掉")
        for url in [logURL, doneURL, csURL, startURL, stopURL, discardURL] {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // 空闲自退（退出码 0，像权限提示期间 helper 自己退出）：按正常收尾放掉客户端，不报意外退出
    do {
        let logURL = rhTempFileURL(prefix: "rh-idlelog", ext: "jsonl")
        let script = """
        log="$1"
        while IFS= read -r line; do
          printf '%s\\n' "$line" >> "$log"
          case "$line" in
            *'"command":"controlClose"'*) exit 0 ;;
          esac
        done
        """
        let client = RecordHelperClient(overlay: RecordingOverlayState(),
                                        executableURL: URL(fileURLWithPath: "/bin/sh"),
                                        arguments: ["-c", script, "sh", logURL.path],
                                        environment: [:])
        let lock = NSLock()
        var clipped = 0
        var unexpected: RecordingError?
        client.onUnexpectedUIExit = { error in
            lock.lock(); unexpected = error; lock.unlock()
        }
        client.onHelperClosed = {
            lock.lock(); clipped += 1; lock.unlock()
        }
        client.showControlReady(selection: selection, visibleFrame: visibleFrame, options: .default)
        tb.expect(rhWaitForMessages(logURL, equals: [
            RecordHelperMessage(command: .controlReady, options: .default,
                                selection: selection, visibleFrame: visibleFrame),
        ], seconds: 5), "控制条命令送达（helper 已拉起）")
        client.closeControl()
        tb.expect(rhPumpMain(seconds: 5) {
            lock.lock(); defer { lock.unlock() }
            return clipped == 1
        }, "helper 空闲退出码 0 → onHelperClosed 回调一次（放掉客户端）")
        _ = rhPumpMain(seconds: 0.2) { false }   // 等一拍主循环，确认不会补发意外退出回调
        lock.lock(); let unexpectedErr = unexpected; let closedCount = clipped; lock.unlock()
        tb.expect(unexpectedErr == nil, "空闲退出码 0 不报「意外退出」")
        tb.expectEqual(closedCount, 1, "只回调一次 onHelperClosed")
        try? FileManager.default.removeItem(at: logURL)
    }

    // 仍然还有 UI 挂着时 helper 退出码 0 → 属于意外退出（报错）
    do {
        let script = """
        IFS= read -r line
        exit 0
        """
        let client = RecordHelperClient(overlay: RecordingOverlayState(),
                                        executableURL: URL(fileURLWithPath: "/bin/sh"),
                                        arguments: ["-c", script, "sh"],
                                        environment: [:])
        let lock = NSLock()
        var failures: [RecordingError] = []
        client.onUnexpectedUIExit = { error in
            lock.lock(); failures.append(error); lock.unlock()
        }
        client.showControlReady(selection: selection, visibleFrame: visibleFrame, options: .default)
        tb.expect(rhPumpMain(seconds: 5) {
            lock.lock(); defer { lock.unlock() }
            return failures.count == 1
        }, "控制条挂着时 helper 退出码 0 → 仍按意外退出通知")
        if case .helperUnavailable? = failures.first {
            tb.expect(true, "错误类型是 helperUnavailable")
        } else {
            tb.expect(false, "错误类型应是 helperUnavailable，实际：\(String(describing: failures.first))")
        }
    }

    // start 在途时 helper 退出码 0 → start 抛 helperUnavailable（不能当正常取消）
    do {
        let script = """
        IFS= read -r line
        exit 0
        """
        let client = RecordHelperClient(overlay: RecordingOverlayState(),
                                        executableURL: URL(fileURLWithPath: "/bin/sh"),
                                        arguments: ["-c", script, "sh"],
                                        environment: [:])
        let lock = NSLock()
        var startError: Error?
        var done = false
        Task.detached {
            do {
                try await client.start(region: region, outputURL: URL(fileURLWithPath: "/tmp/rh-idle-exit.mp4"),
                                       options: .default, format: .mp4, gifSampleRate: 12)
            } catch {
                lock.lock(); startError = error; lock.unlock()
            }
            lock.lock(); done = true; lock.unlock()
        }
        tb.expect(rhPumpMain(seconds: 5) {
            lock.lock(); defer { lock.unlock() }
            return done
        }, "start 在途时 helper 退出 → start 立即失败返回")
        lock.lock(); let err = startError; lock.unlock()
        if case RecordingError.helperUnavailable(let message)? = err as? RecordingError {
            tb.expect(message.contains("0"), "错误原因带退出码 0（实际：\(message)）")
        } else {
            tb.expect(false, "应抛 helperUnavailable，实际：\(String(describing: err))")
        }
    }

    // 空闲期非 0 退出码 / 被信号终止：不算正常空闲退出，下一次 start 抛真实原因
    for (label, scriptBody, expectedFragment) in [
        ("非 0 退出码", "exit 7", "7"),
        ("信号终止", "kill -TERM $$", "15"),
    ] {
        let logURL = rhTempFileURL(prefix: "rh-nonzero-log", ext: "jsonl")
        let script = """
        log="$1"
        while IFS= read -r line; do
          printf '%s\\n' "$line" >> "$log"
          case "$line" in
            *'"command":"controlClose"'*) \(scriptBody) ;;
          esac
        done
        """
        let client = RecordHelperClient(overlay: RecordingOverlayState(),
                                        executableURL: URL(fileURLWithPath: "/bin/sh"),
                                        arguments: ["-c", script, "sh", logURL.path],
                                        environment: [:])
        let lock = NSLock()
        var failures: [RecordingError] = []
        client.onUnexpectedUIExit = { error in
            lock.lock(); failures.append(error); lock.unlock()
        }
        client.showControlReady(selection: selection, visibleFrame: visibleFrame, options: .default)
        _ = rhWaitForMessages(logURL, equals: [
            RecordHelperMessage(command: .controlReady, options: .default,
                                selection: selection, visibleFrame: visibleFrame),
        ], seconds: 5)
        client.closeControl()
        _ = rhPumpMain(seconds: 0.5) {
            lock.lock(); defer { lock.unlock() }
            return !failures.isEmpty
        }
        var startError: Error?
        var done = false
        Task.detached {
            do {
                try await client.start(region: region, outputURL: URL(fileURLWithPath: "/tmp/rh-bad-exit.mp4"),
                                       options: .default, format: .mp4, gifSampleRate: 12)
            } catch {
                lock.lock(); startError = error; lock.unlock()
            }
            lock.lock(); done = true; lock.unlock()
        }
        tb.expect(rhPumpMain(seconds: 5) {
            lock.lock(); defer { lock.unlock() }
            return done
        }, "\(label)：下一次 start 立刻失败返回")
        if let error = startError as? RecordingError, case .helperUnavailable(let message) = error {
            tb.expect(message.contains(expectedFragment), "\(label)：错误原因带 \(expectedFragment)（实际：\(message)）")
        } else {
            tb.expect(false, "\(label)：应抛 helperUnavailable，实际：\(String(describing: startError))")
        }
        try? FileManager.default.removeItem(at: logURL)
    }

    // helper 起不来（可执行文件不存在）：UI 命令不冷崩溃，回调一次 onUnexpectedUIExit 且 UI 记账不脏
    do {
        let client = RecordHelperClient(overlay: RecordingOverlayState(),
                                        executableURL: URL(fileURLWithPath: "/nonexistent/tshot-record-helper"),
                                        arguments: [], environment: [:])
        let lock = NSLock()
        var failures: [RecordingError] = []
        client.onUnexpectedUIExit = { error in
            lock.lock(); failures.append(error); lock.unlock()
        }
        client.showControlReady(selection: selection, visibleFrame: visibleFrame, options: .default)
        tb.expect(!client.hasActiveUI, "helper 起不来时 UI 记账不变脏")
        tb.expect(rhPumpMain(seconds: 5) {
            lock.lock(); defer { lock.unlock() }
            return failures.count == 1
        }, "helper 起不来 → onUnexpectedUIExit 回调一次")
        if case .helperUnavailable? = failures.first {
            tb.expect(true, "错误类型是 helperUnavailable")
        } else {
            tb.expect(false, "错误类型应是 helperUnavailable，实际：\(String(describing: failures.first))")
        }
        // 再发 UI 命令不重复回调
        client.startClickHighlight(selection: selection)
        _ = rhPumpMain(seconds: 0.2) { false }
        tb.expectEqual(failures.count, 1, "helper 起不来只通知一次")
        tb.expect(!client.showPreview(result: result, fileSize: 0, format: .mp4), "起不来时 showPreview 返回 false")
    }

    if tb.failures == 0 {
        print("✅ 录屏 helper \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 录屏 helper \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}

// MARK: - 录屏 helper 客户端测试小工具

private func rhTempFileURL(prefix: String, ext: String) -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-\(prefix)-\(UUID().uuidString).\(ext)")
}

/// 读日志文件里的完整 JSON Lines（最后一行还没换行就不算完整）
private func rhReadMessages(_ url: URL) -> [RecordHelperMessage]? {
    guard let data = try? Data(contentsOf: url), data.last == 0x0A else { return nil }
    var messages: [RecordHelperMessage] = []
    var buffer = RecordHelperLineBuffer()
    buffer.append(data)
    while let message = buffer.nextMessage() { messages.append(message) }
    let lineCount = data.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
    return messages.count == lineCount ? messages : nil
}

/// 等日志里的消息序列与期望完全一致
private func rhWaitForMessages(_ url: URL, equals expected: [RecordHelperMessage], seconds: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if rhReadMessages(url) == expected { return true }
        usleep(10_000)
    }
    return rhReadMessages(url) == expected
}

/// 等某个标记文件出现（假 helper 收到 EOF 退出后写的）
private func rhWaitForFile(_ url: URL, seconds: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if FileManager.default.fileExists(atPath: url.path) { return true }
        usleep(10_000)
    }
    return FileManager.default.fileExists(atPath: url.path)
}

/// 在主线程上跑 RunLoop 等条件成立（客户端事件走主队列，必须泵主循环才会派发）
private func rhPumpMain(seconds: TimeInterval, until condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    return condition()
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
