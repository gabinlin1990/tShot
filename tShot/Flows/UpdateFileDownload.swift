import Foundation

/// 单地址文件下载（URLSession delegate 实现）：边下边回报字节进度，可取消；
/// 完成后把临时文件搬到自己名下再返回（URLSession 给的临时文件在 delegate 回调返回后就被删了）。
final class UpdateFileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var cancelled = false
    private var finished = false

    private struct HTTPStatusError: LocalizedError {
        let code: Int
        var errorDescription: String? { "HTTP \(code)" }
    }

    private init(onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.onProgress = onProgress
    }

    /// 下载一个地址：`onProgress(已下载字节, 总字节)`（总字节未知时是 -1）。
    /// 任务取消 → 抛 `CancellationError`；HTTP 非 2xx → 抛错；完成后返回临时文件（调用方负责删）。
    static func run(url: URL, timeout: TimeInterval = 15, resourceTimeout: TimeInterval = 300,
                    onProgress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> URL {
        let operation = UpdateFileDownload(onProgress: onProgress)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                operation.start(url: url, timeout: timeout, resourceTimeout: resourceTimeout,
                                continuation: continuation)
            }
        } onCancel: {
            operation.cancel()
        }
    }

    private func start(url: URL, timeout: TimeInterval, resourceTimeout: TimeInterval,
                       continuation: CheckedContinuation<URL, Error>) {
        lock.lock()
        if cancelled {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = resourceTimeout
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "tShot.update.download"
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.setValue("tShot-Updater", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: request)
        self.session = session
        self.task = task
        lock.unlock()
        task.resume()
    }

    private func cancel() {
        lock.lock()
        cancelled = true
        let task = self.task
        let session = self.session
        let continuation = self.continuation
        self.task = nil
        self.session = nil
        self.continuation = nil
        self.finished = true
        lock.unlock()
        task?.cancel()
        session?.invalidateAndCancel()
        continuation?.resume(throwing: CancellationError())
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        guard !finished, let continuation = continuation else {
            lock.unlock()
            return
        }
        finished = true
        self.continuation = nil
        let session = self.session
        self.session = nil
        self.task = nil
        lock.unlock()
        // 在 delegate 回调里不要用 invalidateAndCancel（会打断正在回调的队列），让它自然收尾
        session?.finishTasksAndInvalidate()
        continuation.resume(with: result)
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        lock.lock()
        let active = !finished
        lock.unlock()
        guard active else { return }
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(.failure(HTTPStatusError(code: http.statusCode)))
            return
        }
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("tShot-update-download-\(UUID().uuidString).zip")
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(destination))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // 成功路径已在 didFinishDownloadingTo 里 finish 过，这里只兜失败 / 取消
        if let urlError = error as? URLError, urlError.code == .cancelled {
            finish(.failure(CancellationError()))
        } else if let error {
            finish(.failure(error))
        } else {
            finish(.failure(URLError(.badServerResponse)))
        }
    }
}
