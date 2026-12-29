import CoreGraphics
import Foundation

/// 一个进程的身份（判「窗口属不属于本 App」用）：PID + bundle id + 可执行文件路径。
struct OwnAppProcessIdentity: Equatable {
    let pid: pid_t
    let bundleIdentifier: String?
    /// 可执行文件路径（原始值；比较前会标准化）
    let executablePath: String?
}

/// 「这个窗口是不是自家窗口」的纯判定（可单测）：`WindowCandidateProvider` 的
/// `includeOwnWindows == false` 分支（录屏选区吸附候选 / 窗口录屏直达选窗口）用。
///
/// 背景：自有窗口不只在本进程里——设置窗 / 历史窗 / 首次引导 / OCR 结果面板开在 `--ui-helper`
/// 子进程，贴图 / 录屏 / 长截图等各有自己的 helper。这些 helper 都是**同一个可执行文件** + 隐藏参数
/// + 环境标记由主进程 `Process` 拉起（见 `UIHelper` / `PinHelper` / `RecordHelper` …）：PID 不同、
/// bundle id 与可执行文件路径相同。只按「PID == 自己」或「ownerName == bundle id」排除会漏掉它们
/// （`kCGWindowOwnerName` 是应用名如 "tShot"，bundle id 形如 "com.xxx.tShot"，本来就不相等）。
///
/// 判定顺序（owner 身份查得到时以路径 / bundle id 为准，查不到才退回进程名兜底）：
/// 1. ownerPID == 本进程 PID；
/// 2. owner 进程可执行文件路径 == 本进程可执行文件路径（本 App 的所有 helper 子进程）；
/// 3. owner 进程 bundle id == 本进程 bundle id（同 App 的另一个副本 / 实例）；
/// 4. 查不到 owner 身份（`resolve` 返回 nil）时：ownerName == 本 App 进程名兜底。
/// 查到了别的进程身份（路径 / bundle id 都不同）就直接判「不是自家」，不再看名字——
/// 别的 App 的窗口不会被误排除。
enum OwnAppWindowFilter {
    /// 普通窗口层（`kCGWindowLayer == 0`）：桌面 / Dock / 菜单栏等其它层不算候选
    static let normalWindowLayer = 0

    /// 标准化路径（统一符号链接 / `..` 等写法）用于比较
    static func normalizedPath(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// 单个窗口 owner 是否属于本 App
    /// - Parameters:
    ///   - ownerPID: 窗口 owner PID（`kCGWindowOwnerPID`）
    ///   - ownerName: 窗口 owner 名（`kCGWindowOwnerName`，应用名）
    ///   - own: 本进程身份
    ///   - ownProcessName: 本 App 进程名（拿不到 owner 身份时的兜底）
    ///   - resolve: 按 PID 查进程身份（生产实现走 `proc_pidpath` + `NSRunningApplication`，可带缓存）
    static func isOwnAppWindow(ownerPID: pid_t,
                               ownerName: String?,
                               own: OwnAppProcessIdentity,
                               ownProcessName: String?,
                               resolve: (pid_t) -> OwnAppProcessIdentity?) -> Bool {
        if ownerPID == own.pid { return true }
        if let other = resolve(ownerPID) {
            if let a = normalizedPath(other.executablePath),
               let b = normalizedPath(own.executablePath), a == b {
                return true
            }
            if let otherBundle = other.bundleIdentifier, !otherBundle.isEmpty,
               let ownBundle = own.bundleIdentifier, !ownBundle.isEmpty,
               otherBundle == ownBundle {
                return true
            }
            // 拿到的确实是另一个进程身份（路径 / bundle id 都不同）：不是自家，不再按名字猜
            return false
        }
        // 拿不到 owner 身份（进程刚退出 / 查询受限）：按应用名兜底
        if let ownerName, let ownProcessName, !ownProcessName.isEmpty, ownerName == ownProcessName {
            return true
        }
        return false
    }

    /// `CGWindowListCopyWindowInfo` 条目版的 `isOwnAppWindow`（条目缺 PID → 不算自家）
    static func isOwnAppWindow(entry: [String: Any],
                               own: OwnAppProcessIdentity,
                               ownProcessName: String?,
                               resolve: (pid_t) -> OwnAppProcessIdentity?) -> Bool {
        guard let rawPID = entry[kCGWindowOwnerPID as String] as? Int,
              let pid = pid_t(exactly: rawPID) else { return false }
        let ownerName = entry[kCGWindowOwnerName as String] as? String
        return isOwnAppWindow(ownerPID: pid, ownerName: ownerName, own: own,
                              ownProcessName: ownProcessName, resolve: resolve)
    }

    /// 候选窗口列表构造（纯逻辑部分）：只留普通层（layer == 0）的条目；`includeOwnWindows == false`
    /// 时再剔掉本 App（本进程 + 所有 helper 子进程）的窗口。保持原前 → 后顺序，其余几何 / 可见性过滤交给调用方。
    static func filteredWindowList(_ windowList: [[String: Any]],
                                   includeOwnWindows: Bool,
                                   own: OwnAppProcessIdentity,
                                   ownProcessName: String?,
                                   resolve: (pid_t) -> OwnAppProcessIdentity?) -> [[String: Any]] {
        windowList.filter { info in
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == normalWindowLayer else {
                return false
            }
            if includeOwnWindows { return true }
            return !isOwnAppWindow(entry: info, own: own, ownProcessName: ownProcessName, resolve: resolve)
        }
    }

    /// 窗口列表里出现的本 App 进程 PID 集合（本进程 + 同可执行文件 / 同 bundle id 的 helper 子进程）。
    /// 给按 PID 集合过滤的纯逻辑入口（`WindowCapturePicker.candidates(ownPIDs:)`）用。
    static func ownAppPIDs(in windowList: [[String: Any]],
                           own: OwnAppProcessIdentity,
                           ownProcessName: String?,
                           resolve: (pid_t) -> OwnAppProcessIdentity?) -> Set<pid_t> {
        var pids = Set<pid_t>()
        for info in windowList {
            guard let rawPID = info[kCGWindowOwnerPID as String] as? Int,
                  let pid = pid_t(exactly: rawPID) else { continue }
            if isOwnAppWindow(entry: info, own: own, ownProcessName: ownProcessName, resolve: resolve) {
                pids.insert(pid)
            }
        }
        return pids
    }
}
