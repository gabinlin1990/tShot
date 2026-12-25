import Foundation

/// 单次下载的字节进度。总字节未知（服务器没给 Content-Length）时 `fraction == nil`，进度条走不确定样式。
struct UpdateDownloadProgress: Equatable, Sendable {
    /// 已下载字节（不为负）
    var receivedBytes: Int64
    /// 总字节；nil / <= 0 = 未知
    var totalBytes: Int64?

    init(receivedBytes: Int64 = 0, totalBytes: Int64? = nil) {
        self.receivedBytes = max(0, receivedBytes)
        self.totalBytes = (totalBytes ?? 0) > 0 ? totalBytes : nil
    }

    /// 0...1；总字节未知时为 nil
    var fraction: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, max(0, Double(receivedBytes) / Double(totalBytes)))
    }

    /// 0...100 的整数百分比；总字节未知时为 nil
    var percent: Int? {
        guard let fraction else { return nil }
        return Int((fraction * 100).rounded())
    }
}

/// 多源并发下载的进度聚合（纯逻辑）：每个候选地址各报各的，对外显示「最靠前的那个」。
/// - 有总字节的候选优先（能给出真实百分比），取完成比例最高的
/// - 都没有总字节 → 取已下载字节最多的，显示不确定进度
/// - 每个候选的已下载字节只增不减（URLSession 回调乱序也不回退）
struct UpdateDownloadProgressAggregator: Equatable {
    private struct Entry: Equatable {
        var received: Int64
        var total: Int64?
    }

    private var entries: [String: Entry] = [:]

    /// 一个候选报进度；总字节未知传 nil / <= 0
    mutating func update(url: URL, receivedBytes: Int64, totalBytes: Int64?) {
        let key = url.absoluteString
        var entry = entries[key] ?? Entry(received: 0, total: nil)
        entry.received = max(entry.received, max(0, receivedBytes))
        if let totalBytes, totalBytes > 0 { entry.total = totalBytes }
        entries[key] = entry
    }

    /// 某候选下完了（字节数未必刚好到 100%）：把它记成满进度
    mutating func complete(url: URL) {
        let key = url.absoluteString
        guard var entry = entries[key] else { return }
        if let total = entry.total { entry.received = max(entry.received, total) }
        entries[key] = entry
    }

    /// 剔除一个候选（比如下完了但 SHA-256 校验没过 / 下载失败）：它的进度不再计入
    mutating func remove(url: URL) {
        entries.removeValue(forKey: url.absoluteString)
    }

    /// 清空全部候选
    mutating func reset() {
        entries.removeAll()
    }

    /// 当前显示进度取自哪个候选地址（和 `snapshot()` 同一个胜出者）；没有候选时为 nil
    func activeURL() -> URL? {
        activeEntry().flatMap { URL(string: $0.key) }
    }

    func snapshot() -> UpdateDownloadProgress {
        guard let best = activeEntry() else { return UpdateDownloadProgress() }
        if let total = best.value.total, total > 0 {
            return UpdateDownloadProgress(receivedBytes: best.value.received, totalBytes: total)
        }
        return UpdateDownloadProgress(receivedBytes: best.value.received, totalBytes: nil)
    }

    /// 胜出的候选：有总字节的优先（完成比例最高的），否则取已下载字节最多的
    private func activeEntry() -> (key: String, value: Entry)? {
        let known = entries.filter { ($0.value.total ?? 0) > 0 }
        if let best = known.max(by: { lhs, rhs in
            let lf = Double(lhs.value.received) / Double(lhs.value.total ?? 1)
            let rf = Double(rhs.value.received) / Double(rhs.value.total ?? 1)
            if lf != rf { return lf < rf }
            return lhs.value.received < rhs.value.received
        }) {
            return best
        }
        return entries.max(by: { $0.value.received < $1.value.received })
    }
}

/// 更新流程的阶段（进度面板据此显示文案 / 进度条样式 / 能不能取消）
enum UpdateProgressPhase: Equatable, Sendable {
    case downloading(UpdateDownloadProgress)
    case verifying
    case unzipping
    case installing

