import CoreGraphics
import Foundation

private let tb = TestBed("OwnAppWindowFilterTests.swift")

// OwnAppWindowFilter 单测：「窗口是不是自家窗口」的纯判定（本进程 / 同可执行文件的 helper 子进程 /
// 同 bundle id 的进程；别的 App 不误排除）+ 候选窗口列表构造（layer 过滤 + 自家排除 + 顺序）。

private let ownPID: pid_t = 100
private let helperPID: pid_t = 200
private let otherPID: pid_t = 300
private let unknownPID: pid_t = 400

private let appPath = "/Applications/tShot.app/Contents/MacOS/tShot"
private let ownBundle = "com.example.tShot"

private let ownIdentity = OwnAppProcessIdentity(pid: ownPID, bundleIdentifier: ownBundle, executablePath: appPath)
private let helperIdentity = OwnAppProcessIdentity(pid: helperPID, bundleIdentifier: ownBundle, executablePath: appPath)
private let otherIdentity = OwnAppProcessIdentity(pid: otherPID, bundleIdentifier: "com.apple.Safari",
                                                  executablePath: "/Applications/Safari.app/Contents/MacOS/Safari")

/// 固定 PID → 身份表（表里没有的 PID 当「查不到身份」）
private func resolver(_ table: [pid_t: OwnAppProcessIdentity]) -> (pid_t) -> OwnAppProcessIdentity? {
    { table[$0] }
}

/// 造一条 CGWindowListCopyWindowInfo 风格的条目
private func entry(number: Int,
                   pid: Int? = nil,
                   owner: String? = nil,
                   layer: Int = 0,
                   bounds: CGRect = CGRect(x: 0, y: 0, width: 200, height: 200)) -> [String: Any] {
    var info: [String: Any] = [
        kCGWindowNumber as String: number,
        kCGWindowLayer as String: layer,
        kCGWindowAlpha as String: 1.0,
        kCGWindowIsOnscreen as String: true,
        kCGWindowBounds as String: [
            "X": bounds.minX, "Y": bounds.minY, "Width": bounds.width, "Height": bounds.height
        ]
    ]
    if let pid { info[kCGWindowOwnerPID as String] = pid }
    if let owner { info[kCGWindowOwnerName as String] = owner }
    return info
}

func runOwnAppWindowFilterTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let table: [pid_t: OwnAppProcessIdentity] = [
        ownPID: ownIdentity, helperPID: helperIdentity, otherPID: otherIdentity
    ]
    let resolve = resolver(table)
    let ownName = "tShot"

    // ============================================================
    // MARK: - 1) 排除判定：isOwnAppWindow(ownerPID:...)
    // ============================================================

    // 本进程 PID：直接命中，哪怕查不到身份、没名字
    tb.expect(OwnAppWindowFilter.isOwnAppWindow(ownerPID: ownPID, ownerName: nil, own: ownIdentity,
                                                ownProcessName: ownName, resolve: { _ in nil }),
              "本进程 PID → 自家")
    // helper 子进程（同可执行文件 + 同 bundle id，PID 不同）→ 自家
    tb.expect(OwnAppWindowFilter.isOwnAppWindow(ownerPID: helperPID, ownerName: ownName, own: ownIdentity,
                                                ownProcessName: ownName, resolve: resolve),
              "helper 子进程 PID（同可执行文件 / 同 bundle）→ 自家")
    // 只凭可执行文件路径（bundle id 拿不到：不注册成 App 的 helper）→ 自家
    let pathOnlyHelper = OwnAppProcessIdentity(pid: helperPID, bundleIdentifier: nil, executablePath: appPath)
    tb.expect(OwnAppWindowFilter.isOwnAppWindow(ownerPID: helperPID, ownerName: nil, own: ownIdentity,
                                                ownProcessName: ownName, resolve: resolver([helperPID: pathOnlyHelper])),
              "helper 只查到可执行路径（同 exe）→ 自家")
    // 只凭 bundle id（路径拿不到）→ 自家
    let bundleOnlyHelper = OwnAppProcessIdentity(pid: helperPID, bundleIdentifier: ownBundle, executablePath: nil)
    tb.expect(OwnAppWindowFilter.isOwnAppWindow(ownerPID: helperPID, ownerName: nil, own: ownIdentity,
                                                ownProcessName: ownName, resolve: resolver([helperPID: bundleOnlyHelper])),
              "helper 只查到 bundle id（同 bundle）→ 自家")
    // 路径写法不同（`..` / 未标准化的相对写法）也算同一个可执行文件
    let sloppyPathHelper = OwnAppProcessIdentity(
        pid: helperPID, bundleIdentifier: nil,
        executablePath: "/Applications/tShot.app/Contents/MacOS/../MacOS/tShot")
    tb.expect(OwnAppWindowFilter.isOwnAppWindow(ownerPID: helperPID, ownerName: nil, own: ownIdentity,
                                                ownProcessName: ownName, resolve: resolver([helperPID: sloppyPathHelper])),
              "路径未标准化但指向同一文件 → 自家")
    // 本进程身份自身没有可执行路径时，仍能靠 bundle id 认出 helper
    let ownNoPath = OwnAppProcessIdentity(pid: ownPID, bundleIdentifier: ownBundle, executablePath: nil)
    tb.expect(OwnAppWindowFilter.isOwnAppWindow(ownerPID: helperPID, ownerName: nil, own: ownNoPath,
                                                ownProcessName: ownName, resolve: resolve),
              "本进程缺可执行路径时仍靠 bundle id 认出 helper")

    // 别的 App：不排除
    tb.expect(!OwnAppWindowFilter.isOwnAppWindow(ownerPID: otherPID, ownerName: "Safari", own: ownIdentity,
                                                 ownProcessName: ownName, resolve: resolve),
              "别的 App 的窗口 → 不是自家")
    // 别的 App 即使名字恰好一样（身份查得到且路径 / bundle 都不同）也不误排除
    tb.expect(!OwnAppWindowFilter.isOwnAppWindow(ownerPID: otherPID, ownerName: ownName, own: ownIdentity,
                                                 ownProcessName: ownName, resolve: resolve),
              "别的 App 与自家同名（身份不同）→ 不误排除")
    // 空 bundle id 不算同 bundle
    let ownEmptyBundle = OwnAppProcessIdentity(pid: ownPID, bundleIdentifier: "", executablePath: nil)
    let otherEmptyBundle = OwnAppProcessIdentity(pid: otherPID, bundleIdentifier: "", executablePath: nil)
    tb.expect(!OwnAppWindowFilter.isOwnAppWindow(ownerPID: otherPID, ownerName: "Safari", own: ownEmptyBundle,
                                                 ownProcessName: ownName, resolve: resolver([otherPID: otherEmptyBundle])),
              "双方 bundle id 都是空串 → 不算同 bundle")
    // 本进程没有可执行路径、bundle 不同 → 不是自家
    tb.expect(!OwnAppWindowFilter.isOwnAppWindow(ownerPID: otherPID, ownerName: "Safari", own: ownEmptyBundle,
                                                 ownProcessName: ownName, resolve: resolve),
              "路径取不到且 bundle 不同 → 不是自家")

    // 查不到 owner 身份时的名字兜底
    tb.expect(OwnAppWindowFilter.isOwnAppWindow(ownerPID: unknownPID, ownerName: ownName, own: ownIdentity,
                                                ownProcessName: ownName, resolve: { _ in nil }),
              "查不到身份 + ownerName == 应用名 → 兜底判自家")
    tb.expect(!OwnAppWindowFilter.isOwnAppWindow(ownerPID: unknownPID, ownerName: "Notes", own: ownIdentity,
                                                 ownProcessName: ownName, resolve: { _ in nil }),
              "查不到身份 + 别的应用名 → 不是自家")
    tb.expect(!OwnAppWindowFilter.isOwnAppWindow(ownerPID: unknownPID, ownerName: nil, own: ownIdentity,
                                                 ownProcessName: ownName, resolve: { _ in nil }),
              "查不到身份 + 没有名字 → 不是自家")
    tb.expect(!OwnAppWindowFilter.isOwnAppWindow(ownerPID: unknownPID, ownerName: "", own: ownIdentity,
                                                 ownProcessName: "", resolve: { _ in nil }),
              "本进程名为空时不按空名字匹配")

    // ============================================================
    // MARK: - 2) 条目版判定：isOwnAppWindow(entry:...)
    // ============================================================

    tb.expect(OwnAppWindowFilter.isOwnAppWindow(entry: entry(number: 1, pid: Int(ownPID)),
                                                own: ownIdentity, ownProcessName: ownName, resolve: resolve),
              "条目：本进程 PID → 自家")
    tb.expect(OwnAppWindowFilter.isOwnAppWindow(entry: entry(number: 2, pid: Int(helperPID), owner: ownName),
                                                own: ownIdentity, ownProcessName: ownName, resolve: resolve),
              "条目：helper 子进程 → 自家")
    tb.expect(!OwnAppWindowFilter.isOwnAppWindow(entry: entry(number: 3, pid: Int(otherPID), owner: "Safari"),
                                                 own: ownIdentity, ownProcessName: ownName, resolve: resolve),
              "条目：别的 App → 不是自家")
    tb.expect(!OwnAppWindowFilter.isOwnAppWindow(entry: entry(number: 4, owner: ownName),
                                                 own: ownIdentity, ownProcessName: ownName, resolve: resolve),
              "条目缺 owner PID → 不算自家")
    tb.expect(OwnAppWindowFilter.isOwnAppWindow(entry: entry(number: 5, pid: Int(unknownPID), owner: ownName),
                                                own: ownIdentity, ownProcessName: ownName, resolve: { _ in nil }),
              "条目：身份查不到时按 ownerName 兜底 → 自家")

    // ============================================================
    // MARK: - 3) 候选窗口列表构造：filteredWindowList
    // ============================================================

    let mixed: [[String: Any]] = [
        entry(number: 10, pid: Int(ownPID), owner: ownName),                 // 主进程自身的普通窗口
        entry(number: 11, pid: Int(helperPID), owner: ownName),              // ui-helper 的设置窗
        entry(number: 12, pid: Int(otherPID), owner: "Safari"),              // 别的 App
        entry(number: 13, pid: Int(ownPID), owner: ownName, layer: 1),       // 自家非普通层（状态栏项）
        entry(number: 14, pid: Int(otherPID), owner: "Safari", layer: 25),   // 别的 App 非普通层
        entry(number: 15, pid: Int(unknownPID), owner: "Notes")              // 名字对不上 + 身份查不到
    ]

    // includeOwnWindows == true（截图遮罩）：自家普通窗口照常保留（仍只留普通层、顺序不变）
    let all = OwnAppWindowFilter.filteredWindowList(mixed, includeOwnWindows: true, own: ownIdentity,
                                                    ownProcessName: ownName, resolve: resolve)
    tb.expectEqual(all.compactMap { $0[kCGWindowNumber as String] as? Int }, [10, 11, 12, 15],
                   "includeOwnWindows=true：自家 + 别的 App 的普通层窗口全保留，非普通层剔除")

    // includeOwnWindows == false（录屏选区 / 窗口录屏）：本进程 + helper 的窗口都剔除
    let othersOnly = OwnAppWindowFilter.filteredWindowList(mixed, includeOwnWindows: false, own: ownIdentity,
                                                           ownProcessName: ownName, resolve: resolve)
    tb.expectEqual(othersOnly.compactMap { $0[kCGWindowNumber as String] as? Int }, [12, 15],
                   "includeOwnWindows=false：本进程与 helper 的窗口都剔除，别的 App 保留")
    tb.expect(othersOnly.allSatisfy { ($0[kCGWindowLayer as String] as? Int) == 0 },
              "非普通层永远不进候选")

    // helper 身份查不到时，按 ownerName == 应用名兜底仍能剔除
    let fallback = OwnAppWindowFilter.filteredWindowList(mixed, includeOwnWindows: false, own: ownIdentity,
                                                         ownProcessName: ownName, resolve: { _ in nil })
    tb.expectEqual(fallback.compactMap { $0[kCGWindowNumber as String] as? Int }, [12, 15],
                   "身份全查不到：主进程 / helper（按应用名兜底）剔除，别的 App 保留")
    tb.expect(!fallback.contains { ($0[kCGWindowNumber as String] as? Int) == 11 },
              "兜底路径也剔掉了 ui-helper 的设置窗")

    // 空列表 / 全是自家窗口
    tb.expect(OwnAppWindowFilter.filteredWindowList([], includeOwnWindows: false, own: ownIdentity,
                                                    ownProcessName: ownName, resolve: resolve).isEmpty,
              "空窗口列表 → 空")
    tb.expect(OwnAppWindowFilter.filteredWindowList(
        [entry(number: 20, pid: Int(ownPID)), entry(number: 21, pid: Int(helperPID))],
        includeOwnWindows: false, own: ownIdentity, ownProcessName: ownName, resolve: resolve).isEmpty,
              "只有自家窗口 → 候选为空")

    // ============================================================
    // MARK: - 4) ownAppPIDs：给按 PID 集合过滤的纯逻辑入口
    // ============================================================

    let pids = OwnAppWindowFilter.ownAppPIDs(in: mixed, own: ownIdentity, ownProcessName: ownName, resolve: resolve)
    tb.expectEqual(pids, Set<pid_t>([ownPID, helperPID]),
                   "ownAppPIDs = 本进程 + helper 子进程（不含别的 App / 查不到名字对不上的进程）")
    let pidsFallback = OwnAppWindowFilter.ownAppPIDs(in: mixed, own: ownIdentity, ownProcessName: ownName,
                                                     resolve: { _ in nil })
    tb.expectEqual(pidsFallback, Set<pid_t>([ownPID, helperPID]),
                   "身份查不到时 ownAppPIDs 仍按应用名兜底认出本进程与 helper")
    tb.expect(OwnAppWindowFilter.ownAppPIDs(in: [], own: ownIdentity, ownProcessName: ownName,
                                            resolve: resolve).isEmpty,
              "空窗口列表 → 空 PID 集合")
    // 条目缺 PID 不算
    let noPID = entry(number: 30, owner: ownName)
    tb.expect(OwnAppWindowFilter.ownAppPIDs(in: [noPID], own: ownIdentity, ownProcessName: ownName,
                                            resolve: resolve).isEmpty,
              "缺 owner PID 的条目不算自家进程")

    // ============================================================
    // MARK: - 5) 与 WindowCapturePicker.candidates 的接线（窗口录屏入口同款参数）
    // ============================================================

    let screenHeight: CGFloat = 1000
    let pickerList: [[String: Any]] = [
        entry(number: 40, pid: Int(helperPID), owner: ownName, bounds: CGRect(x: 50, y: 50, width: 300, height: 200)),
        entry(number: 41, pid: Int(otherPID), owner: "Safari", bounds: CGRect(x: 100, y: 100, width: 400, height: 300))
    ]
    // includeOwnWindows=true（窗口截图）：两扇都保留
    let shotCandidates = WindowCapturePicker.candidates(from: pickerList, ownPIDs: [], ownOwnerName: nil,
                                                        primaryScreenHeight: screenHeight)
    tb.expectEqual(shotCandidates.map(\.windowID), [40, 41], "窗口截图：自家 helper 窗口也允许当候选")
    // includeOwnWindows=false（窗口录屏）：helper 的窗口被剔除，只剩 Safari
    let recordOwnPIDs = OwnAppWindowFilter.ownAppPIDs(in: pickerList, own: ownIdentity,
                                                      ownProcessName: ownName, resolve: resolver([helperPID: helperIdentity]))
    let recordCandidates = WindowCapturePicker.candidates(from: pickerList, ownPIDs: recordOwnPIDs,
                                                          ownOwnerName: ownName,
                                                          primaryScreenHeight: screenHeight)
    tb.expectEqual(recordCandidates.map(\.windowID), [41], "窗口录屏：helper 窗口剔除，只剩别的 App")
    tb.expectEqual(recordOwnPIDs, Set<pid_t>([helperPID]), "窗口录屏：ownPIDs 里含 helper 子进程 PID")

    print("✅ OwnAppWindowFilterTests \(tb.checks) 项断言全部通过")
    return tb.failures
}
