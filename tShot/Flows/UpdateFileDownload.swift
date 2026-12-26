import Foundation

/// 单地址文件下载（URLSession delegate 实现）：边下边回报字节进度，可取消；
/// 完成后把临时文件搬到自己名下再返回（URLSession 给的临时文件在 delegate 回调返回后就被删了）。
final class UpdateFileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Int64, Int64) -> Void
    /// 下载体积硬上限（含 Content-Length 与累计字节）：超限中止并清理临时文件
    private let maxBytes: Int64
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

    private init(maxBytes: Int64, onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.maxBytes = maxBytes
        self.onProgress = onProgress
    }

    /// 下载一个地址：`onProgress(已下载字节, 总字节)`（总字节未知时是 -1）。
    /// 任务取消 → 抛 `CancellationError`；HTTP 非 2xx → 抛错；超过 `maxBytes` → 中止并抛 `UpdateError.downloadTooLarge`；
    /// 完成后返回临时文件（调用方负责删）。
    static func run(url: URL, timeout: TimeInterval = 15, resourceTimeout: TimeInterval = 300,
                    maxBytes: Int64 = UpdateDownloadPolicy.maxDownloadBytes,
                    onProgress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> URL {
        let operation = UpdateFileDownload(maxBytes: maxBytes, onProgress: onProgress)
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

    /// - Returns: false = 已经结束过（取消 / 其它回调先完成），调用方要清掉自己刚搬出来的文件
    @discardableResult
    private func finish(_ result: Result<URL, Error>) -> Bool {
        lock.lock()
        guard !finished, let continuation = continuation else {
            lock.unlock()
            return false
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
        return true
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        // Content-Length 一开始就能看到；服务器不给长度时按累计字节兜底
        if UpdateDownloadPolicy.shouldAbortDownload(totalBytesExpected: totalBytesExpectedToWrite,
                                                    totalBytesWritten: totalBytesWritten,
                                                    maxBytes: maxBytes) {
            abortForSize(downloadTask)
            return
        }
        lock.lock()
        let active = !finished && !cancelled
        lock.unlock()
        guard active else { return }
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    /// 超过体积上限：取消下载任务（URLSession 会清掉它自己的临时下载文件），以明确错误结束
    private func abortForSize(_ task: URLSessionDownloadTask) {
        lock.lock()
        let active = !finished && !cancelled
        lock.unlock()
        guard active else { return }
        task.cancel()
        finish(.failure(UpdateError.downloadTooLarge))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let fm = FileManager.default
        lock.lock()
        let active = !finished && !cancelled
        lock.unlock()
        guard active else {
            try? fm.removeItem(at: location)
            return
        }
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            try? fm.removeItem(at: location)
            finish(.failure(HTTPStatusError(code: http.statusCode)))
            return
        }
        // 兜底：服务器不给 Content-Length / 谎报长度时，按实际落盘文件大小再卡一次上限
        let fileSize = ((try? fm.attributesOfItem(atPath: location.path))?[.size] as? NSNumber)?.int64Value ?? 0
        if UpdateDownloadPolicy.shouldAbortDownload(totalBytesExpected: -1, totalBytesWritten: fileSize,
                                                    maxBytes: maxBytes) {
            try? fm.removeItem(at: location)
            finish(.failure(UpdateError.downloadTooLarge))
            return
        }
        let destination = fm.temporaryDirectory
            .appendingPathComponent("tShot-update-download-\(UUID().uuidString).zip")
        do {
            try fm.moveItem(at: location, to: destination)
            if !finish(.success(destination)) {
                try? fm.removeItem(at: destination)
            }
        } catch {
            try? fm.removeItem(at: location)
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

/// 有响应体大小上限的数据请求（appcast.json / Gitee Release API）：
/// 边收边累计，Content-Length 或实际字节超过 `maxBytes` 立即取消并抛 `UpdateError.responseTooLarge`。
final class UpdateBoundedDataFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxBytes: Int
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var buffer = Data()
    private var cancelled = false
    private var finished = false

    private struct HTTPStatusError: LocalizedError {
        let code: Int
        var errorDescription: String? { "HTTP \(code)" }
    }

    private init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    static func fetch(url: URL, timeout: TimeInterval = 5, resourceTimeout: TimeInterval = 12,
                      maxBytes: Int = UpdateDownloadPolicy.maxMetadataResponseBytes) async throws -> Data {
        let operation = UpdateBoundedDataFetcher(maxBytes: maxBytes)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                operation.start(url: url, timeout: timeout, resourceTimeout: resourceTimeout,
                                continuation: continuation)
            }
        } onCancel: {
            operation.cancel()
        }
    }

    private func start(url: URL, timeout: TimeInterval, resourceTimeout: TimeInterval,
                       continuation: CheckedContinuation<Data, Error>) {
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
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "tShot.update.fetch"
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.setValue("tShot-Updater", forHTTPHeaderField: "User-Agent")
        let task = session.dataTask(with: request)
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

    /// - Returns: false = 已经结束过（取消 / 其它回调先完成）
    @discardableResult
    private func finish(_ result: Result<Data, Error>) -> Bool {
        lock.lock()
        guard !finished, let continuation = continuation else {
            lock.unlock()
            return false
        }
        finished = true
        self.continuation = nil
        let session = self.session
        self.session = nil
        self.task = nil
        lock.unlock()
        session?.finishTasksAndInvalidate()
        continuation.resume(with: result)
        return true
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse {
            if !(200...299).contains(http.statusCode) {
                finish(.failure(HTTPStatusError(code: http.statusCode)))
                completionHandler(.cancel)
                return
            }
            if !UpdateDownloadPolicy.isMetadataResponseSizeAllowed(expectedContentLength: http.expectedContentLength,
                                                                  maxBytes: maxBytes) {
                finish(.failure(UpdateError.responseTooLarge))
                completionHandler(.cancel)
                return
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        var overflow = false
        lock.lock()
        if !finished && !cancelled {
            if UpdateDownloadPolicy.wouldExceedMetadataLimit(currentBytes: buffer.count,
                                                             addingBytes: data.count,
                                                             maxBytes: maxBytes) {
                overflow = true
            } else {
                buffer.append(data)
            }
        }
        lock.unlock()
        if overflow {
            dataTask.cancel()
            finish(.failure(UpdateError.responseTooLarge))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let urlError = error as? URLError, urlError.code == .cancelled {
            finish(.failure(CancellationError()))
        } else if let error {
            finish(.failure(error))
        } else {
            lock.lock()
            let data = buffer
            lock.unlock()
            finish(.success(data))
        }
    }
}
