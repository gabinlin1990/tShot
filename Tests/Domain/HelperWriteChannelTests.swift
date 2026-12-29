import CoreGraphics
import Darwin
import Foundation

private let tb = TestBed("HelperWriteChannelTests.swift")

// helper 客户端 stdin 写通道（贴图 / 导出 / 录屏三个客户端共用）的纯逻辑单测：
// - `HelperWriteChannel`：写 / 关同队列串行（send 后立刻 close 不丢不崩）、关后 send 丢弃、close 幂等、
//   EPIPE 不崩、deinit 兜底关、并发写不交错；
// - `HelperStdinChannel`：接管 Pipe 写端（dup + 关 Pipe 原写端）的接线语义；
// - 三个客户端的「send 后立刻 close」断言：贴图 / 录屏客户端用假 helper（/bin/sh 脚本）端到端验证，
//   导出客户端在 `ExportHelperTests.swift` 里用假 helper 脚本验证。

func runHelperWriteChannelTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let stop = PinHelperMessage(command: .closeAll)
    let stopLine = PinHelperWire.encode(stop)

    // ============================================================
    // MARK: 1) HelperWriteChannel：写 / 关同队列串行
    // ============================================================

    // 1.1 原始崩溃时序：send(stop) 紧接着 close（同一个调用线程，不留间隔）→ stop 仍先写出，再关管道
    if let (rfd, wfd) = hwMakePipe() {
        let channel = HelperWriteChannel(fd: wfd)
        tb.expect(!channel.isClosed, "新建通道未关闭")
        channel.send(stopLine)
        channel.close()
        tb.expectEqual(hwReadToEOF(rfd), stopLine, "send(stop) 紧跟 close：stop 一定先写出（不丢）")
        tb.expect(channel.isClosed, "close 之后通道标记已关闭")
        Darwin.close(rfd)
    } else {
        tb.expect(false, "建管道失败（pipe(2)）")
    }

    // 1.2 关管道后对端立刻读到 EOF（helper 靠它自退）
    if let (rfd, wfd) = hwMakePipe() {
        let channel = HelperWriteChannel(fd: wfd)
        channel.close()
        tb.expect(channel.isClosed, "close 后已关闭")
        let data = hwReadToEOF(rfd)
        tb.expect(data.isEmpty, "没写过任何消息：关管道后读端直接 EOF")
        Darwin.close(rfd)
    } else {
        tb.expect(false, "建管道失败（pipe(2)）")
    }

    // 1.3 多条消息顺序写 + close：字节顺序与发送顺序一致，末尾不丢
    if let (rfd, wfd) = hwMakePipe() {
        let channel = HelperWriteChannel(fd: wfd)
        let msgs: [PinHelperMessage] = [
            PinHelperMessage(command: .clampToScreens),
            PinHelperMessage(command: .setClickThrough, id: 3, clickThrough: true),
            PinHelperMessage(command: .close, id: 7),
            stop
        ]
        for m in msgs { channel.send(PinHelperWire.encode(m)) }
        channel.close()
        let expected = msgs.reduce(into: Data()) { $0.append(PinHelperWire.encode($1)) }
        let got = hwReadToEOF(rfd)
        tb.expectEqual(got, expected, "多条消息 + close 按 FIFO 全部写出，顺序不变")
        Darwin.close(rfd)
    } else {
        tb.expect(false, "建管道失败（pipe(2)）")
    }

    // 1.4 close 之后再 send：直接丢弃，不写、不崩（等队列排空后再读，仍是 EOF）
    if let (rfd, wfd) = hwMakePipe() {
        let channel = HelperWriteChannel(fd: wfd)
        channel.close()
        _ = channel.isClosed
        channel.send(stopLine)
        _ = channel.isClosed // 等排队的 send 跑完（已被丢弃）
        tb.expect(hwReadToEOF(rfd).isEmpty, "close 之后的 send 不写管道")
        Darwin.close(rfd)
    } else {
        tb.expect(false, "建管道失败（pipe(2)）")
    }

    // 1.5 close 幂等 + 重复 send/close 不会写坏 / 二次关 fd
    if let (rfd, wfd) = hwMakePipe() {
        let channel = HelperWriteChannel(fd: wfd)
        channel.send(stopLine)
        channel.close()
        channel.close()
        channel.close()
        channel.send(stopLine)
        channel.close()
        _ = channel.isClosed
        tb.expectEqual(hwReadToEOF(rfd), stopLine, "重复 close / close 后再 send：只写出第一次的 stop")
        Darwin.close(rfd)
    } else {
        tb.expect(false, "建管道失败（pipe(2)）")
    }

    // 1.6 对端已经关了（helper 死了）：写 EPIPE 丢弃，不触发 SIGPIPE、不崩，之后 close 照常
    if let (rfd, wfd) = hwMakePipe() {
        Darwin.close(rfd) // 读端先关：对端没了
        let channel = HelperWriteChannel(fd: wfd)
        channel.send(stopLine)
        channel.send(stopLine)
        channel.close()
        tb.expect(channel.isClosed, "对端已关（EPIPE）时写被丢弃，通道照常关闭、进程不崩")
    } else {
        tb.expect(false, "建管道失败（pipe(2)）")
    }

    // 1.7 没调 close 直接释放：deinit 兜底关写端，对端读到 EOF（不留悬空 fd）
    if let (rfd, wfd) = hwMakePipe() {
        var channel: HelperWriteChannel? = HelperWriteChannel(fd: wfd)
        tb.expect(channel != nil, "通道已建")
        channel = nil
        tb.expect(hwReadToEOF(rfd).isEmpty, "释放通道后对端读到 EOF（写端已关）")
        Darwin.close(rfd)
    } else {
        tb.expect(false, "建管道失败（pipe(2)）")
    }

    // 1.8 多线程并发 send + close（close 与写来自不同线程）：不崩、每行都是完整消息
    if let (rfd, wfd) = hwMakePipe() {
        let channel = HelperWriteChannel(fd: wfd)
        let iterations = 8
        let lineBytes = PinHelperWire.encode(PinHelperMessage(command: .clampToScreens))
        DispatchQueue.concurrentPerform(iterations: iterations) { _ in
            for _ in 0..<16 { channel.send(lineBytes) }
        }
        channel.close()
        let got = hwReadToEOF(rfd)
        tb.expectEqual(got.count, iterations * 16 * lineBytes.count, "并发写不丢字节、不交错破坏内容")
        var decoded = 0
        var buffer = PinHelperLineBuffer()
        buffer.append(got)
        while buffer.nextMessage() != nil { decoded += 1 }
        tb.expectEqual(decoded, iterations * 16, "并发写的每条消息都能完整解出")
        tb.expect(channel.isClosed, "并发写之后 close 生效")
        Darwin.close(rfd)
    } else {
        tb.expect(false, "建管道失败（pipe(2)）")
    }

    // 1.9 连续 100 轮「send(stop) + close」（原崩溃路径高频复现）：每轮都收到完整 stop、无异常
    do {
        var okRounds = 0
        var round = 0
        while round < 100 {
            round += 1
            guard let (rfd, wfd) = hwMakePipe() else { break }
            let channel = HelperWriteChannel(fd: wfd)
            channel.send(stopLine)
            channel.close()
            if hwReadToEOF(rfd) == stopLine { okRounds += 1 }
            Darwin.close(rfd)
        }
        tb.expectEqual(round, 100, "100 轮管道都建起来了")
        tb.expectEqual(okRounds, 100, "100 轮 send(stop)+close 每轮都完整收到 stop（无异常/无丢失）")
    }

    // 1.10 发送队列 label 可配（各客户端独立队列，互不阻塞）
    if let (rfd, wfd) = hwMakePipe() {
        let channel = HelperWriteChannel(fd: wfd, queueLabel: "tShot.tests.write")
        channel.send(stopLine)
        channel.close()
        tb.expectEqual(hwReadToEOF(rfd), stopLine, "自定义队列 label 不影响 FIFO 语义")
        Darwin.close(rfd)
    } else {
        tb.expect(false, "建管道失败（pipe(2)）")
    }

    // ============================================================
    // MARK: 2) HelperStdinChannel：接管 Pipe 写端（三个客户端共用接线）
    // ============================================================

    // 2.1 attach 后 send + close：对端收到完整数据，然后 EOF
    do {
        let stdin = HelperStdinChannel()
        let readHandle = stdin.inputPipe.fileHandleForReading
        stdin.attach(queueLabel: "tShot.tests.stdin")
        stdin.send(stopLine)
        stdin.close()
        let got = hwReadHandleToEOF(readHandle)
        tb.expectEqual(got, stopLine, "attach + send + close：经 dup 通道写出完整消息后 EOF")
    }

    // 2.2 attach 之前就 close（取消先到）：attach 时立刻关闭通道，之后的 send 一律丢弃
    do {
        let stdin = HelperStdinChannel()
        let readHandle = stdin.inputPipe.fileHandleForReading
        stdin.close()
        stdin.attach(queueLabel: "tShot.tests.stdin")
        stdin.send(stopLine)
        stdin.close()
        let got = hwReadHandleToEOF(readHandle)
        tb.expect(got.isEmpty, "close 先于 attach：attach 后立即关管道，之后 send 丢弃")
    }

    // 2.3 close 之后再 send：丢弃（不写管道）
    do {
        let stdin = HelperStdinChannel()
        let readHandle = stdin.inputPipe.fileHandleForReading
        stdin.attach()
        stdin.send(stopLine)
        stdin.close()
        stdin.send(stopLine)
        stdin.close()
        let got = hwReadHandleToEOF(readHandle)
        tb.expectEqual(got, stopLine, "close 后的 send 被丢弃：只收到 close 之前的那条")
    }

    // 2.4 attach 幂等：重复 attach 不破坏已装好的通道
    do {
        let stdin = HelperStdinChannel()
        let readHandle = stdin.inputPipe.fileHandleForReading
        stdin.attach()
        stdin.attach()
        stdin.attach()
        stdin.send(stopLine)
        stdin.close()
        let got = hwReadHandleToEOF(readHandle)
        tb.expectEqual(got, stopLine, "重复 attach 幂等，send / close 照常")
    }

    // 2.5 多条消息 FIFO + close
    do {
        let stdin = HelperStdinChannel()
        let readHandle = stdin.inputPipe.fileHandleForReading
        stdin.attach()
        let msgs: [PinHelperMessage] = [
            PinHelperMessage(command: .close, id: 1),
            PinHelperMessage(command: .close, id: 2),
            PinHelperMessage(command: .closeAll)
        ]
        for m in msgs { stdin.send(PinHelperWire.encode(m)) }
        stdin.close()
        var expected = Data()
        for m in msgs { expected.append(PinHelperWire.encode(m)) }
        tb.expectEqual(hwReadHandleToEOF(readHandle), expected, "多条 send + close：FIFO 全量写出")
    }

    // 2.6 没 attach 之前的 send 丢弃（子进程没起来，不该写也不能崩）
    do {
        let stdin = HelperStdinChannel()
        stdin.send(stopLine)
        stdin.close()
        stdin.attach()
        let got = hwReadHandleToEOF(stdin.inputPipe.fileHandleForReading)
        tb.expect(got.isEmpty, "attach 前的 send 丢弃；close 先到则 attach 后立刻关管道")
    }

    // 2.7 没调 close 直接释放：deinit 兜底关闭，对端读到已写出的消息后 EOF
    do {
        var stdin: HelperStdinChannel? = HelperStdinChannel()
        let readHandle = stdin!.inputPipe.fileHandleForReading
        stdin!.attach()
        stdin!.send(stopLine)
        // 不 close 直接释放：deinit 兜底关写端
        let written = stdin!.inputPipe
        _ = written
        stdin = nil
        tb.expectEqual(hwReadHandleToEOF(readHandle), stopLine, "释放 HelperStdinChannel 后对端先读到已写出的消息，再 EOF")
    }

    // ============================================================
    // MARK: 3) 贴图客户端（PinHelperClient）：send 后立刻 stop 不崩、不丢
    // ============================================================

    // 假 helper：把 stdin 原样落到文件（EOF 后退出）—— send 的命令必须一字不差落盘
    do {
        let rounds = 8
        var okRounds = 0
        for _ in 0..<rounds {
            let logURL = hwTempFileURL(prefix: "pin-stdin", ext: "log")
            let client = PinHelperClient(executableURL: URL(fileURLWithPath: "/bin/sh"),
                                         arguments: ["-c", "/bin/cat > \"$1\"", "sh", logURL.path],
                                         environment: [:])
            client.run()
            let m1 = PinHelperMessage(command: .clampToScreens)
            let m2 = PinHelperMessage(command: .close, id: 9)
            client.send(m1)
            client.send(m2)
            client.stop() // 原崩溃时序：刚 send 完立刻关 stdin
            if hwWaitForPinMessages(logURL, equals: [m1, m2], seconds: 5) { okRounds += 1 }
            try? FileManager.default.removeItem(at: logURL)
        }
        tb.expectEqual(okRounds, rounds, "贴图客户端 send 后立刻 stop：每轮命令都完整送达（不丢、不崩）")
    }

    // ============================================================
    // MARK: 4) 录屏客户端（RecordHelperClient）：事件先到触发 closeHelper 与已排队写竞态
    // ============================================================

    // 假 helper：不等读 stdin 就先吐 startResult(失败) 事件（让主线程在 start 命令还排在写通道里时
    // 就收尾关 stdin），再把 stdin 落到文件。旧实现里「排队的写命中已关 FileHandle」会抛 NSException 崩掉。
    do {
        let rounds = 6
        var finishedRounds = 0
        var okRounds = 0
        let script = """
        printf '%s\\n' '{"event":"startResult","id":1,"ok":false,"error":{"kind":"helperUnavailable","message":"stub"}}'
        exec /bin/cat > "$1"
        """
        for _ in 0..<rounds {
            let logURL = hwTempFileURL(prefix: "record-stdin", ext: "log")
            let outputURL = hwTempFileURL(prefix: "record-out", ext: "mp4")
            let overlay = RecordingOverlayState()
            let client = RecordHelperClient(overlay: overlay,
                                            executableURL: URL(fileURLWithPath: "/bin/sh"),
                                            arguments: ["-c", script, "sh", logURL.path],
                                            environment: [:])
            let region = RecordingRegion(displayID: 1,
                                         selection: CGRect(x: 0, y: 0, width: 64, height: 64),
                                         screenFrame: CGRect(x: 0, y: 0, width: 64, height: 64),
                                         scale: 2)
            let lock = NSLock()
            var done = false
            var caught: Error?
            Task.detached {
                do {
                    try await client.start(region: region, outputURL: outputURL)
                } catch {
                    lock.lock()
                    caught = error
                    lock.unlock()
                }
                lock.lock()
                done = true
                lock.unlock()
            }
            let startFinished = hwPumpMain(seconds: 5) {
                lock.lock()
                defer { lock.unlock() }
                return done
            }
            if startFinished { finishedRounds += 1 }
            lock.lock()
            let error = caught
            lock.unlock()
            if let recordingError = error as? RecordingError,
               case .helperUnavailable = recordingError {
                // 期望的失败路径（假 helper 回 startResult 失败）
            } else {
                tb.expect(false, "录屏客户端 start 应因假 helper 的失败回应而抛 helperUnavailable，实际：\(String(describing: error))")
            }
            let content = overlay.exportedContent()
            let expected = RecordHelperMessage(
                command: .start, id: 1, region: region, outputPath: outputURL.path,
                options: .default, format: .mp4, gifSampleRate: RecordingGeometry.defaultGIFSampleRate,
                annotations: content.annotations, keystrokes: content.keystrokes)
            if hwWaitForRecordMessages(logURL, equals: [expected], seconds: 5) { okRounds += 1 }
            try? FileManager.default.removeItem(at: logURL)
            try? FileManager.default.removeItem(at: outputURL)
        }
        tb.expectEqual(finishedRounds, rounds, "录屏客户端每轮都在 5 秒内收到 start 失败收尾（不挂死）")
        tb.expectEqual(okRounds, rounds, "录屏客户端收尾 close 与已排队写竞态：start 命令仍完整送达（不丢、不崩）")
    }

    // MARK: - 结果

    if tb.failures == 0 {
        print("✅ helper 客户端写通道（HelperWriteChannel）\(tb.checks) 项断言全部通过")
    } else {
        print("❌ helper 客户端写通道（HelperWriteChannel）\(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}

// MARK: - 小工具

/// 建一条匿名管道，返回（读端, 写端）；失败返回 nil
private func hwMakePipe() -> (Int32, Int32)? {
    var fds: [Int32] = [-1, -1]
    guard pipe(&fds) == 0 else { return nil }
    return (fds[0], fds[1])
}

/// 从裸 fd 读端一直读到 EOF（全部写端关闭后返回）
private func hwReadToEOF(_ fd: Int32) -> Data {
    var out = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        let count = buffer.withUnsafeMutableBytes { raw in
            Darwin.read(fd, raw.baseAddress, raw.count)
        }
        if count > 0 {
            out.append(contentsOf: buffer[0..<count])
        } else if count < 0, errno == EINTR {
            continue
        } else {
            break
        }
    }
    return out
}

/// 从 `FileHandle` 读端一直读到 EOF（写端已关 / EOF 后返回）
private func hwReadHandleToEOF(_ handle: FileHandle) -> Data {
    var out = Data()
    while true {
        let data = handle.readDataToEndOfFile()
        if data.isEmpty { break }
        out.append(data)
    }
    return out
}

private func hwTempFileURL(prefix: String, ext: String) -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-\(prefix)-\(UUID().uuidString).\(ext)")
}

