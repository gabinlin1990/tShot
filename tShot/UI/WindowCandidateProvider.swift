import Cocoa

/// 屏幕上的候选窗口（吸附 + 悬停高亮 + 多窗口点选的数据源）。
/// 用 `CGWindowListCopyWindowInfo` 读 onscreen 窗口列表：只要 frame（不读窗口标题，所以除了截图本身的
/// 屏幕录制权限之外不需要额外授权）。坐标统一换算成遮罩视图坐标（y 向上）。
enum WindowCandidateProvider {
    /// 一个候选窗口：窗口号 + 完整全局 frame + 与当前屏相交的可见部分（全局 / 视图坐标）
    struct WindowCandidate: Equatable {
        /// `CGWindowList` / `SCWindow` 的窗口号（多窗口截图按它抓完整窗口）
        let windowID: CGWindowID
        /// 完整窗口 frame（全局 Cocoa 点，未裁剪）
        let fullGlobalFrame: CGRect
        /// 与当前屏（遮罩视图 bounds）相交后的可见部分（全局 Cocoa 点）
        let globalFrame: CGRect
        /// 可见部分在遮罩视图里的坐标（y 向上）
        let viewFrame: CGRect
    }

    /// 读取候选窗口（前 → 后顺序），过滤掉：
    /// - 自己 App 的窗口（仅 `includeOwnWindows == false` 时；截图遮罩里自家普通窗口已入画，也要能吸附 / 高亮；
    ///   录屏选区冻结图里没有自家窗口，所以传 false）
    /// - 桌面、Dock、菜单栏等非普通层（`kCGWindowLayer != 0`；遮罩 / 浮窗 / 状态栏项都在非 0 层，自动排除）
    /// - 不在屏上 / 全透明 / 尺寸无效的窗口
    /// - 与当前屏幕不相交的窗口（其它屏上的）
    /// - 被前面的不透明窗口完全盖住的窗口（CGWindowList 按前→后返回，交给 `SelectionSnap.visibleWindows` 扣）
    static func candidateWindows(in view: NSView, includeOwnWindows: Bool = true) -> [WindowCandidate] {
        guard let window = view.window else { return [] }
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundle = Bundle.main.bundleIdentifier
        let primaryHeight = primaryScreenHeight()
        let viewBounds = view.bounds
        var ordered: [(candidate: WindowCandidate, obscures: Bool)] = []

        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            if !includeOwnWindows {
                if let pid = info[kCGWindowOwnerPID as String] as? Int, pid_t(pid) == ownPID { continue }
                if let owner = info[kCGWindowOwnerName as String] as? String, owner == ownBundle { continue }
            }
            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
            if alpha <= 0.01 { continue }
            if let onScreen = info[kCGWindowIsOnscreen as String] as? Bool, !onScreen { continue }
            guard let rawNumber = info[kCGWindowNumber as String] as? Int,
                  let windowID = CGWindowID(exactly: rawNumber) else { continue }
            guard let boundsDictionary = info[kCGWindowBounds as String] as? [String: Any],
                  let quartz = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary),
                  quartz.width > 1, quartz.height > 1 else { continue }

            // Quartz 全局坐标（主屏左上角原点、y 向下）→ Cocoa 全局坐标（主屏左下角原点、y 向上）
            let cocoa = CGRect(x: quartz.minX, y: primaryHeight - quartz.maxY,
                               width: quartz.width, height: quartz.height)
            let viewRect = view.convert(window.convertFromScreen(cocoa), from: nil)
            let clipped = viewRect.intersection(viewBounds)
            guard !clipped.isNull, clipped.width > 1, clipped.height > 1 else { continue }
            // 裁剪到本屏后的可见部分 → 全局 Cocoa 坐标（多窗口截图画布 / 摆放用）
            let clippedGlobal = window.convertToScreen(view.convert(clipped, to: nil))
            let candidate = WindowCandidate(windowID: windowID, fullGlobalFrame: cocoa,
                                            globalFrame: clippedGlobal, viewFrame: clipped)
            // 只有足够不透明的窗口才算「盖住」后面的窗口（淡出 / 半透明的不算遮挡）
            ordered.append((candidate, alpha >= 0.9))
        }

        // 可见性过滤（保持前 → 后顺序与窗口号）：被前面不透明窗口完全盖住的窗口不再作为候选
        let visible = SelectionSnap.visibleWindows(from: ordered.map {
            SelectionSnap.OrderedWindow(frame: $0.candidate.viewFrame, obscures: $0.obscures)
        })
        var result: [WindowCandidate] = []
        var next = 0
        for item in ordered where next < visible.count {
            if item.candidate.viewFrame == visible[next] {
                result.append(item.candidate)
                next += 1
            }
        }
        return result
    }

    /// 读取候选窗口 frame（`view` 的坐标系）——吸附 / 悬停高亮的旧入口
    static func candidateFrames(in view: NSView, includeOwnWindows: Bool = true) -> [CGRect] {
        candidateWindows(in: view, includeOwnWindows: includeOwnWindows).map(\.viewFrame)
    }

    /// 光标下最"贴合"的候选窗口：包含该点且面积最小的那个（光标落在小窗口里就高亮小窗口，不越级到大窗口）
    static func topmostFrame(at point: CGPoint, in frames: [CGRect]) -> CGRect? {
        SelectionSnap.topmostWindow(at: point, in: frames)
    }

    /// 光标下最前面的可见普通窗口（窗口截图 / 窗口录屏入口用）：窗口号 + 全局 frame（Cocoa 坐标、点）。
    /// 过滤与遮挡剔除的纯逻辑在 `WindowCapturePicker`（有单测），这里只负责读窗口列表 / 屏信息。
    /// `includeOwnWindows` 默认 true（窗口截图允许截自家窗口）；窗口录屏必须传 false：
    /// 录屏流会排除自家 App 的全部窗口，选到自家窗口只会录到背后内容。
    static func topmostWindow(at point: CGPoint, includeOwnWindows: Bool = true) -> WindowCapturePicker.Candidate? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }

        // 自家普通窗口（层 0：设置 / 历史 / 更新说明 / OCR 结果等）也允许被窗口截图——自己的界面也要能截自己；
        // 遮罩 / 浮窗 / 状态栏项都是非 0 层，仍由 WindowCapturePicker 的 layer 过滤排除。
        let candidates = WindowCapturePicker.candidates(
            from: list,
            ownPIDs: includeOwnWindows ? [] : [ProcessInfo.processInfo.processIdentifier],
            ownOwnerName: nil,
            primaryScreenHeight: primaryScreenHeight()
        )
        let screenFrames = NSScreen.screens.map(\.frame)
        let screenFrame: CGRect
        if let index = WindowCapturePicker.screenIndex(containing: point, in: screenFrames) {
            screenFrame = screenFrames[index]
        } else {
            screenFrame = NSScreen.main?.frame ?? screenFrames.first ?? .zero
        }
        return WindowCapturePicker.topmostWindow(at: point, in: candidates, on: screenFrame)
    }

    /// 主屏高度：Cocoa 全局坐标的 y 基准（主屏左下角是原点）
    private static func primaryScreenHeight() -> CGFloat {
        let primary = NSScreen.screens.first { $0.frame.origin == .zero } ?? NSScreen.screens.first
        return primary?.frame.height ?? 0
    }
}
