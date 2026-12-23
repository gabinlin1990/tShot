import CoreGraphics

/// 「截取鼠标下的窗口」的纯逻辑（可单测）：
/// 1. 把 `CGWindowListCopyWindowInfo` 的原始条目（按前 → 后顺序）过滤成「可见普通窗口」候选；
/// 2. 按鼠标位置挑出最前面的那个窗口（被前面不透明窗口完全盖住的按 `SelectionSnap.visibleWindows` 剔除）。
///
/// 坐标统一用 Cocoa 全局屏幕坐标（左下原点、点）；CGWindowList 给的是 Quartz 全局坐标
/// （主屏左上原点、y 向下），按主屏高度翻 y 换算过来（与 `WindowCandidateProvider` 同一口径）。
enum WindowCapturePicker {
    /// 一个候选窗口：窗口号 + 全局 frame（Cocoa 点）
    struct Candidate: Equatable {
        let windowID: CGWindowID
        let frame: CGRect
        /// alpha ≥ 0.9：算作能把后面窗口完全盖住的不透明窗口（半透明 / 淡出中的窗口不算遮挡）
        let obscures: Bool
    }

    /// 普通窗口层（`kCGWindowLayer == 0`）：桌面 / Dock / 菜单栏等其它层不算
    static let normalLayer = 0
    /// 低于这个 alpha 视为不可见
    static let minimumAlpha = 0.01
    /// 达到这个 alpha 视为不透明（构成遮挡）
    static let obscuringAlpha = 0.9

    /// 原始窗口条目（前 → 后）→ 可见普通窗口候选（保持前 → 后顺序）。
    /// 过滤：非普通层（layer != 0）、本 App（同 PID / 同名）、alpha ≤ 0.01、不在屏上、bounds 无效。
    /// - Parameters:
    ///   - windowList: `CGWindowListCopyWindowInfo` 的结果（前 → 后）
    ///   - ownPIDs: 本 App 的进程号集合（进程号 + 同 bundle id 的其它进程）
    ///   - ownOwnerName: 本 App 的进程名（`kCGWindowOwnerName`，兜底过滤同 App 窗口）
    ///   - primaryScreenHeight: 主屏高度（Quartz → Cocoa 的 y 翻转基准，点）
    static func candidates(from windowList: [[String: Any]],
                           ownPIDs: Set<Int32>,
                           ownOwnerName: String? = nil,
                           primaryScreenHeight: CGFloat) -> [Candidate] {
        var result: [Candidate] = []
        for info in windowList {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == normalLayer else { continue }
            if let pid = info[kCGWindowOwnerPID as String] as? Int, ownPIDs.contains(Int32(pid)) { continue }
            if let ownOwnerName,
               let owner = info[kCGWindowOwnerName as String] as? String, owner == ownOwnerName { continue }
            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
            if alpha <= minimumAlpha { continue }
            if let onScreen = info[kCGWindowIsOnscreen as String] as? Bool, !onScreen { continue }
            guard let rawNumber = info[kCGWindowNumber as String] as? Int,
                  let windowID = CGWindowID(exactly: rawNumber) else { continue }
            guard let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let quartz = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  quartz.width.isFinite, quartz.height.isFinite,
                  quartz.width > 1, quartz.height > 1 else { continue }

            // Quartz 全局坐标（主屏左上角原点、y 向下）→ Cocoa 全局坐标（主屏左下角原点、y 向上）
            let cocoa = CGRect(x: quartz.minX, y: primaryScreenHeight - quartz.maxY,
                               width: quartz.width, height: quartz.height)
            result.append(Candidate(windowID: windowID, frame: cocoa,
                                    obscures: alpha >= obscuringAlpha))
        }
        return result
    }

    /// 鼠标点下最前面的可见普通窗口：点在屏内、窗口与该屏有交集、窗口 frame 包含该点。
    /// 遮挡过滤沿用 `SelectionSnap.visibleWindows`（被前面不透明窗口完全盖住的窗口不算候选），
    /// 再按前 → 后顺序取第一个命中的；没命中 → nil。
    static func topmostWindow(at point: CGPoint,
                              in candidates: [Candidate],
                              on screenFrame: CGRect) -> Candidate? {
        guard screenFrame.contains(point) else { return nil }
        let onScreen = candidates.filter { $0.frame.intersects(screenFrame) }
        let visibleFrames = SelectionSnap.visibleWindows(from: onScreen.map {
            SelectionSnap.OrderedWindow(frame: $0.frame, obscures: $0.obscures)
        })
        guard let hit = SelectionSnap.topmostWindow(at: point, in: visibleFrames) else { return nil }
        return onScreen.first { $0.frame == hit }
    }

    /// 鼠标点所在的屏幕下标（按传入屏幕顺序找第一个包含该点的）；都不包含 → nil
    static func screenIndex(containing point: CGPoint, in screenFrames: [CGRect]) -> Int? {
        screenFrames.firstIndex { $0.contains(point) }
    }
}