/// 等到文件里的 JSON Lines 完整解出期望的贴图消息序列（按顺序；JSON 字段顺序不固定，按解码后比较）
private func hwWaitForPinMessages(_ url: URL, equals expected: [PinHelperMessage], seconds: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    var last: [PinHelperMessage]?
    while Date() < deadline {
        let messages = hwReadCompletePinLines(url)
        if let messages {
            last = messages
            if messages == expected { return true }
        }
        usleep(10_000)
    }
    _ = last
    return hwReadCompletePinLines(url) == expected
}

private func hwReadCompletePinLines(_ url: URL) -> [PinHelperMessage]? {
    guard let data = try? Data(contentsOf: url), data.last == 0x0A else { return nil }
    var messages: [PinHelperMessage] = []
    var buffer = PinHelperLineBuffer()
    buffer.append(data)
    while let message = buffer.nextMessage() { messages.append(message) }
    // 还有解不出的残行 → 不算完整
    return messages.count == data.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) } ? messages : nil
}

/// 等到文件里的 JSON Lines 完整解出期望的录屏消息序列
private func hwWaitForRecordMessages(_ url: URL, equals expected: [RecordHelperMessage], seconds: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if hwReadCompleteRecordLines(url) == expected { return true }
        usleep(10_000)
    }
    return hwReadCompleteRecordLines(url) == expected
}

private func hwReadCompleteRecordLines(_ url: URL) -> [RecordHelperMessage]? {
    guard let data = try? Data(contentsOf: url), data.last == 0x0A else { return nil }
    var messages: [RecordHelperMessage] = []
    var buffer = RecordHelperLineBuffer()
    buffer.append(data)
    while let message = buffer.nextMessage() { messages.append(message) }
    return messages.count == data.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) } ? messages : nil
}

/// 在主线程上跑 RunLoop 等条件成立（`RecordHelperClient` 的事件走主队列，必须泵主循环才会派发）
private func hwPumpMain(seconds: TimeInterval, until condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    return condition()
}
