import CoreGraphics
import Foundation

private let tb = TestBed("WindowCapturePickerTests.swift")

// WindowCapturePicker 单测：CGWindowList 条目过滤 / Quartz→Cocoa 坐标翻转 / 鼠标点下最前面窗口选择

/// 造一条 CGWindowListCopyWindowInfo 风格的条目（bounds 用 Quartz 全局坐标）
private func wcpInfo(number: Int = 1,
                     pid: Int = 500,
                     owner: String = "Safari",
                     layer: Int = 0,
                     alpha: Double = 1,
                     onScreen: Bool? = true,
                     bounds: CGRect? = CGRect(x: 100, y: 50, width: 300, height: 200)) -> [String: Any] {
    var info: [String: Any] = [
        kCGWindowNumber as String: number,
        kCGWindowOwnerPID as String: pid,
        kCGWindowOwnerName as String: owner,
        kCGWindowLayer as String: layer,
        kCGWindowAlpha as String: alpha
    ]
    if let onScreen {
        info[kCGWindowIsOnscreen as String] = onScreen
    }
    if let bounds {
        info[kCGWindowBounds as String] = [
            "X": bounds.minX,
            "Y": bounds.minY,
            "Width": bounds.width,
            "Height": bounds.height
        ]
    }
    return info
}

func runWindowCapturePickerTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: - 1) candidates：过滤 + 坐标翻转 + 顺序
    // ============================================================

    let primaryHeight: CGFloat = 1000

    // bounds Quartz(100, 50, 300×200) → Cocoa y = 1000 - (50 + 200) = 750
    let single = WindowCapturePicker.candidates(
        from: [wcpInfo(number: 42, bounds: CGRect(x: 100, y: 50, width: 300, height: 200))],
        ownPIDs: [999],
        primaryScreenHeight: primaryHeight
    )
    tb.expectEqual(single.count, 1, "普通可见窗口 → 1 个候选")
    tb.expectEqual(single.first?.windowID, 42, "窗口号原样保留")
    tb.expectEqual(single.first?.frame, CGRect(x: 100, y: 750, width: 300, height: 200),
                  "Quartz → Cocoa 坐标翻转（主屏高度 - (Y + 高度)）")
    tb.expectEqual(single.first?.obscures, true, "alpha 1.0 → 不透明（构成遮挡）")

    // 调用方传空 ownPIDs / ownOwnerName（窗口截图允许截自家普通窗口：设置 / 历史等）
    let ownAllowed = WindowCapturePicker.candidates(
        from: [wcpInfo(number: 50, pid: 999, owner: "tShot", bounds: CGRect(x: 10, y: 10, width: 200, height: 100))],
        ownPIDs: [],
        ownOwnerName: nil,
        primaryScreenHeight: primaryHeight
    )
    tb.expectEqual(ownAllowed.map(\.windowID), [50], "调用方不排自家进程时，自家普通窗口保留为候选")

    // 各类该被过滤掉的条目
    let noisy: [[String: Any]] = [
        wcpInfo(number: 1, layer: 1),                              // 非普通层（菜单栏 / Dock）
        wcpInfo(number: 2, layer: -1),                             // 负层（桌面）
        wcpInfo(number: 3, pid: 999),                              // 本 App 进程
        wcpInfo(number: 4, owner: "tShot"),                        // 本 App 进程名
        wcpInfo(number: 5, alpha: 0),                              // 全透明
        wcpInfo(number: 6, alpha: 0.005),                          // alpha ≤ 0.01（不可见）
        wcpInfo(number: 7, onScreen: false),                       // 不在屏上
        wcpInfo(number: 8, bounds: CGRect(x: 0, y: 0, width: 1, height: 100)),   // 宽 ≤ 1
        wcpInfo(number: 9, bounds: CGRect(x: 0, y: 0, width: 100, height: 1)),   // 高 ≤ 1
        wcpInfo(number: 10, bounds: CGRect(x: 0, y: 0, width: 0, height: 0)),    // 空 bounds
        wcpInfo(number: 11, bounds: nil),                          // 缺 bounds
        wcpInfo(number: 12, alpha: 0.01)                           // 正好等于阈值（不算可见）
    ]
    let filtered = WindowCapturePicker.candidates(
        from: noisy + [wcpInfo(number: 13, owner: "Notes", alpha: 0.9)],
        ownPIDs: [999],
        ownOwnerName: "tShot",
        primaryScreenHeight: primaryHeight
    )
    tb.expectEqual(filtered.map(\.windowID), [13], "只有普通可见窗口留下（其余全被过滤）")
    tb.expectEqual(filtered.first?.obscures, true, "alpha 0.9 → 不透明")

    // 半透明窗口保留但不算遮挡；缺省 alpha / onScreen 按「可见 / 不透明」
    var noAlpha = wcpInfo(number: 20)
    noAlpha.removeValue(forKey: kCGWindowAlpha as String)
    noAlpha.removeValue(forKey: kCGWindowIsOnscreen as String)
    let defaults = WindowCapturePicker.candidates(
        from: [noAlpha, wcpInfo(number: 21, alpha: 0.5)], ownPIDs: [],
        primaryScreenHeight: primaryHeight
    )
    tb.expectEqual(defaults.map(\.windowID), [20, 21], "缺 alpha / onScreen 的条目按可见保留")
    tb.expectEqual(defaults[0].obscures, true, "缺 alpha → 默认 1（不透明）")
    tb.expectEqual(defaults[1].obscures, false, "alpha 0.5 → 半透明（不遮挡）")

    // 前 → 后顺序原样保留
    let ordered = WindowCapturePicker.candidates(
        from: [wcpInfo(number: 100), wcpInfo(number: 101), wcpInfo(number: 102)],
        ownPIDs: [],
        primaryScreenHeight: primaryHeight
    )
    tb.expectEqual(ordered.map(\.windowID), [100, 101, 102], "候选保持前 → 后顺序")

    // 窗口号非法（负数 / 超出 UInt32）不崩，直接跳过
    let invalidNumbers = WindowCapturePicker.candidates(
        from: [wcpInfo(number: -5), wcpInfo(number: 1), wcpInfo(number: 9_999_999_999)],
        ownPIDs: [],
        primaryScreenHeight: primaryHeight
    )
    tb.expectEqual(invalidNumbers.map(\.windowID), [1], "非法窗口号跳过，合法条目保留")

    // ============================================================
    // MARK: - 2) topmostWindow：按鼠标点从前 → 后取第一个命中的
    // ============================================================

    let screen = CGRect(x: 0, y: 0, width: 1000, height: 1000)
    let front = WindowCapturePicker.Candidate(windowID: 1, frame: CGRect(x: 100, y: 600, width: 200, height: 200),
                                             obscures: true)
    let back = WindowCapturePicker.Candidate(windowID: 2, frame: CGRect(x: 0, y: 0, width: 1000, height: 1000),
                                            obscures: true)
    let orderedCandidates = [front, back]

    // 点在前面窗口里 → 前面那个（哪怕后面的大窗口也包含该点）
    tb.expectEqual(WindowCapturePicker.topmostWindow(at: CGPoint(x: 150, y: 650),
                                                      in: orderedCandidates, on: screen)?.windowID, 1,
                   "点落在前窗 → 选前窗")
    // 只落在后面窗口里 → 后面那个
    tb.expectEqual(WindowCapturePicker.topmostWindow(at: CGPoint(x: 500, y: 500),
                                                      in: orderedCandidates, on: screen)?.windowID, 2,
                   "点只落在后窗 → 选后窗")
    // 都没命中 → nil
    tb.expect(WindowCapturePicker.topmostWindow(at: CGPoint(x: 900, y: 50),
                                                 in: [front], on: screen) == nil,
              "没有窗口包含该点 → nil")
    tb.expect(WindowCapturePicker.topmostWindow(at: .zero, in: [], on: screen) == nil, "空候选 → nil")

    // 点在屏幕外 → nil（即使窗口 frame 包含它）
    let outside = WindowCapturePicker.Candidate(windowID: 3, frame: CGRect(x: -300, y: -300, width: 600, height: 600),
                                                obscures: true)
    tb.expect(WindowCapturePicker.topmostWindow(at: CGPoint(x: -100, y: -100),
                                                in: [outside], on: screen) == nil,
              "点在屏幕外 → nil")

    // 窗口不在本屏（与屏幕无交集）→ 不参与
    let otherScreenWindow = WindowCapturePicker.Candidate(
        windowID: 4, frame: CGRect(x: 1200, y: 0, width: 400, height: 400), obscures: true
    )
    tb.expect(WindowCapturePicker.topmostWindow(at: CGPoint(x: 1300, y: 100),
                                                in: [otherScreenWindow], on: screen) == nil,
              "窗口不在目标屏 → nil")

    // 半透明前窗仍算最前面（只是不遮挡后面的候选）
    let translucentFront = WindowCapturePicker.Candidate(
        windowID: 5, frame: CGRect(x: 100, y: 600, width: 200, height: 200), obscures: false
    )
    tb.expectEqual(WindowCapturePicker.topmostWindow(at: CGPoint(x: 150, y: 650),
                                                      in: [translucentFront, back], on: screen)?.windowID, 5,
                   "半透明前窗命中该点 → 仍选前窗")

    // 被前面不透明窗口完全盖住的候选不参与（遮挡剔除思路）
    let covered = WindowCapturePicker.Candidate(windowID: 6, frame: CGRect(x: 100, y: 600, width: 200, height: 200),
                                                obscures: true)
    // covered 与 front 同框且在其后 → 点在框内时仍然返回 front（前面的那个），covered 永远选不到
    tb.expectEqual(WindowCapturePicker.topmostWindow(at: CGPoint(x: 150, y: 650),
                                                      in: [front, covered], on: screen)?.windowID, 1,
                   "同框完全覆盖 → 被盖住的那个不会选到")
    // 前面的不透明窗口只盖住一部分、点在未被盖住的区域 → 仍能命中后面的窗口
    let partialFront = WindowCapturePicker.Candidate(windowID: 7, frame: CGRect(x: 0, y: 800, width: 1000, height: 200),
                                                     obscures: true)
    let partialBack = WindowCapturePicker.Candidate(windowID: 8, frame: CGRect(x: 0, y: 700, width: 1000, height: 150),
                                                    obscures: true)
    tb.expectEqual(WindowCapturePicker.topmostWindow(at: CGPoint(x: 500, y: 720),
                                                      in: [partialFront, partialBack], on: screen)?.windowID, 8,
                   "部分遮挡：点在未被盖住的部分 → 命中后窗")

    // ============================================================
    // MARK: - 3) screenIndex：鼠标点落在哪块屏
    // ============================================================

    let screenFrames = [
        CGRect(x: 0, y: 0, width: 1000, height: 1000),
        CGRect(x: 1000, y: 0, width: 800, height: 600)
    ]
    tb.expectEqual(WindowCapturePicker.screenIndex(containing: CGPoint(x: 100, y: 100), in: screenFrames), 0,
                   "主屏内 → 下标 0")
    tb.expectEqual(WindowCapturePicker.screenIndex(containing: CGPoint(x: 1200, y: 100), in: screenFrames), 1,
                   "副屏内 → 下标 1")
    tb.expect(WindowCapturePicker.screenIndex(containing: CGPoint(x: 1200, y: 900), in: screenFrames) == nil,
              "不在任何屏内 → nil")

    if tb.failures == 0 {
        print("✅ WindowCapturePicker \(tb.checks) 项断言全部通过")
    } else {
        print("❌ WindowCapturePicker \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
