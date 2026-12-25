import Foundation

/// 自动滚动闭环调参用的本地遥测（仅调试用）。
///
/// 开启方式：环境变量 `TSHOT_AUTOSCROLL_TRACE=1`（值按 `AutoScrollFeature.parseBool` 口径解析）。
/// 可选 `TSHOT_AUTOSCROLL_TRACE_PATH=/path/to.jsonl` 指定落盘文件；沙箱下只能写容器内路径，
/// 所以默认写容器临时目录的 `autoscroll-trace.jsonl`（第一次写盘时把完整路径打到系统日志：
/// `log stream --predicate 'eventMessage CONTAINS "AutoScrollTrace"'`）。
///
/// 每条一行 JSON：`ev` 事件名 + `t`（墙钟 epoch 毫秒）+ `mono`（开机秒×1000，防墙钟跳变）+ `seq`。
/// 测试页面用同一台机器的墙钟时间戳记 `scrollY`，两边合起来就能量
/// 「发了多少行 ↔ 画布实际长高多少像素 ↔ 反馈同步晚了几拍」。
///
/// 不设环境变量时完全不建文件、不做任何 IO。
final class AutoScrollTrace {
    static let shared = AutoScrollTrace()
    static let environmentKey = "TSHOT_AUTOSCROLL_TRACE"
    static let pathEnvironmentKey = "TSHOT_AUTOSCROLL_TRACE_PATH"

    private let enabled: Bool
    private let filePath: String?
    private let queue = DispatchQueue(label: "tShot.autoscroll.trace", qos: .utility)
    private var handle: FileHandle?
    private var seq = 0
    private var didLogPath = false

    private init() {
        let env = ProcessInfo.processInfo.environment
        enabled = AutoScrollFeature.parseBool(env[Self.environmentKey] ?? "")
        if let custom = env[Self.pathEnvironmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            filePath = custom
        } else {
            filePath = NSTemporaryDirectory() + "autoscroll-trace.jsonl"
        }
    }

    /// 当前是否开着遥测（调用方可以先判断，省掉组字典的开销）
    var isEnabled: Bool { enabled }

    /// 追加一条事件。字段值只放 JSON 可编码类型（Int / Double / Bool / String）。
    func emit(_ event: String, _ fields: [String: Any] = [:]) {
        guard enabled else { return }
        var row = fields
        row["ev"] = event
        row["t"] = Date().timeIntervalSince1970 * 1000
        row["mono"] = ProcessInfo.processInfo.systemUptime * 1000
        queue.async { [self] in
            seq += 1
            row["seq"] = seq
            guard let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]),
                  var line = String(data: data, encoding: .utf8) else { return }
            line += "\n"
            append(Data(line.utf8))
        }
    }

    /// 只在 trace 队列上调用：首次写入时截断建文件（每次启动一条新日志）
    private func append(_ data: Data) {
        if handle == nil {
            guard let filePath else { return }
            let fm = FileManager.default
            try? fm.removeItem(atPath: filePath)
            fm.createFile(atPath: filePath, contents: nil)
            handle = FileHandle(forWritingAtPath: filePath)
            guard handle != nil else { return }
        }
        if !didLogPath {
            didLogPath = true
            NSLog("tShot AutoScrollTrace → %@", filePath ?? "")
        }
        try? handle?.write(contentsOf: data)
    }
}