    /// 进度条比例（0...1）；nil = 不确定进度
    var fraction: Double? {
        switch self {
        case .downloading(let progress): return progress.fraction
        case .verifying, .unzipping, .installing: return nil
        }
    }

    /// 还能不能取消：开始安装（替换 App）之后就不再打断
    var allowsCancel: Bool {
        switch self {
        case .downloading, .verifying, .unzipping: return true
        case .installing: return false
        }
    }

    var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }

    /// 面板上的状态行
    var statusText: String {
        switch self {
        case .downloading(let progress):
            return UpdateProgressText.downloading(progress)
        case .verifying:
            return L10n.t("正在校验更新包…", "Verifying the update package…")
        case .unzipping:
            return L10n.t("正在解压更新包…", "Unzipping the update package…")
        case .installing:
            return L10n.t("正在安装，完成后会自动重启…", "Installing — tShot will relaunch when it's done…")
        }
    }
}

/// 更新进度文案（纯格式化，可单测）
enum UpdateProgressText {
    private static let posix = Locale(identifier: "en_US_POSIX")

    /// "0 B" / "512 KB" / "12.3 MB" / "1.25 GB"（千进制）
    static func bytes(_ count: Int64) -> String {
        let value = max(0, count)
        if value < 1_000 { return "\(value) B" }
        let kb = Double(value) / 1_000
        if kb < 1_000 { return String(format: "%.0f KB", locale: posix, kb) }
        let mb = kb / 1_000
        if mb < 1_000 { return String(format: "%.1f MB", locale: posix, mb) }
        return String(format: "%.2f GB", locale: posix, mb / 1_000)
    }

    /// 下载中的状态行：「已下载 12.3 MB / 45.6 MB（27%）」；总大小未知时只显示已下载字节
    static func downloading(_ progress: UpdateDownloadProgress) -> String {
        if let total = progress.totalBytes, let percent = progress.percent {
            return L10n.t("已下载 %@ / %@（%@）", "Downloaded %@ of %@ (%@)",
                          bytes(progress.receivedBytes), bytes(total), "\(percent)%")
        }
        return L10n.t("已下载 %@", "Downloaded %@", bytes(progress.receivedBytes))
    }

    /// 下载源的显示名（进度面板「下载源：…」提示 / 日志）：GitHub、Gitee；其它地址（调试覆盖等）用主机名
    static func sourceName(for url: URL) -> String {
        let host = (url.host ?? "").lowercased()
        // Release 资产下载会跳到 GitHub 自己的对象存储（objects.githubusercontent.com 等），也算 GitHub
        if host == "github.com" || host.hasSuffix(".github.com")
            || host == "githubusercontent.com" || host.hasSuffix(".githubusercontent.com") {
            return "GitHub"
        }
        if host == "gitee.com" || host.hasSuffix(".gitee.com") { return "Gitee" }
        return host.isEmpty ? url.absoluteString : host
    }
}

