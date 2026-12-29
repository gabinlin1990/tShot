import Darwin
import Foundation

/// helper 子进程 stdin 的有序命令写通道（裸 POSIX fd，不经过 `NSFileHandle`）。
///
/// 解决的是「刚 `send(...)` 就把 stdin 关掉」的竞态：`NSFileHandle` 的写是异步排在队列上的，
/// 紧接着在别的线程（或主线程）上 `close()` 之后，排队的写命中已关句柄会直接抛
/// `NSFileHandleOperationException`（ObjC 异常，Swift 的 `try` 拦不住）→ SIGABRT。
///
/// 这里把「写」和「关」都排进同一条串行队列，严格按调用顺序执行：`send` 一定先写完、
/// `close` 才关管道；关掉之后再来的 `send` 直接丢弃；对端已经退出（EPIPE / 坏 fd）也只
/// 是写失败丢弃（写端置了 `F_SETNOSIGPIPE`，不会触发 SIGPIPE），绝不抛异常。
///
/// 贴图（`PinHelperClient`）、导出（`ExportHelperClient`）、录屏（`RecordHelperClient`）三个
/// helper 客户端共用；长截图分支上的 `LongCaptureHelperWriteChannel` 是同一套实现，后续合并时
/// 替换成这个共享类型去重。
final class HelperWriteChannel: @unchecked Sendable {
    private let queue: DispatchQueue
    /// 写端 fd；只在 `queue` 上读写，`-1` = 已关闭
    private var fd: Int32

    /// - Parameters:
    ///   - fd: 归本对象所有的写端 fd（调用方不要再 close）
    ///   - queueLabel: 串行写队列的 label（便于排查哪个客户端的队列）
    init(fd: Int32, queueLabel: String = "tShot.HelperWriteChannel.write") {
        self.fd = fd
        self.queue = DispatchQueue(label: queueLabel)
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
    }

    /// 已关闭（关闭后 `send` 一律丢弃）。会等队列里排在前面的写 / 关跑完；不要在 `queue` 上调用
    var isClosed: Bool { queue.sync { fd < 0 } }

    /// 排一条消息（FIFO）；已关闭之后来的直接丢弃
    func send(_ data: Data) {
        queue.async { [self] in
            guard fd >= 0 else { return }
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < raw.count {
                    let written = Darwin.write(fd, base + offset, raw.count - offset)
                    if written > 0 {
                        offset += written
                    } else if written < 0, errno == EINTR {
                        continue
                    } else {
                        // helper 已经没了（EPIPE）或 fd 坏了：这条丢掉即可，后面的写也只会失败
                        return
                    }
                }
            }
        }
    }

    /// 排一次关闭（幂等）：之前排队的 `send` 都写完之后才关 fd，之后 `send` 丢弃
    func close() {
        queue.async { [self] in
            guard fd >= 0 else { return }
            Darwin.close(fd)
            fd = -1
        }
    }

    deinit {
        // 队列里排着的闭包强引用 self，走到 deinit 时已没有排队的写；兜底关掉没关过的 fd
        if fd >= 0 { Darwin.close(fd) }
    }
}

/// 客户端 stdin 写端：把 `Pipe` 的写端 dup 一份（`CLOEXEC`，防被 helper 继承写端导致关管道后
/// 看不到 EOF）交给 `HelperWriteChannel`，并关掉 `Pipe` 自带的写端 —— 之后 `send` / `close`
/// 都只走通道，不再碰 `NSFileHandle`。
///
/// 接线顺序（三个 helper 客户端统一）：
/// - `process.standardInput = stdin.inputPipe`，子进程 `run()` 成功后调用 `attach(queueLabel:)`；
/// - `attach` 之前就 `close()`（取消先到）：`attach` 时立刻关闭通道，之后的 `send` 一律丢弃；
/// - `close()` 幂等；`deinit` 兜底关闭。
final class HelperStdinChannel: @unchecked Sendable {
    private let lock = NSLock()
    private let pipe = Pipe()
    private var channel: HelperWriteChannel?
    /// 已经 `attach` 过（只接管一次）
    private var attached = false
    /// 已经 `close()` 过（`attach` 时立刻关闭通道）
    private var closeRequested = false
    /// dup 失败时兜底用例：Pipe 自带的写端已由本对象关过，别再关第二次
    private var didCloseFallbackPipe = false

    /// 给 `Process.standardInput` 用的管道（子进程侧照旧从管道读命令行）
    var inputPipe: Pipe { pipe }

    /// 子进程 `run()` 成功后调用：dup 写端交给写通道，关掉 `Pipe` 自带的写端（幂等）
    func attach(queueLabel: String = "tShot.HelperStdinChannel.write") {
        lock.lock()
        defer { lock.unlock() }
        guard !attached else { return }
        attached = true
        let sourceFD = pipe.fileHandleForWriting.fileDescriptor
        let duplicate = dup(sourceFD)
        guard duplicate >= 0 else {
            // 复制失败（fd 耗尽）：不写任何东西；若已经要关，直接关 Pipe 写端让 helper 读到 EOF
            if closeRequested {
                didCloseFallbackPipe = true
                try? pipe.fileHandleForWriting.close()
            }
            return
        }
        _ = fcntl(duplicate, F_SETFD, FD_CLOEXEC)
        // 关掉 Pipe 自带的写端：之后写 / 关都只走通道，不再碰 NSFileHandle
        try? pipe.fileHandleForWriting.close()
        let newChannel = HelperWriteChannel(fd: duplicate, queueLabel: queueLabel)
        channel = newChannel
        if closeRequested { newChannel.close() }
    }

    /// 排一条消息（FIFO）；关闭之后 / 还没 `attach` 时机的调用直接丢弃（没 attach 前子进程还没起）
    func send(_ data: Data) {
        lock.lock()
        let channel = self.channel
        lock.unlock()
        channel?.send(data)
    }

    /// 排一次关闭（幂等）：之前排队的 `send` 写完之后才关管道，之后 `send` 丢弃
    func close() {
        lock.lock()
        closeRequested = true
        let channel = self.channel
        let closeFallbackPipe = channel == nil && attached && !didCloseFallbackPipe
        if closeFallbackPipe { didCloseFallbackPipe = true }
        lock.unlock()
        if let channel {
            channel.close()
        } else if closeFallbackPipe {
            try? pipe.fileHandleForWriting.close()
        }
    }

    deinit {
        close()
    }
}
