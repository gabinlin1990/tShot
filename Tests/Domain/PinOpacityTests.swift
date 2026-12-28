import Foundation
import CoreGraphics

private let tb = TestBed("PinOpacityTests.swift")

// 贴图不透明度 / 贴图列表文案 的纯逻辑单测

func runPinOpacityTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // 用独立的 UserDefaults 沙盒，别污染真实设置
    let suiteName = "tShot.tests.pinOpacity"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        print("❌ PinOpacity 无法创建测试用 UserDefaults")
        return 1
    }
    defaults.removePersistentDomain(forName: suiteName)
    defer { defaults.removePersistentDomain(forName: suiteName) }

    // ============================================================
    // MARK: - 夹取范围
    // ============================================================

    tb.expectClose(PinOpacity.clamped(1.0), 1.0, "1.0 保持不变")
    tb.expectClose(PinOpacity.clamped(0.5), 0.5, "0.5 保持不变")
    tb.expectClose(PinOpacity.clamped(1.8), 1.0, "超过 1 夹到 1")
    tb.expectClose(PinOpacity.clamped(0.05), 0.2, "低于 20% 夹到 20%")
    tb.expectClose(PinOpacity.clamped(-3), 0.2, "负数夹到 20%")
    tb.expectClose(PinOpacity.clamped(0.6666), 0.67, "只保留两位小数（抹掉浮点误差）")
    // 非有限值（NaN / ±inf）：夹到上限 100%，长时间不 trap（title 里还要 Int(...)）
    tb.expectClose(PinOpacity.clamped(.nan), 1.0, "NaN → 上限 100%")
    tb.expectClose(PinOpacity.clamped(.infinity), 1.0, "+inf → 上限 100%")
    tb.expectClose(PinOpacity.clamped(-CGFloat.infinity), 1.0, "-inf → 上限 100%")
    tb.expectClose(PinOpacity.stepped(from: CGFloat.nan, levels: -1), 0.9, "NaN 起手按 [ → 90%")
    tb.expectEqual(PinOpacity.title(for: .nan), "100%", "NaN 的百分比文案不 trap")

    // ============================================================
    // MARK: - [ / ] 逐级步进（10% 一档，夹在 20%~100%）
    // ============================================================

    tb.expectClose(PinOpacity.stepped(from: 1.0, levels: -1), 0.9, "100% 降一档 → 90%")
    tb.expectClose(PinOpacity.stepped(from: 0.5, levels: -1), 0.4, "50% 降一档 → 40%")
    tb.expectClose(PinOpacity.stepped(from: 0.5, levels: 1), 0.6, "50% 升一档 → 60%")
    tb.expectClose(PinOpacity.stepped(from: 0.3, levels: -1), 0.2, "30% 降一档 → 20%")
    tb.expectClose(PinOpacity.stepped(from: 0.2, levels: -1), 0.2, "已在 20% 再降也不动")
    tb.expectClose(PinOpacity.stepped(from: 1.0, levels: 1), 1.0, "已在 100% 再升也不动")
    tb.expectClose(PinOpacity.stepped(from: 0.25, levels: -1), 0.2, "25% 降一档被夹到 20%（不是 15%）")
    tb.expectClose(PinOpacity.stepped(from: 0.5, levels: -10), 0.2, "连降十档夹在 20%")
    tb.expectClose(PinOpacity.stepped(from: 0.5, levels: 0), 0.5, "不动就是原值")
    // 连按 5 次 ] 从 50% 到 100%，再按 3 次 [ 回到 70%
    var value: CGFloat = 0.5
    for _ in 0..<5 { value = PinOpacity.stepped(from: value, levels: 1) }
    tb.expectClose(value, 1.0, "连升五档到 100%")
    for _ in 0..<3 { value = PinOpacity.stepped(from: value, levels: -1) }
    tb.expectClose(value, 0.7, "再降三档回到 70%（没有浮点误差累积）")

    // ============================================================
    // MARK: - 档位 / 文案
    // ============================================================

    tb.expectEqual(PinOpacity.presets, [1.0, 0.75, 0.5, 0.25], "右键菜单预设档位 100/75/50/25")
    tb.expect(PinOpacity.matches(1.0, preset: 1.0), "100% 命中 100% 档")
    tb.expect(PinOpacity.matches(0.75, preset: 0.75), "75% 命中 75% 档")
    tb.expect(PinOpacity.matches(0.7501, preset: 0.75), "浮点误差内仍算命中")
    tb.expect(!PinOpacity.matches(0.9, preset: 0.75), "90% 不命中 75% 档")
    tb.expectEqual(PinOpacity.title(for: 1.0), "100%", "文案 100%")
    tb.expectEqual(PinOpacity.title(for: 0.75), "75%", "文案 75%")
    tb.expectEqual(PinOpacity.title(for: 0.07), "20%", "文案也夹过范围")

    // ============================================================
    // MARK: - 持久化（记住最后一张贴图的不透明度）
    // ============================================================

    tb.expectEqual(PinOpacity.defaultsKey, "tShot.pin.opacity", "UserDefaults 键名固定")
    tb.expectClose(PinOpacity.load(from: defaults), 1.0, "没存过 → 默认 100%")

    PinOpacity.save(0.6, to: defaults)
    tb.expectClose(PinOpacity.load(from: defaults), 0.6, "存了 60% 能读回")

    PinOpacity.save(0.75, to: defaults)
    tb.expectClose(PinOpacity.load(from: defaults), 0.75, "新贴图沿用最后一张的 75%")

    PinOpacity.save(9, to: defaults)
    tb.expectClose(defaults.double(forKey: PinOpacity.defaultsKey), 1.0, "存越界值也先夹取")
    tb.expectClose(PinOpacity.load(from: defaults), 1.0, "读回仍是合法的 100%")

    defaults.set(0.01, forKey: PinOpacity.defaultsKey)
    tb.expectClose(PinOpacity.load(from: defaults), 0.2, "盘上是过小的旧值 → 读出来夹到 20%")

    defaults.set(0.0, forKey: PinOpacity.defaultsKey)
    tb.expectClose(PinOpacity.load(from: defaults), 1.0, "盘上是 0（坏数据）→ 退回 100%")

    PinOpacity.clear(defaults)
    tb.expect(defaults.object(forKey: PinOpacity.defaultsKey) == nil, "clear 真的删掉了键")
    tb.expectClose(PinOpacity.load(from: defaults), 1.0, "清掉后读回 100%")

    // ============================================================
    // MARK: - 贴图列表条目文案
    // ============================================================

    let summary = PinSummary(id: 7, index: 1, pointSize: CGSize(width: 420, height: 310),
                             pixelSize: CGSize(width: 840, height: 620),
                             frame: CGRect(x: 1100, y: 200, width: 420, height: 310),
                             isClickThrough: false, opacity: 1.0)
    tb.expectEqual(summary.title, "#1 420×310 · (1100, 200)", "条目文案：序号 + 尺寸 + 位置")
    tb.expect(summary.title.hasPrefix("#1 420×310"), "条目文案以 #序号 尺寸 开头")

    let clickThrough = PinSummary(id: 8, index: 2, pointSize: CGSize(width: 100.4, height: 60.6),
                                  pixelSize: CGSize(width: 200, height: 120),
                                  frame: CGRect(x: -20.2, y: 0, width: 100.4, height: 60.6),
                                  isClickThrough: true, opacity: 0.5)
    tb.expect(clickThrough.title.hasPrefix("#2 100×61 · (-20, 0)"), "条目文案：浮点尺寸四舍五入、负坐标保留")
    tb.expect(clickThrough.title != summary.title, "穿透中的条目文案与普通条目不同")
    tb.expect(clickThrough != summary, "PinSummary 相等性按值比较")

    if tb.failures == 0 {
        print("✅ PinOpacity / PinSummary \(tb.checks) 项断言全部通过")
    } else {
        print("❌ PinOpacity / PinSummary \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
