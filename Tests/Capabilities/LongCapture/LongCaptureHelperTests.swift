import CoreGraphics
import Foundation

private let tb = TestBed("LongCaptureHelperTests.swift")

/// 长截图 helper 协议（`LongCaptureHelperMessages.swift`）断言：
/// 入口判定、JSON Lines 编解码 + 行缓冲、方向 / 矩形 / StitchConfig 走线、预览与导出文件名、
/// 导出请求表与主进程生命周期判定（helper 意外退出只报一次错 / 正常收尾后不报错）。
func runLongCaptureHelperTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // MARK: 1) 子进程入口判定

    tb.expectEqual(LongCaptureHelperProtocol.flag, "--longcapture-helper", "隐藏入口参数")
    tb.expectEqual(LongCaptureHelperProtocol.envKey, "TSHOT_LONGCAPTURE_HELPER", "子进程环境标记")
    tb.expect(LongCaptureHelperProtocol.shouldRun(arguments: ["tShot", "--longcapture-helper"],
                                                  environment: ["TSHOT_LONGCAPTURE_HELPER": "1"]),
              "带 --longcapture-helper + 环境标记 → 走 helper 入口")
    tb.expect(!LongCaptureHelperProtocol.shouldRun(arguments: ["tShot"], environment: [:]), "普通启动不走 helper 入口")
    tb.expect(!LongCaptureHelperProtocol.shouldRun(arguments: ["tShot", "--longcapture-helper"], environment: [:]),
              "只有参数没有环境标记 → 不启动")
    tb.expect(!LongCaptureHelperProtocol.shouldRun(arguments: ["tShot"], environment: ["TSHOT_LONGCAPTURE_HELPER": "1"]),
              "只有环境标记没有参数 → 不启动")
    tb.expect(!LongCaptureHelperProtocol.shouldRun(arguments: ["tShot", "--longcapture-helper"],
                                                   environment: ["TSHOT_LONGCAPTURE_HELPER": "0"]),
              "环境标记不是 1 → 不启动")
    tb.expect(!LongCaptureHelperProtocol.shouldRun(arguments: ["tShot", "--pin-helper"],
                                                   environment: ["TSHOT_LONGCAPTURE_HELPER": "1"]),
              "其它 helper 参数不误触长截图 helper")

    // MARK: 2) 工作目录文件名 / 路径校验

    tb.expectEqual(LongCaptureHelperProtocol.previewFileName(version: 0), "preview-0.rgba", "预览第 0 槽")
    tb.expectEqual(LongCaptureHelperProtocol.previewFileName(version: 1), "preview-1.rgba", "预览第 1 槽")
    tb.expectEqual(LongCaptureHelperProtocol.previewFileName(version: 2), "preview-0.rgba", "版本 2 回第 0 槽（双槽交替）")
    tb.expectEqual(LongCaptureHelperProtocol.previewFileName(version: 3), "preview-1.rgba", "版本 3 回第 1 槽")
    tb.expectEqual(LongCaptureHelperProtocol.previewFileName(version: 17), "preview-1.rgba", "奇数版本走第 1 槽")
    tb.expectEqual(LongCaptureHelperProtocol.previewFileName(version: 100), "preview-0.rgba", "偶数版本走第 0 槽")
    tb.expectEqual(LongCaptureHelperProtocol.exportFileName(requestID: 1), "export-1.png", "导出文件名带请求号（1）")
    tb.expectEqual(LongCaptureHelperProtocol.exportFileName(requestID: 42), "export-42.png", "导出文件名带请求号（42）")

    tb.expect(LongCaptureHelperProtocol.isPathInsideWorkDirectory("/tmp/work/export-1.png", workDirectory: "/tmp/work"),
              "工作目录内的直接文件 → 合法")
    tb.expect(LongCaptureHelperProtocol.isPathInsideWorkDirectory("/tmp/work/sub/a.png", workDirectory: "/tmp/work"),
              "工作目录内的子目录文件 → 合法")
    tb.expect(!LongCaptureHelperProtocol.isPathInsideWorkDirectory("/tmp/work", workDirectory: "/tmp/work"),
              "工作目录本身不是合法导出文件")
    tb.expect(!LongCaptureHelperProtocol.isPathInsideWorkDirectory("/tmp/work2/a.png", workDirectory: "/tmp/work"),
              "前缀相同的兄弟目录 → 拒绝")
    tb.expect(!LongCaptureHelperProtocol.isPathInsideWorkDirectory("/tmp/work/../evil.png", workDirectory: "/tmp/work"),
              "用 .. 逃出工作目录 → 拒绝")
    tb.expect(!LongCaptureHelperProtocol.isPathInsideWorkDirectory("/etc/passwd", workDirectory: "/tmp/work"),
              "工作目录外绝对路径 → 拒绝")
    tb.expect(!LongCaptureHelperProtocol.isPathInsideWorkDirectory("export-1.png", workDirectory: "/tmp/work"),
              "相对路径 → 拒绝")
    tb.expect(!LongCaptureHelperProtocol.isPathInsideWorkDirectory("/tmp/work/a.png", workDirectory: "tmp/work"),
              "工作目录不是绝对路径 → 拒绝")
    tb.expect(!LongCaptureHelperProtocol.isPathInsideWorkDirectory("", workDirectory: "/tmp/work"), "空路径 → 拒绝")
    tb.expect(!LongCaptureHelperProtocol.isPathInsideWorkDirectory("/tmp/work/a.png", workDirectory: ""), "空工作目录 → 拒绝")

    // MARK: 3) 方向映射

    for direction in [ScrollDirection.down, .up, .right, .left] {
        let wire = LongCaptureHelperDirection(direction)
        tb.expectEqual(wire.scrollDirection, direction, "ScrollDirection → wire → ScrollDirection 往返（\(direction)）")
        tb.expect(wire.scrollDirection.isHorizontal == direction.isHorizontal, "水平 / 垂直属性往返不变（\(direction)）")
    }
    tb.expectEqual(Set(LongCaptureHelperDirection.allCases.map(\.rawValue)),
                   Set(["down", "up", "right", "left"]), "wire 方向字符串表稳定")
    tb.expectEqual(LongCaptureHelperDirection(rawValue: "left")?.scrollDirection, .left, "wire 字符串解码为方向")

    // MARK: 4) 消息编解码（JSON Lines）

    let start = LongCaptureHelperMessage(
        command: .start,
        displayID: 21,
        selectionRect: [10.5, 20.25, 800, 600],
        includingWindowNumbers: [101, 102],
        excludingWindowNumbers: [201],
        streamEnabled: true,
        previewPixelWidth: 480,
        previewViewportAspect: 3.25,
        config: StitchConfig(sampleStep: 2, probeLines: 16, maxMeanDiff: 6.5, lineTolerance: 12,
                             badLineRatioLimit: 0.05, minOverlap: 20, maxLength: 20000,
                             fixedBandLines: 44, trailingFixedBandLines: 36, maxCrossAxisShiftPx: 6),
        workDirectory: "/private/tmp/tshot-longcapture-x"
    )
    let startDecoded = LongCaptureHelperWire.decode(line: stripNewline(LongCaptureHelperWire.encode(start)))
    tb.expectEqual(startDecoded, start, "start 命令全字段往返一致")

    let canvas = LongCaptureHelperMessage(
        event: .canvas, direction: .right, version: 7, pixelWidth: 1920, pixelHeight: 3400,
        previewPath: "/tmp/work/preview-1.rgba", previewWidth: 240, previewHeight: 400,
        isAtLimit: true, consecutiveFailures: 2, hasAlignmentRisk: true, captureError: "抓帧失败：X"
    )
    tb.expectEqual(LongCaptureHelperWire.decode(line: stripNewline(LongCaptureHelperWire.encode(canvas))), canvas,
                   "canvas 事件全字段往返一致")

    let canvasNoPreview = LongCaptureHelperMessage(event: .canvas, version: 0, pixelWidth: 0, pixelHeight: 0)
    tb.expectEqual(LongCaptureHelperWire.decode(line: stripNewline(LongCaptureHelperWire.encode(canvasNoPreview))),
                   canvasNoPreview, "canvas（无预览 / 无方向）往返一致")

    let hint = LongCaptureHelperMessage(command: .hintDirection, direction: .up)
    tb.expectEqual(LongCaptureHelperWire.decode(line: stripNewline(LongCaptureHelperWire.encode(hint))), hint,
                   "hintDirection 往返一致")
    let pause = LongCaptureHelperMessage(command: .pause, clearingPreview: true)
    tb.expectEqual(LongCaptureHelperWire.decode(line: stripNewline(LongCaptureHelperWire.encode(pause))), pause,
                   "pause 往返一致")
    let pauseFalse = LongCaptureHelperMessage(command: .pause, clearingPreview: false)
    tb.expectEqual(LongCaptureHelperWire.decode(line: stripNewline(LongCaptureHelperWire.encode(pauseFalse))),
                   pauseFalse, "pause(false) 不丢字段")
    let resume = LongCaptureHelperMessage(command: .resume)
    tb.expectEqual(LongCaptureHelperWire.decode(line: stripNewline(LongCaptureHelperWire.encode(resume))), resume,
                   "resume 往返一致")
    let export = LongCaptureHelperMessage(command: .export, requestID: 5, path: "/tmp/work/export-5.png")
    tb.expectEqual(LongCaptureHelperWire.decode(line: stripNewline(LongCaptureHelperWire.encode(export))), export,
                   "export 命令往返一致")
    let exported = LongCaptureHelperMessage(event: .exported, requestID: 5, path: "/tmp/work/export-5.png",
                                            pixelWidth: 1920, pixelHeight: 8000)
    tb.expectEqual(LongCaptureHelperWire.decode(line: stripNewline(LongCaptureHelperWire.encode(exported))), exported,
                   "exported 事件往返一致")
    let exportFailed = LongCaptureHelperMessage(event: .exportFailed, requestID: 5, message: "no canvas")
    tb.expectEqual(LongCaptureHelperWire.decode(line: stripNewline(LongCaptureHelperWire.encode(exportFailed))),
                   exportFailed, "exportFailed 事件往返一致")
    let fatal = LongCaptureHelperMessage(event: .fatal, message: "无法启动")
    tb.expectEqual(LongCaptureHelperWire.decode(line: stripNewline(LongCaptureHelperWire.encode(fatal))), fatal,
                   "fatal 事件往返一致")
    let stop = LongCaptureHelperMessage(command: .stop)
    tb.expectEqual(LongCaptureHelperWire.decode(line: stripNewline(LongCaptureHelperWire.encode(stop))), stop,
                   "stop 往返一致")

    // 线协议格式
    let encoded = LongCaptureHelperWire.encode(stop)
    tb.expect(encoded.last == 0x0A, "encode 补一个换行")
    tb.expectEqual(encoded.filter { $0 == 0x0A }.count, 1, "encode 只补一个换行（JSON 本身无换行）")
    tb.expect(LongCaptureHelperWire.decode(line: Data()) == nil, "空行解码 → nil")
    tb.expect(LongCaptureHelperWire.decode(line: Data("not json".utf8)) == nil, "坏 JSON 解码 → nil")
    tb.expect(LongCaptureHelperWire.decode(line: Data("{}".utf8)) == LongCaptureHelperMessage(), "{} 解码成全空消息")
    tb.expect(LongCaptureHelperWire.decode(line: Data(#"{"command":"bogus"}"#.utf8)) == nil, "未知 command → 解码失败")
    tb.expect(LongCaptureHelperWire.decode(line: Data(#"{"event":"canvas","direction":"sideways"}"#.utf8)) == nil,
              "未知 direction → 解码失败")
    let withUnknownKey = LongCaptureHelperWire.decode(line: Data(#"{"command":"stop","futureField":123}"#.utf8))
    tb.expectEqual(withUnknownKey, stop, "未知字段被忽略，已知字段照常解出")
    let badConfig = LongCaptureHelperWire.decode(line: Data(#"{"command":"start","config":"oops"}"#.utf8))
    tb.expect(badConfig == nil, "config 类型不对 → 整条消息解码失败（不 trap）")

    // MARK: 5) 行缓冲（按字节流切行）

    var buffer = LongCaptureHelperLineBuffer()
    let twoLines = LongCaptureHelperWire.encode(hint) + LongCaptureHelperWire.encode(stop)
    buffer.append(twoLines)
    tb.expectEqual(buffer.nextMessage(), hint, "一次喂两行：先吐第一条")
    tb.expectEqual(buffer.nextMessage(), stop, "再吐第二条")
    tb.expect(buffer.nextMessage() == nil, "取完 → nil")

    // 一条消息拆成 3 段喂
    var splitBuffer = LongCaptureHelperLineBuffer()
    let splitData = LongCaptureHelperWire.encode(canvas)
    let cut1 = splitData.prefix(5)
    let cut2 = splitData[5..<(splitData.count / 2)]
    let cut3 = splitData[(splitData.count / 2)...]
    splitBuffer.append(Data(cut1))
    tb.expect(splitBuffer.nextMessage() == nil, "半行（无换行）→ nil")
    splitBuffer.append(Data(cut2))
    tb.expect(splitBuffer.nextMessage() == nil, "还是没到换行 → nil")
    splitBuffer.append(Data(cut3))
    tb.expectEqual(splitBuffer.nextMessage(), canvas, "凑齐换行后才吐完整消息")

    // 一行坏数据后面跟着正常消息：坏行丢掉，不吞掉下一条
    var mixedBuffer = LongCaptureHelperLineBuffer()
    mixedBuffer.append(Data("{broken\n".utf8) + LongCaptureHelperWire.encode(export))
    tb.expectEqual(mixedBuffer.nextMessage(), export, "坏行被跳过，下一条正常消息照常解出")

    // 空行跳过
    var blankBuffer = LongCaptureHelperLineBuffer()
    blankBuffer.append(Data("\n\n\n".utf8) + LongCaptureHelperWire.encode(resume))
    tb.expectEqual(blankBuffer.nextMessage(), resume, "空行跳过，下一条照常解出")

    // 逐字节喂：只在最后一个字节（换行）到达时才吐消息
    var byteBuffer = LongCaptureHelperLineBuffer()
    let byteData = Array(LongCaptureHelperWire.encode(fatal))
    var yieldedBeforeNewline = false
    for (index, byte) in byteData.enumerated() {
        byteBuffer.append(Data([byte]))
        let message = byteBuffer.nextMessage()
        if index < byteData.count - 1, message != nil { yieldedBeforeNewline = true }
        if index == byteData.count - 1 {
            tb.expectEqual(message, fatal, "逐字节喂到换行 → 解出完整消息")
        }
    }
    tb.expect(!yieldedBeforeNewline, "换行之前的任何字节都不提前吐消息")

    // MARK: 6) 矩形数组换算

    tb.expectEqual(LongCaptureHelperMessage.rect(from: [1, 2, 300, 400]), CGRect(x: 1, y: 2, width: 300, height: 400),
                   "rect(from:) 正常 4 个数")
    tb.expect(LongCaptureHelperMessage.rect(from: [1, 2, 3]) == nil, "rect(from:) 个数不够 → nil")
    tb.expect(LongCaptureHelperMessage.rect(from: [1, 2, 3, 4, 5]) == nil, "rect(from:) 个数多了 → nil")
    tb.expect(LongCaptureHelperMessage.rect(from: [1, .nan, 3, 4]) == nil, "rect(from:) 含 NaN → nil")
    tb.expect(LongCaptureHelperMessage.rect(from: [1, 2, .infinity, 4]) == nil, "rect(from:) 含无穷 → nil")
    tb.expect(LongCaptureHelperMessage.rect(from: nil) == nil, "rect(from:) nil → nil")
    let rect = CGRect(x: -10.5, y: 3, width: 200, height: 100.25)
    tb.expectEqual(LongCaptureHelperMessage.rect(from: LongCaptureHelperMessage.array(from: rect)), rect,
                   "CGRect → array → CGRect 往返一致")
    tb.expectEqual(LongCaptureHelperMessage.array(from: rect), [-10.5, 3, 200, 100.25], "array(from:) 字段顺序 x/y/w/h")

    // MARK: 7) StitchConfig 走线（缺字段 / 非法值回退默认）

    let defaultConfig = StitchConfig()
    let configEncoder = JSONEncoder()
    let configDecoder = JSONDecoder()

    tb.expectEqual(try? configDecoder.decode(StitchConfig.self, from: configEncoder.encode(defaultConfig)),
                   defaultConfig, "默认 StitchConfig 编码 → 解码不变")
    let customConfig = StitchConfig(sampleStep: 3, probeLines: 20, maxMeanDiff: 7.5, lineTolerance: 15,
                                    badLineRatioLimit: 0.03, minOverlap: 12, maxLength: 12345,
                                    fixedBandLines: 50, trailingFixedBandLines: 30, maxCrossAxisShiftPx: 2)
    tb.expectEqual(try? configDecoder.decode(StitchConfig.self, from: configEncoder.encode(customConfig)),
                   customConfig, "自定义 StitchConfig 全字段往返一致")

    tb.expectEqual(try? configDecoder.decode(StitchConfig.self, from: Data("{}".utf8)), defaultConfig,
                   "空对象 → 全默认")
    let partial = #"{"maxLength": 5000, "fixedBandLines": 12}"#
    let decodedPartial = try? configDecoder.decode(StitchConfig.self, from: Data(partial.utf8))
    tb.expectEqual(decodedPartial?.maxLength, 5000, "只给 maxLength → 采用给的值")
    tb.expectEqual(decodedPartial?.fixedBandLines, 12, "只给 fixedBandLines → 采用给的值")
    tb.expectEqual(decodedPartial?.sampleStep, defaultConfig.sampleStep, "没给的 sampleStep 回退默认")
    tb.expectEqual(decodedPartial?.trailingFixedBandLines, defaultConfig.trailingFixedBandLines,
                   "没给的 trailingFixedBandLines 回退默认")

    let invalid = #"{"sampleStep": 0, "probeLines": -3, "maxMeanDiff": -5, "lineTolerance": 10, "maxLength": 0, "minOverlap": -1, "fixedBandLines": 8}"#
    let decodedInvalid = try? configDecoder.decode(StitchConfig.self, from: Data(invalid.utf8))
    tb.expectEqual(decodedInvalid?.sampleStep, defaultConfig.sampleStep, "sampleStep=0 → 回退默认")
    tb.expectEqual(decodedInvalid?.probeLines, defaultConfig.probeLines, "probeLines 负数 → 回退默认")
    tb.expectEqual(decodedInvalid?.maxMeanDiff, defaultConfig.maxMeanDiff, "maxMeanDiff 负数 → 回退默认")
    tb.expectEqual(decodedInvalid?.maxLength, defaultConfig.maxLength, "maxLength=0 → 回退默认")
    tb.expectEqual(decodedInvalid?.minOverlap, defaultConfig.minOverlap, "minOverlap 负数 → 回退默认")
    tb.expectEqual(decodedInvalid?.lineTolerance, 10, "合法字段照常保留（lineTolerance = 10）")
    tb.expectEqual(decodedInvalid?.fixedBandLines, 8, "合法字段照常保留（fixedBandLines = 8）")

    let typeMismatch = #"{"sampleStep": "fast", "maxLength": 9000}"#
    let decodedMismatch = try? configDecoder.decode(StitchConfig.self, from: Data(typeMismatch.utf8))
    tb.expectEqual(decodedMismatch?.sampleStep, defaultConfig.sampleStep, "字段类型不对 → 该项回退默认")
    tb.expectEqual(decodedMismatch?.maxLength, 9000, "其它合法字段照常保留")

    // MARK: 8) 导出请求表（主进程侧纯状态机）

    var table = LongCaptureHelperExportTable()
    tb.expectEqual(table.nextID, 1, "请求号从 1 开始")
    tb.expect(table.isEmpty, "初始没有挂起请求")
    tb.expect(table.failAll().isEmpty, "空表 failAll → 空数组")
    let id1 = table.makeRequest()
    let id2 = table.makeRequest()
    tb.expectEqual(id1, 1, "第一次请求号 1")
    tb.expectEqual(id2, 2, "第二次请求号 2")
    tb.expectEqual(table.pendingCount, 2, "两个请求都挂起")
    tb.expect(!table.isEmpty, "有挂起请求 → 非空")
    tb.expect(table.resolve(id1), "回包命中挂起请求 1 → true")
    tb.expect(!table.resolve(id1), "同一请求重复回包 → false（不重复唤醒）")
    tb.expect(!table.resolve(999), "不存在的请求号 → false")
    tb.expectEqual(table.pendingCount, 1, "解析后只剩一个挂起请求")
    tb.expectEqual(table.failAll(), [id2], "helper 退出：failAll 返回全部挂起请求并清空")
    tb.expect(table.isEmpty, "failAll 后表清空")
    tb.expect(table.failAll().isEmpty, "再 failAll 为空（幂等）")
    let id3 = table.makeRequest()
    tb.expectEqual(id3, 3, "清空后请求号继续递增（不复用旧号）")
    tb.expectEqual(table.failAll(), [id3], "新请求也能被 failAll 收走")

    // MARK: 9) 主进程生命周期判定（正常收尾 vs helper 意外退出）

    var lifecycle = LongCaptureHelperLifecycle()
    tb.expect(!lifecycle.isFinished, "初始未收尾")
    tb.expect(lifecycle.helperDidExit(), "运行中 helper 退出 → 需要按意外退出报错")
    tb.expect(!lifecycle.helperDidExit(), "意外退出只报一次（重复退出事件不再报）")
    tb.expect(!lifecycle.isFinished, "意外退出判定不替调用方打「已收尾」标记（由调用方走 finish）")

    var finishedLifecycle = LongCaptureHelperLifecycle()
    finishedLifecycle.markFinished()
    finishedLifecycle.markFinished()
    tb.expect(finishedLifecycle.isFinished, "markFinished 幂等")
    tb.expect(!finishedLifecycle.helperDidExit(), "正常收尾后 helper 退出（EOF / kill 清理）不报错")

    var exitThenFinish = LongCaptureHelperLifecycle()
    tb.expect(exitThenFinish.helperDidExit(), "先收到意外退出 → 报一次")
    exitThenFinish.markFinished()
    tb.expect(!exitThenFinish.helperDidExit(), "收尾后再来的退出事件不报错")

    // MARK: - 结果

    if tb.failures == 0 {
        print("✅ 长截图 helper 协议（LongCaptureHelper）\(tb.checks) 项断言全部通过")
    } else {
        print("❌ 长截图 helper 协议（LongCaptureHelper）\(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}

/// 去掉 wire 编码末尾的换行（`decode(line:)` 收的是不含换行的单行数据）
private func stripNewline(_ data: Data) -> Data {
    data.last == 0x0A ? data.dropLast() : data
}
