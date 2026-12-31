import Foundation

/// 单实例保护（纯逻辑，可单测）：同 bundle id 的其它正在运行的实例 PID。
/// 新进程启动时把它们收掉，避免更新后新旧两个版本并存 / 两套热键 / 两套权限状态。
///
/// 原来用 AppUpdaterCore 的 `UpdateInstaller.otherInstancePIDs`；store 变体不链接更新器调用路径，
/// 这里保留同一实现（与 AppUpdaterCore/UpdateInstall.swift 语义一致），两个变体共用。
enum SingleInstanceGuard {
    static func otherInstancePIDs(ourPID: pid_t, bundleIdentifier: String?,
                                  running: [(pid: pid_t, bundleIdentifier: String?)]) -> [pid_t] {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return [] }
        return running
            .filter { $0.pid != ourPID && $0.bundleIdentifier == bundleIdentifier }
            .map(\.pid)
    }
}