/// 更新进度上报口（线程安全，纯逻辑可单测）：下载线程随时报字节进度，流程线程推进阶段；
/// 所有变化按顺序回调给界面（回调在锁内触发，回调里不要再调回本对象）。
/// - 进入校验 / 解压 / 安装后不再接受下载进度：迟到的下载回调不会把界面拉回「下载中」
/// - 校验没过 / 下载失败退回下载中时剔除该候选，按剩余候选重新显示（「当前下载源」随之切换）
/// - 下载进度节流：默认 0.1 秒一次（可注入时钟单测），到 100% 立即上报
/// - 当前下载源变化（首个候选开始回报 / 切到别的候选）单独走 `onSourceChange`，不受节流限制
final class UpdateProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private var aggregator = UpdateDownloadProgressAggregator()
    private var phase: UpdateProgressPhase = .downloading(UpdateDownloadProgress())
    private var lastEmitTime: TimeInterval = -TimeInterval.greatestFiniteMagnitude
    private var activeSourceURL: URL?
    private let clock: @Sendable () -> TimeInterval
    private let onPhase: @Sendable (UpdateProgressPhase) -> Void
    private let onSourceChange: (@Sendable (URL?) -> Void)?

    /// - Parameters:
    ///   - clock: 当前时间（秒）；默认实际时钟，测试可注入假时钟
    ///   - onPhase: 阶段 / 进度变化回调
    ///   - onSourceChange: 当前下载源变化回调（nil = 没有可用候选）；不传则不上报
    init(clock: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSinceReferenceDate },
         onPhase: @escaping @Sendable (UpdateProgressPhase) -> Void,
         onSourceChange: (@Sendable (URL?) -> Void)? = nil) {
        self.clock = clock
        self.onPhase = onPhase
        self.onSourceChange = onSourceChange
    }

    /// 当前显示进度取自哪个下载源（还没有候选回报时 nil）
    var currentSourceURL: URL? {
        lock.lock()
        defer { lock.unlock() }
        return activeSourceURL
    }

    /// 当前阶段
    var currentPhase: UpdateProgressPhase {
        lock.lock()
        defer { lock.unlock() }
        return phase
    }

    /// 某个候选的下载进度（总字节未知传 nil / <= 0）；非下载阶段忽略
    func update(url: URL, receivedBytes: Int64, totalBytes: Int64?) {
        lock.lock()
        defer { lock.unlock() }
        guard case .downloading = phase else { return }
        aggregator.update(url: url, receivedBytes: receivedBytes, totalBytes: totalBytes)
        emitSourceChangeIfNeeded()
        let snapshot = aggregator.snapshot()
        let next = UpdateProgressPhase.downloading(snapshot)
        guard next != phase else { return }
        guard clock() - lastEmitTime >= 0.1 || snapshot.fraction == 1 else { return }
        lastEmitTime = clock()
        phase = next
        onPhase(next)
    }

    /// 某个候选下载完成（字节未必刚好到 100%）：记为满进度并立即上报
    func complete(url: URL) {
        lock.lock()
        defer { lock.unlock() }
        guard case .downloading = phase else { return }
        aggregator.complete(url: url)
        emitSourceChangeIfNeeded()
        let next = UpdateProgressPhase.downloading(aggregator.snapshot())
        guard next != phase else { return }
        lastEmitTime = clock()
        phase = next
        onPhase(next)
    }

    /// 某个候选下载失败（网络错误 / HTTP 非 2xx）：把它剔除，进度与「当前下载源」自动切到还在下的其它候选
    func candidateFailed(url: URL) {
        lock.lock()
        defer { lock.unlock() }
        guard case .downloading = phase else { return }
        aggregator.remove(url: url)
        emitSourceChangeIfNeeded()
        let next = UpdateProgressPhase.downloading(aggregator.snapshot())
        guard next != phase else { return }
        lastEmitTime = clock()
        phase = next
        onPhase(next)
    }

    /// 进入校验阶段
    func enterVerifying() {
        transition(to: .verifying)
    }

    /// 校验没过：剔除该候选回到下载中，按剩余候选重新显示（还有别的候选在下时用）
    func rejectCandidate(url: URL) {
        lock.lock()
        defer { lock.unlock() }
        guard phase == .verifying else { return }
        aggregator.remove(url: url)
        emitSourceChangeIfNeeded()
        let next = UpdateProgressPhase.downloading(aggregator.snapshot())
        phase = next
        lastEmitTime = clock()
        onPhase(next)
    }

    /// 当前显示的下载源变了就回调（锁内调用）
    private func emitSourceChangeIfNeeded() {
        let next = aggregator.activeURL()
        guard next != activeSourceURL else { return }
        activeSourceURL = next
        onSourceChange?(next)
    }

    /// 进入解压阶段
    func enterUnzipping() {
        transition(to: .unzipping)
    }

    /// 进入安装阶段（不再可取消）
    func enterInstalling() {
        transition(to: .installing)
    }

    private func transition(to next: UpdateProgressPhase) {
        lock.lock()
        defer { lock.unlock() }
        // 安装是终点：进了安装阶段就不再回退 / 改阶段
        guard phase != .installing, phase != next else { return }
        phase = next
        onPhase(next)
    }
}
