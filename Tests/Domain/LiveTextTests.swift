import Cocoa
import CoreGraphics
import Foundation
import ImageIO

private let tb = TestBed("LiveTextTests.swift")

// 截图选字（短命 --livetext-helper 子进程）单测：
// 协议 / 请求文件与校验 / 图像加载 / 事件线协议 / 会话状态机 / 面板几何 / 右键菜单筛选 / 客户端生命周期

private func ltMakeImage(width: Int, height: Int) -> CGImage {
    let ctx = CGContext(
        data: nil, width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    )!
    for y in 0..<height {
        for x in 0..<width {
            ctx.setFillColor(CGColor(red: CGFloat(x) / CGFloat(max(width, 1)),
                                     green: CGFloat(y) / CGFloat(max(height, 1)),
                                     blue: 0.25, alpha: 1))
            ctx.fill(CGRect(x: x, y: y, width: 1, height: 1))
        }
    }
    return ctx.makeImage()!
}

/// 把图按 1:1 画进 RGBA（premultipliedLast + big endian）位图上下文再取字节
private func ltRenderBytes(_ image: CGImage) -> [UInt8] {
    let width = image.width, height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let ctx = CGContext(
        data: &bytes, width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    )!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return bytes
}

private func ltPumpMain(seconds: TimeInterval, until condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    return condition()
}

func runLiveTextTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: 1) 入口约定：flag / env / shouldRun
    // ============================================================
    tb.expectEqual(LiveTextHelperProtocol.flag, "--livetext-helper", "隐藏参数名")
    tb.expectEqual(LiveTextHelperProtocol.envKey, "TSHOT_LIVETEXT_HELPER", "环境标记名")
    tb.expect(LiveTextHelperProtocol.shouldRun(arguments: ["tShot", "--livetext-helper", "/tmp/r.json"],
                                               environment: ["TSHOT_LIVETEXT_HELPER": "1"]),
              "参数 + 环境标记都有 → 作为 helper 启动")
    tb.expect(!LiveTextHelperProtocol.shouldRun(arguments: ["tShot", "--livetext-helper"],
                                                environment: [:]),
              "缺环境标记 → 不启动（防手动从命令行误触）")
    tb.expect(!LiveTextHelperProtocol.shouldRun(arguments: ["tShot"],
                                                environment: ["TSHOT_LIVETEXT_HELPER": "1"]),
              "缺参数 → 不启动")
    tb.expect(!LiveTextHelperProtocol.shouldRun(arguments: ["tShot", "--livetext-helper"],
                                                environment: ["TSHOT_LIVETEXT_HELPER": "0"]),
              "环境标记不是 1 → 不启动")

    // isTrustedParent：同一文件（路径不同 / 符号链接解析到同 inode）→ true；不同文件 / nil → false
    tb.expect(LiveTextHelperProtocol.isTrustedParent(parentPath: "/bin/sh", ownPath: "/bin/sh"),
              "同一可执行文件 → 受信父进程")
    tb.expect(LiveTextHelperProtocol.isTrustedParent(parentPath: "/bin/../bin/sh", ownPath: "/bin/sh"),
              "等价路径经 stat 同 inode → 受信")
    tb.expect(!LiveTextHelperProtocol.isTrustedParent(parentPath: "/bin/sh", ownPath: "/usr/bin/true"),
              "不同可执行文件 → 不受信")
    tb.expect(!LiveTextHelperProtocol.isTrustedParent(parentPath: nil, ownPath: "/bin/sh"),
              "父进程路径缺失 → 不受信")
    tb.expect(!LiveTextHelperProtocol.isTrustedParent(parentPath: "", ownPath: "/bin/sh"),
              "父进程路径为空 → 不受信")
    tb.expect(LiveTextHelperProtocol.isTrustedParent(parentPath: "/nonexistent/x", ownPath: "/nonexistent/x"),
              "stat 失败时退回标准化路径比较（相同 → 受信）")

    // ============================================================
    // MARK: 2) 请求模型：编解码 / 矩形解析 / 原始 RGBA 布局校验
    // ============================================================
    let screenRect = CGRect(x: 120.5, y: 340, width: 420, height: 210)
    let screenFrame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    let rawRequest = LiveTextHelperRequest.makeRaw(inputPath: "/tmp/x/input.rgba", imageWidth: 840,
                                                   imageHeight: 420, bytesPerRow: 840 * 4,
                                                   screenRect: screenRect, screenFrame: screenFrame)
    tb.expectEqual(rawRequest.screenRectValue, screenRect, "screenRect 数组往返")
    tb.expectEqual(rawRequest.screenFrameValue, screenFrame, "screenFrame 数组往返")
    tb.expectEqual(rawRequest.validatedRawByteCount, 840 * 420 * 4, "原始 RGBA 总字节数")
    guard let encoded = try? JSONEncoder().encode(rawRequest),
          let decoded = try? JSONDecoder().decode(LiveTextHelperRequest.self, from: encoded) else {
        tb.expect(false, "请求 JSON 编解码应成功")
        return tb.failures
    }
    tb.expectEqual(decoded, rawRequest, "请求 JSON 往返一致")

    tb.expectEqual(LiveTextHelperRequest.rect(from: [1, 2, 3, 4]), CGRect(x: 1, y: 2, width: 3, height: 4),
                   "合法矩形")
    tb.expect(LiveTextHelperRequest.rect(from: [1, 2, 3]) == nil, "个数不对 → nil")
    tb.expect(LiveTextHelperRequest.rect(from: [1, 2, 0, 4]) == nil, "宽为 0 → nil")
    tb.expect(LiveTextHelperRequest.rect(from: [1, 2, 3, -4]) == nil, "高为负 → nil")
    tb.expect(LiveTextHelperRequest.rect(from: [.nan, 2, 3, 4]) == nil, "NaN → nil")
    tb.expect(LiveTextHelperRequest.rect(from: [.infinity, 2, 3, 4]) == nil, "无穷 → nil")

    tb.expectEqual(LiveTextHelperRequest.validatedRawLayout(width: 4, height: 3, rowBytes: 16)?.byteCount, 48,
                   "合法 RGBA 布局")
    tb.expect(LiveTextHelperRequest.validatedRawLayout(width: 0, height: 3, rowBytes: 16) == nil, "宽 0 → nil")
    tb.expect(LiveTextHelperRequest.validatedRawLayout(width: 4, height: 3, rowBytes: 15) == nil,
              "行字节数小于宽×4 → nil")
    tb.expect(LiveTextHelperRequest.validatedRawLayout(width: 40_000, height: 3, rowBytes: 160_000) == nil,
              "超最大尺寸 → nil")
    tb.expect(LiveTextHelperRequest.validatedRawLayout(width: Int.max, height: 2, rowBytes: Int.max) == nil,
              "乘法溢出 → nil")
    var pngRequest = rawRequest
    pngRequest.inputFormat = "png"
    tb.expect(pngRequest.validatedRawByteCount == nil, "png 请求不走原始布局校验")

    // ============================================================
    // MARK: 3) 请求文件：私有目录 / 0600 文件 / 校验 / 原始像素往返
    // ============================================================
    let dir: URL
    do {
        dir = try LiveTextRequestFiles.makePrivateWorkDirectory()
    } catch {
        tb.expect(false, "建私有工作目录应成功: \(error)")
        return tb.failures
    }
    defer { try? FileManager.default.removeItem(at: dir) }

    // 目录权限 0700
    do {
        let attrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        tb.expectEqual(perms, 0o700, "工作目录权限 0700")
    } catch {
        tb.expect(false, "读目录属性失败: \(error)")
    }

    // 原始 RGBA 请求写出 → 校验读回 → 加载图逐字节一致
    let sourceImage = ltMakeImage(width: 6, height: 4)
    let requestPath: URL
    do {
        requestPath = try LiveTextRequestFiles.writeRequest(image: sourceImage,
                                                           screenRect: screenRect,
                                                           screenFrame: screenFrame,
                                                           into: dir)
    } catch {
        tb.expect(false, "写请求应成功: \(error)")
        return tb.failures
    }
    do {
        let loaded = try LiveTextRequestFiles.openValidatedRequest(atPath: requestPath.path)
        tb.expectEqual(loaded.request.inputFormat, "rgba", "写请求优先走原始 RGBA")
        tb.expectEqual(loaded.request.imageWidth, 6, "请求记录图宽")
        tb.expectEqual(loaded.request.imageHeight, 4, "请求记录图高")
        tb.expectEqual(loaded.request.screenRectValue, screenRect, "请求记录选区屏幕矩形")
        tb.expectEqual(loaded.request.screenFrameValue, screenFrame, "请求记录屏幕 frame")
        let requestAttrs = try FileManager.default.attributesOfItem(atPath: requestPath.path)
        tb.expectEqual((requestAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0, 0o600,
                       "请求文件权限 0600")
        guard let image = loaded.loadImage() else {
            tb.expect(false, "loadImage 应成功")
            return tb.failures
        }
        tb.expectEqual(image.width, 6, "加载回来的图宽")
        tb.expectEqual(image.height, 4, "加载回来的图高")
        tb.expect(ltRenderBytes(image) == ltRenderBytes(sourceImage), "原始 RGBA 像素逐字节往返一致")
    } catch {
        tb.expect(false, "校验应通过: \(error)")
    }

    // PNG 回退路径：手写 input.png + 请求 JSON → 校验并加载
    do {
        let pngDir = try LiveTextRequestFiles.makePrivateWorkDirectory()
        defer { try? FileManager.default.removeItem(at: pngDir) }
        let pngData = NSMutableData()
        if let destination = CGImageDestinationCreateWithData(pngData, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, sourceImage, nil)
            _ = CGImageDestinationFinalize(destination)
        }
        let pngURL = pngDir.appendingPathComponent("input.png")
        try LiveTextRequestFiles.writePrivateFile(pngData as Data, to: pngURL)
        let pngReq = LiveTextHelperRequest.makePNG(inputPath: pngURL.path, imageWidth: 6, imageHeight: 4,
                                                   screenRect: screenRect, screenFrame: screenFrame)
        let reqURL = pngDir.appendingPathComponent(LiveTextHelperProtocol.requestFileName)
        try LiveTextRequestFiles.writePrivateFile(try JSONEncoder().encode(pngReq), to: reqURL)
        let validated = try LiveTextRequestFiles.openValidatedRequest(atPath: reqURL.path)
        tb.expectEqual(validated.request.inputFormat, "png", "PNG 请求读回")
        let image = validated.loadImage()
        tb.expectEqual(image?.width, 6, "PNG 加载图宽")
        tb.expectEqual(image?.height, 4, "PNG 加载图高")
    } catch {
        tb.expect(false, "PNG 回退路径应通过: \(error)")
    }

    // B2：建私有工作目录 + 写请求（createWorkDirectoryAndWriteRequest）——
    // 写请求失败时删掉刚建好的目录（不把含 input.rgba / 半截 request.json 的工作目录留在 tmp）
    do {
        var madeDir: URL?
        var writeCalled = false
        do {
            _ = try LiveTextRequestFiles.createWorkDirectoryAndWriteRequest(
                image: sourceImage, screenRect: screenRect, screenFrame: screenFrame,
                makeDirectory: {
                    let d = FileManager.default.temporaryDirectory
                        .appendingPathComponent("tshot-livetext-\(UUID().uuidString)", isDirectory: true)
                    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
                    madeDir = d
                    return d
                },
                write: { _, _, _, _ in
                    writeCalled = true
                    throw LiveTextRequestFiles.Failure.invalidFile
                })
            tb.expect(false, "写请求失败时 createWorkDirectoryAndWriteRequest 应抛错")
        } catch {
            tb.expect(true, "")
        }
        tb.expect(writeCalled, "注入的 write 被调用")
        if let madeDir {
            tb.expect(!FileManager.default.fileExists(atPath: madeDir.path),
                      "写请求失败后刚建的私有工作目录被删掉")
        } else {
            tb.expect(false, "注入的 makeDirectory 应被执行")
        }

        // makeDirectory 抛错：不进入 write，错误原样抛出
        var noWriteCalled = false
        do {
            _ = try LiveTextRequestFiles.createWorkDirectoryAndWriteRequest(
                image: sourceImage, screenRect: screenRect, screenFrame: screenFrame,
                makeDirectory: { throw LiveTextRequestFiles.Failure.permissions },
                write: { _, _, _, _ in
                    noWriteCalled = true
                    return URL(fileURLWithPath: "/tmp/never-written")
                })
            tb.expect(false, "makeDirectory 抛错时应抛错")
        } catch LiveTextRequestFiles.Failure.permissions {
            tb.expect(true, "")
        } catch {
            tb.expect(false, "应原样抛出 permissions，实际 \(error)")
        }
        tb.expect(!noWriteCalled, "makeDirectory 失败时不调用写请求")

        // 成功：保留目录并返回请求路径
        let okDir = try LiveTextRequestFiles.makePrivateWorkDirectory()
        defer { try? FileManager.default.removeItem(at: okDir) }
        let prepared = try LiveTextRequestFiles.createWorkDirectoryAndWriteRequest(
            image: sourceImage, screenRect: screenRect, screenFrame: screenFrame,
            makeDirectory: { okDir },
            write: { _, _, _, dir in
                let url = dir.appendingPathComponent(LiveTextHelperProtocol.requestFileName)
                try LiveTextRequestFiles.writePrivateFile(Data("{}".utf8), to: url)
                return url
            })
        tb.expectEqual(prepared.workDir.path, okDir.path, "成功时返回同一工作目录")
        tb.expect(FileManager.default.fileExists(atPath: prepared.requestURL.path), "成功时请求文件保留在目录里")
    } catch {
        tb.expect(false, "createWorkDirectoryAndWriteRequest 测试不应抛错: \(error)")
    }

    // 校验—使用 TOCTOU：校验通过后把 input.rgba 路径换成符号链接 / 别的文件，loadImage 仍读校验时打开的同一个 fd
    do {
        let raceDir = try LiveTextRequestFiles.makePrivateWorkDirectory()
        defer { try? FileManager.default.removeItem(at: raceDir) }
        let original = ltMakeImage(width: 4, height: 2)
        let reqPath = try LiveTextRequestFiles.writeRequest(image: original, screenRect: screenRect,
                                                            screenFrame: screenFrame, into: raceDir)
        let validated = try LiveTextRequestFiles.openValidatedRequest(atPath: reqPath.path)
        let inputPath = raceDir.appendingPathComponent("input.rgba")
        let evilPath = raceDir.appendingPathComponent("evil.rgba")
        try LiveTextRequestFiles.writePrivateFile(Data(count: 4 * 2 * 4), to: evilPath)
        try FileManager.default.removeItem(at: inputPath)
        try FileManager.default.createSymbolicLink(at: inputPath, withDestinationURL: evilPath)
        guard let loadedImage = validated.loadImage() else {
            tb.expect(false, "替换路径后 loadImage 仍应成功（读同一 fd）")
            return tb.failures
        }
        tb.expect(ltRenderBytes(loadedImage) == ltRenderBytes(original),
                  "校验后路径被换成符号链接：仍读校验时打开的 fd，不是符号链接目标")
        tb.expect(ltRenderBytes(loadedImage) != [UInt8](repeating: 0, count: 4 * 2 * 4),
                  "（对照）替换目标是全 0 文件：读到的不是符号链接目标")
        // 再按路径重新校验应被拒（O_NOFOLLOW 打开 input 失败）
        do {
            _ = try LiveTextRequestFiles.openValidatedRequest(atPath: reqPath.path)
            tb.expect(false, "校验后被换成符号链接的输入应被 O_NOFOLLOW 拒绝")
        } catch { tb.expect(true, "") }
    } catch {
        tb.expect(false, "TOCTOU 用例准备不应抛错: \(error)")
    }

    // 校验拒绝：目录权限放宽 / 请求文件权限放宽 / 输入不在同目录 / 非法布局 / 缺 screenRect
    do {
        let looseDir = try LiveTextRequestFiles.makePrivateWorkDirectory()
        defer { try? FileManager.default.removeItem(at: looseDir) }
        _ = try LiveTextRequestFiles.writeRequest(image: sourceImage, screenRect: screenRect,
                                                 screenFrame: screenFrame, into: looseDir)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: looseDir.path)
        do {
            _ = try LiveTextRequestFiles.openValidatedRequest(
                atPath: looseDir.appendingPathComponent(LiveTextHelperProtocol.requestFileName).path)
            tb.expect(false, "目录权限 0755 应被拒绝")
        } catch { tb.expect(true, "") }

        let strictDir = try LiveTextRequestFiles.makePrivateWorkDirectory()
        defer { try? FileManager.default.removeItem(at: strictDir) }
        let reqURL = try LiveTextRequestFiles.writeRequest(image: sourceImage, screenRect: screenRect,
                                                          screenFrame: screenFrame, into: strictDir)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: reqURL.path)
        do {
            _ = try LiveTextRequestFiles.openValidatedRequest(atPath: reqURL.path)
            tb.expect(false, "请求文件权限 0644 应被拒绝")
        } catch { tb.expect(true, "") }

        let otherDir = try LiveTextRequestFiles.makePrivateWorkDirectory()
        defer { try? FileManager.default.removeItem(at: otherDir) }
        let otherInput = otherDir.appendingPathComponent("input.rgba")
        try LiveTextRequestFiles.writePrivateFile(Data(count: 6 * 4 * 4), to: otherInput)
        var sneaky = LiveTextHelperRequest.makeRaw(inputPath: otherInput.path, imageWidth: 6,
                                                   imageHeight: 4, bytesPerRow: 24,
                                                   screenRect: screenRect, screenFrame: screenFrame)
        let sneakyDir = try LiveTextRequestFiles.makePrivateWorkDirectory()
        defer { try? FileManager.default.removeItem(at: sneakyDir) }
        let sneakyURL = sneakyDir.appendingPathComponent(LiveTextHelperProtocol.requestFileName)
        try LiveTextRequestFiles.writePrivateFile(try JSONEncoder().encode(sneaky), to: sneakyURL)
        do {
            _ = try LiveTextRequestFiles.openValidatedRequest(atPath: sneakyURL.path)
            tb.expect(false, "输入文件不在同一工作目录应被拒绝")
        } catch { tb.expect(true, "") }

        // 非法布局（行字节数不足）→ invalidRequest
        sneaky.inputPath = sneakyDir.appendingPathComponent("input.rgba").path
        sneaky.bytesPerRow = 4
        try LiveTextRequestFiles.writePrivateFile(Data(count: 6 * 4 * 4),
                                                  to: URL(fileURLWithPath: sneaky.inputPath))
        let badURL = sneakyDir.appendingPathComponent("bad.json")
        try LiveTextRequestFiles.writePrivateFile(try JSONEncoder().encode(sneaky), to: badURL)
        do {
            _ = try LiveTextRequestFiles.openValidatedRequest(atPath: badURL.path)
            tb.expect(false, "行字节数不足的 RGBA 请求应被拒绝")
        } catch { tb.expect(true, "") }

        // 缺 screenRect / 非法矩形
        var badRect = LiveTextHelperRequest.makeRaw(inputPath: sneaky.inputPath, imageWidth: 6, imageHeight: 4,
                                                    bytesPerRow: 24, screenRect: screenRect, screenFrame: screenFrame)
        badRect.screenRect = [0, 0, 0, 0]
        let badRectURL = sneakyDir.appendingPathComponent("badrect.json")
        try LiveTextRequestFiles.writePrivateFile(try JSONEncoder().encode(badRect), to: badRectURL)
        do {
            _ = try LiveTextRequestFiles.openValidatedRequest(atPath: badRectURL.path)
            tb.expect(false, "宽高为 0 的 screenRect 应被拒绝")
        } catch { tb.expect(true, "") }

        // 相对路径请求 → 拒绝
        do {
            _ = try LiveTextRequestFiles.openValidatedRequest(atPath: "relative/request.json")
            tb.expect(false, "相对路径应被拒绝")
        } catch { tb.expect(true, "") }
    } catch {
        tb.expect(false, "准备校验用例时不应抛错: \(error)")
    }

    // ============================================================
    // MARK: 4) 事件线协议（JSON Lines）与增量切行
    // ============================================================
    let events: [LiveTextHelperEvent] = [.analyzing(), .ready(), .copied(),
                                         .failed("识别失败"), .closed("escape")]
    var streamData = Data()
    for event in events {
        let line = LiveTextHelperWire.encode(event)
        tb.expect(line.last == 0x0A, "事件行以换行结尾")
        streamData.append(line)
    }
    // 任意切分（每次 3 字节）也能按序解出全部事件
    var buffer = LiveTextHelperLineBuffer()
    var decodedEvents: [LiveTextHelperEvent] = []
    var offset = 0
    while offset < streamData.count {
        let end = min(offset + 3, streamData.count)
        buffer.append(streamData.subdata(in: offset..<end))
        while let event = buffer.nextEvent() { decodedEvents.append(event) }
        offset = end
    }
    tb.expectEqual(decodedEvents, events, "任意切分下事件按顺序解出")
    tb.expectEqual(LiveTextHelperWire.decode(line: Data("not json".utf8)), nil, "坏行解码 → nil")
    tb.expectEqual(LiveTextHelperWire.decode(line: Data()), nil, "空行解码 → nil")
    tb.expectEqual(LiveTextHelperWire.decode(line: Data("{\"event\":\"bogus\"}".utf8)), nil, "未知事件类型 → nil")

    // 坏行跳过，后续好行照常解出；flush 处理无换行结尾的残留
    var noisy = LiveTextHelperLineBuffer()
    noisy.append(Data("garbage\n".utf8))
    noisy.append(LiveTextHelperWire.encode(.ready()))
    tb.expectEqual(noisy.nextEvent(), .ready(), "坏行丢弃，后续好行照常解出")
    var trailing = LiveTextHelperLineBuffer()
    var noNewline = LiveTextHelperWire.encode(.closed("idleTimeout"))
    noNewline.removeLast()
    trailing.append(noNewline)
    tb.expectEqual(trailing.nextEvent(), nil, "没换行结尾 → 还没成行")
    tb.expectEqual(trailing.flush(), .closed("idleTimeout"), "EOF 时残留按最后一行解出")
    tb.expectEqual(trailing.flush(), nil, "flush 后缓冲清空")

    // ============================================================
    // MARK: 5) 会话状态机
    // ============================================================
    do {
        var state = LiveTextSessionState()
        tb.expectEqual(state.phase, .analyzing, "初始处于分析中")
        tb.expectEqual(state.hint, .analyzing, "分析中提示")
        tb.expect(state.isActive, "分析中也算活动")
        tb.expectEqual(state.copyRequested(), [.beep], "分析中按 ⌘C → 只响一声")
        tb.expectEqual(state.selectionChanged(hasSelection: true), [], "分析中选区变化不处理")
        tb.expectEqual(state.analysisFinished(hasText: true), [.updateHint(.ready)], "分析完成 → 提示可拖选")
        tb.expectEqual(state.hint, .ready, "提示切到可拖选")
        tb.expectEqual(state.analysisFinished(hasText: false), [], "重复分析完成被忽略")
        tb.expectEqual(state.selectionChanged(hasSelection: true), [.updateHint(.selected)], "选中 → 提示已选中")
        tb.expectEqual(state.selectionChanged(hasSelection: true), [], "选区状态没变不重复吐动作")
        tb.expectEqual(state.copyRequested(),
                       [.copySelectionToPasteboard, .updateHint(.copied), .scheduleAutoExit],
                       "选中时 ⌘C → 复制 + 已复制 + 0.3s 自动退")
        tb.expectEqual(state.phase, .copied, "进入已复制阶段")
        tb.expectEqual(state.hint, .copied, "提示已复制")
        tb.expect(!state.isActive, "复制后退场中不再接输入")
        tb.expectEqual(state.copyRequested(), [], "退场中再按 ⌘C 忽略")
        tb.expectEqual(state.selectionChanged(hasSelection: false), [], "退场中选区变化忽略")
        tb.expectEqual(state.autoExitFired(), [.exit(.copied)], "自动退出定时器到点 → 退出")
        tb.expectEqual(state.ended, .copied, "记录退出原因 copied")
        tb.expectEqual(state.escape(), [], "已结束后 Esc 忽略")
        tb.expectEqual(state.idleTimeoutFired(), [], "已结束后超时忽略")
    }
    do {
        var state = LiveTextSessionState()
        _ = state.analysisFinished(hasText: true)
        tb.expectEqual(state.copyRequested(), [.beep], "没选中文字按 ⌘C → 轻提示不退出")
        tb.expectEqual(state.phase, .ready, "轻提示后仍在可拖选阶段")
        tb.expectEqual(state.escape(), [.exit(.escape)], "Esc → 退出")
        tb.expectEqual(state.ended, .escape, "记录退出原因 escape")
        tb.expectEqual(state.analysisFinished(hasText: true), [], "退出后迟到的分析结果丢弃")
        tb.expectEqual(state.clickOutside(), [], "退出后点外忽略")
    }
    do {
        var state = LiveTextSessionState()
        tb.expectEqual(state.analysisFinished(hasText: false), [.updateHint(.noText)], "没识别到文字提示")
        tb.expectEqual(state.hint, .noText, "提示切到没识别到文字")
        tb.expectEqual(state.selectionChanged(hasSelection: true), [], "没文字时选区变化忽略")
        tb.expectEqual(state.copyRequested(), [.beep], "没文字时 ⌘C 只轻提示")
        tb.expectEqual(state.idleTimeoutFired(), [.exit(.idleTimeout)], "空闲超时退出")
        tb.expectEqual(state.ended, .idleTimeout, "记录退出原因 idleTimeout")
        tb.expectEqual(state.autoExitFired(), [], "非复制阶段自动退出定时器不生效")
    }
    do {
        var state = LiveTextSessionState()
        tb.expectEqual(state.analysisFailed("boom"), [.updateHint(.failed("boom"))], "分析失败 → 提示原因")
        tb.expectEqual(state.hint, .failed("boom"), "提示带失败原因")
        tb.expectEqual(state.analysisFinished(hasText: true), [], "失败后迟到的分析结果丢弃")
        tb.expectEqual(state.escape(), [.exit(.escape)], "失败后 Esc 仍可退出")
    }
    do {
        var state = LiveTextSessionState()
        _ = state.analysisFinished(hasText: true)
        tb.expectEqual(state.clickOutside(), [.exit(.clickOutside)], "点选区外退出")
        tb.expectEqual(state.ended, .clickOutside, "记录退出原因 clickOutside")
        tb.expectEqual(state.idleTimeoutFired(), [], "退出后超时忽略")
    }
    tb.expectEqual(LiveTextSessionState.idleTimeout, 30, "空闲超时 30 秒")
    tb.expectEqual(LiveTextSessionState.autoExitDelay, 0.3, "复制后 0.3 秒自动退出")

    // ============================================================
    // MARK: 6) 面板几何
    // ============================================================
    let selection = CGRect(x: 300, y: 300, width: 200, height: 150)
    let windowFrame = LiveTextPanelLayout.windowFrame(selectionScreen: selection)
    tb.expectRectEqual(windowFrame, CGRect(x: 297, y: 297, width: 206, height: 156),
                       "面板窗口 = 选区外扩边框 3")
    tb.expect(LiveTextPanelLayout.windowFrame(selectionScreen: CGRect(x: 0, y: 0, width: 0, height: 10)) == nil,
              "零宽选区 → nil")
    tb.expect(LiveTextPanelLayout.windowFrame(selectionScreen: CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10)) == nil,
              "NaN 选区 → nil")
    tb.expectRectEqual(LiveTextPanelLayout.imageFrame(windowSize: CGSize(width: 206, height: 156)),
                       CGRect(x: 3, y: 3, width: 200, height: 150), "图像区域 = 窗口内缩边框，正好是选区大小")
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let hint = LiveTextPanelLayout.hintFrame(selectionScreen: selection, screenFrame: screen,
                                             hintSize: CGSize(width: 220, height: 30))
    tb.expectRectEqual(hint, CGRect(x: 290, y: 462, width: 220, height: 30), "提示条贴选区上方居中")
    let topSelection = CGRect(x: 300, y: 700, width: 200, height: 90)
    let hintBelow = LiveTextPanelLayout.hintFrame(selectionScreen: topSelection, screenFrame: screen,
                                                  hintSize: CGSize(width: 220, height: 30))
    tb.expectRectEqual(hintBelow, CGRect(x: 290, y: 658, width: 220, height: 30), "上方放不下 → 翻到选区下方")
    let leftSelection = CGRect(x: 0, y: 300, width: 50, height: 50)
    let hintClamped = LiveTextPanelLayout.hintFrame(selectionScreen: leftSelection, screenFrame: screen,
                                                    hintSize: CGSize(width: 220, height: 30))
    tb.expectClose(hintClamped.minX, 8, "贴左边缘时提示条夹在屏幕内")

    // ============================================================
    // MARK: 7) 右键菜单筛选
    // ============================================================
    tb.expect(LiveTextMenuFilter.isCopyItem(title: "Copy Text"), "英文 Copy Text 是复制项")
    tb.expect(LiveTextMenuFilter.isCopyItem(title: "复制文字"), "中文 复制文字 是复制项")
    tb.expect(!LiveTextMenuFilter.isCopyItem(title: "Look Up “foo”"), "Look Up 不是复制项")
    tb.expect(LiveTextMenuFilter.isTextCopyItem(title: "Copy Text"), "Copy Text 是文字复制项")
    tb.expect(!LiveTextMenuFilter.isTextCopyItem(title: "Copy Image"), "Copy Image 不算文字复制项")
    tb.expect(!LiveTextMenuFilter.isTextCopyItem(title: "复制图像"), "复制图像不算文字复制项")
    tb.expect(LiveTextMenuFilter.isTextCopyItem(title: "复制文字"), "复制文字是文字复制项")
    tb.expectEqual(LiveTextMenuFilter.keptTitles(["Look Up “foo”", "Copy Text", "Share Text…", "Copy Image"]),
                   ["Copy Text", "Copy Image"], "只保留复制相关项且保持顺序")
    tb.expect(LiveTextMenuFilter.keptTitles(["Look Up", "Translate", "Share"]) == nil,
              "一个复制项都没有 → nil（保留系统原菜单）")

    // ============================================================
    // MARK: 8) 本地化：新文案 9 种语言齐全且占位符一致
    // ============================================================
    let newKeys: [(String, String)] = [
        ("选字（系统 Live Text）", "Select text (Live Text)"),
        ("在选区里直接拖选屏幕上的文字，⌘C 复制（用完即退，不占内存）",
         "Drag to select text in the selection and press ⌘C to copy (the helper exits right after)"),
        ("多窗口截图不支持选字", "Live Text isn't available for multi-window capture"),
        ("编辑历史截图时不支持选字", "Live Text isn't available while editing a saved screenshot"),
        ("拖选文字 · ⌘C 复制 · Esc 退出", "Drag to select text · ⌘C to copy · Esc to quit"),
        ("已选中 · ⌘C 复制 · Esc 退出", "Selected · ⌘C to copy · Esc to quit"),
        ("没有识别到文字 · Esc 退出", "No text found · Esc to quit"),
        ("识别失败：%@ · Esc 退出", "Recognition failed: %@ · Esc to quit"),
        ("当前系统不支持 Live Text", "Live Text isn't supported on this system"),
        ("识别失败", "Recognition failed"),
        ("选字启动失败：%@", "Could not start Live Text: %@"),
        ("选字启动失败：选字进程意外退出", "Could not start Live Text: the helper exited unexpectedly"),
        ("选字启动失败", "Could not start Live Text"),
    ]
    for (zh, en) in newKeys {
        let key = zh + "\u{1F}" + en
        for language in L10nCatalog.languages {
            let translated = L10nCatalog.translation(for: key, language: language) ?? ""
            tb.expect(!translated.isEmpty, "\(language) 有译文：\(zh)")
            tb.expectEqual(translated.components(separatedBy: "%@").count,
                           en.components(separatedBy: "%@").count,
                           "\(language) 占位符数量一致：\(zh)")
        }
    }

    // 快捷键命令与标题（中 / 英）
    tb.expect(SelectionShortcuts.actionCommands.contains(.liveText), "选字进入操作命令表（设置页 / 速查自动包含）")
    tb.expectEqual(SelectionShortcuts.Command.liveText.persistenceKey, "liveText", "选字持久化键")
    tb.expectEqual(SelectionShortcuts.Command(persistenceKey: "liveText"), .liveText, "选字持久化键可还原命令")
    let oldLang = L10n.language
    L10n.language = .simplifiedChinese
    tb.expectEqual(SelectionShortcuts.title(for: .liveText), "选字（系统 Live Text）", "中文：选字标题")
    tb.expectEqual(SelectionShortcuts.displayString(for: .liveText), "L", "默认快捷键 L")
    tb.expectEqual(SelectionToolbarTooltip.label(for: .liveText), "选字（系统 Live Text） (L)", "中文：选字按钮无障碍标签")
    tb.expectContains(SelectionToolbarTooltip.tip(for: .liveText), "拖选屏幕上的文字", "中文：选字悬停说明")
    L10n.language = .english
    tb.expectEqual(SelectionShortcuts.title(for: .liveText), "Select text (Live Text)", "英文：选字标题")
    tb.expectContains(SelectionToolbarTooltip.tip(for: .liveText), "⌘C", "英文：选字悬停说明")
    L10n.language = oldLang

    // ============================================================
    // MARK: 9) 客户端生命周期（假 helper）：事件按序送达 + stdin EOF 退出 + onExit 只一次
    // ============================================================
    do {
        let script = """
        printf '%s\\n' '{"event":"analyzing"}'
        printf '%s\\n' '{"event":"ready"}'
        exec /bin/cat > /dev/null
        """
        var got: [LiveTextHelperEvent] = []
        var exitCount = 0
        let client = LiveTextHelperClient(executableURL: URL(fileURLWithPath: "/bin/sh"),
                                          arguments: ["-c", script, "sh"], environment: [:])
        client.onEvent = { got.append($0) }
        client.onExit = { exitCount += 1 }
        client.run(requestPath: "/dev/null")
        let sawEvents = ltPumpMain(seconds: 5) { got.count == 2 }
        tb.expect(sawEvents, "假 helper 的事件按 JSON Lines 解出并送达主线程")
        tb.expectEqual(got, [.analyzing(), .ready()], "事件顺序与内容一致")
        tb.expectEqual(exitCount, 0, "helper 还在等 stdin（没退出）")
        // 关 stdin（EOF）→ helper 的 /bin/cat 读到 EOF 退出 → onExit 回调
        client.stop()
        let sawExit = ltPumpMain(seconds: 5) { exitCount == 1 }
        tb.expect(sawExit, "关闭 stdin（EOF）后 helper 退出并回调 onExit")
        tb.expectEqual(exitCount, 1, "onExit 只回调一次")
    }
    do {
        // 启动失败（可执行文件不存在）→ onExit 走同一条清理路径
        var exitCount = 0
        let client = LiveTextHelperClient(executableURL: URL(fileURLWithPath: "/nonexistent/livetext-helper"),
                                          arguments: [], environment: [:])
        client.onExit = { exitCount += 1 }
        client.run(requestPath: "/dev/null")
        let sawExit = ltPumpMain(seconds: 5) { exitCount == 1 }
        tb.expect(sawExit, "helper 启动失败也回调 onExit")
        tb.expect(client.exitStatus == nil, "启动失败没起过进程 → 退出码 nil")
        tb.expect(!client.wasStoppedByUs, "启动失败不是主进程 stop 的")
    }
    do {
        // 主进程主动 stop() 关 stdin（换选区 / 退出 App）→ helper 退出标 wasStoppedByUs、退出码 0
        var exitCount = 0
        var observedStopped = false
        var observedStatus: Int32?
        let client = LiveTextHelperClient(executableURL: URL(fileURLWithPath: "/bin/sh"),
                                          arguments: ["-c", "exec /bin/cat > /dev/null"], environment: [:])
        client.onExit = {
            exitCount += 1
            observedStopped = client.wasStoppedByUs
            observedStatus = client.exitStatus
        }
        client.run(requestPath: "/dev/null")
        _ = ltPumpMain(seconds: 0.3) { exitCount > 0 }
        tb.expectEqual(exitCount, 0, "helper 等 stdin 期间还没退出")
        client.stop()
        let sawExit = ltPumpMain(seconds: 5) { exitCount == 1 }
        tb.expect(sawExit, "主动 stop 后 helper 读到 EOF 退出")
        tb.expect(observedStopped, "主进程主动停的 → onExit 时 wasStoppedByUs 为 true")
        tb.expectEqual(observedStatus, 0, "EOF 正常退出 → 退出码 0")
        tb.expect(!client.exitedBySignal, "正常退出不是信号")
    }
    do {
        // 没吐任何事件就非 0 退出（启动失败 / 崩溃）→ 记录退出码，且不是主进程停的
        var exitCount = 0
        var observedStatus: Int32?
        let client = LiveTextHelperClient(executableURL: URL(fileURLWithPath: "/bin/sh"),
                                          arguments: ["-c", "exit 3"], environment: [:])
        client.onExit = {
            exitCount += 1
            observedStatus = client.exitStatus
        }
        client.run(requestPath: "/dev/null")
        let sawExit = ltPumpMain(seconds: 5) { exitCount == 1 }
        tb.expect(sawExit, "helper 自行退出回调 onExit")
        tb.expectEqual(observedStatus, 3, "自行退出保留退出码 3")
        tb.expect(!client.wasStoppedByUs, "不是主进程主动停的")
        // 纯决策：无事件 + 未主动停 + 期限内 → 报启动失败
        tb.expect(LiveTextLaunchFailurePolicy.shouldReport(sawAnyEvent: false, alreadyReported: false,
                                                          stoppedByUs: client.wasStoppedByUs,
                                                          withinLaunchDeadline: true),
                  "没吐事件就退出且不是我们停的 → 报启动失败")
        // 其余分支都不报
        tb.expect(!LiveTextLaunchFailurePolicy.shouldReport(sawAnyEvent: true, alreadyReported: false,
                                                           stoppedByUs: false, withinLaunchDeadline: true),
                  "已收到过事件后退出 → 不报")
        tb.expect(!LiveTextLaunchFailurePolicy.shouldReport(sawAnyEvent: false, alreadyReported: true,
                                                           stoppedByUs: false, withinLaunchDeadline: true),
                  "已经报过一次 → 不重复报")
        tb.expect(!LiveTextLaunchFailurePolicy.shouldReport(sawAnyEvent: false, alreadyReported: false,
                                                           stoppedByUs: true, withinLaunchDeadline: true),
                  "主进程主动停掉（EOF 正常退出）→ 不报")
        tb.expect(!LiveTextLaunchFailurePolicy.shouldReport(sawAnyEvent: false, alreadyReported: false,
                                                           stoppedByUs: false, withinLaunchDeadline: false),
                  "超过启动期限 → 不报")
        tb.expect(!LiveTextLaunchFailurePolicy.shouldReport(sawAnyEvent: true, alreadyReported: true,
                                                           stoppedByUs: true, withinLaunchDeadline: false),
                  "已运行 / 已报 / 主动停 / 超期全满足 → 不报")
    }

    if tb.failures == 0 {
        print("✅ 截图选字（LiveText helper） \(tb.checks) 项断言全部通过")
    }
    return tb.failures
}
