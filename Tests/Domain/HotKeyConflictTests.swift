import Carbon.HIToolbox
import Cocoa

// 快捷键冲突检测单测（HotKeyConflict）：录制到的新组合是否与别的槽位撞车
private var hcFailures = 0
private var hcChecks = 0

private func hcExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    hcChecks += 1
    if !condition {
        hcFailures += 1
        print("  ✗ HotKeyConflictTests.swift:\(line)  \(message)")
    }
}

private func hcExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    hcExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

func runHotKeyConflictTests() -> Int {
    hcFailures = 0
    hcChecks = 0

    let optCmd = UInt32(optionKey | cmdKey)
    let capture = HotKeyConfig(keyCode: UInt32(kVK_ANSI_A), modifiers: optCmd)
    let fullScreen = HotKeyConfig(keyCode: UInt32(kVK_ANSI_F), modifiers: optCmd)
    let window = HotKeyConfig(keyCode: UInt32(kVK_ANSI_W), modifiers: optCmd)
    let recording = HotKeyConfig(keyCode: UInt32(kVK_ANSI_R), modifiers: optCmd)
    let pin = HotKeyConfig(keyCode: UInt32(kVK_ANSI_P), modifiers: optCmd)
    let history = HotKeyConfig(keyCode: UInt32(kVK_ANSI_H), modifiers: optCmd)
    let ocr = HotKeyConfig(keyCode: UInt32(kVK_ANSI_O), modifiers: optCmd)
    let colorPicker = HotKeyConfig(keyCode: UInt32(kVK_ANSI_C), modifiers: optCmd)
    let all: [HotKeySlot: HotKeyConfig] = [
        .capture: capture,
        .fullScreen: fullScreen,
        .window: window,
        .recording: recording,
        .pin: pin,
        .history: history,
        .ocr: ocr,
        .colorPicker: colorPicker
    ]

    // ============================================================
    // MARK: - 1) same：键码 + 有效修饰键相同才算同一个组合
    // ============================================================

    hcExpect(HotKeyConflict.same(capture, capture), "同一个配置 → 相同")
    hcExpect(!HotKeyConflict.same(capture, recording), "键码不同 → 不同")
    hcExpect(!HotKeyConflict.same(capture, HotKeyConfig(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(cmdKey))),
             "修饰键不同（⌥⌘ vs ⌘）→ 不同")
    // 有效修饰键之外的位不算差异
    let captureWithExtraBits = HotKeyConfig(keyCode: capture.keyCode, modifiers: capture.modifiers | UInt32(1 << 20))
    hcExpect(HotKeyConflict.same(capture, captureWithExtraBits), "无关修饰位不参与比较")

    // ============================================================
    // MARK: - 2) check：与其它槽位撞车 → 返回那个槽位
    // ============================================================

    hcExpect(HotKeyConflict.check(candidate: recording, slot: .capture, all: all) == .recording,
             "截图槽位录到录屏的组合 → 冲突在录屏")
    hcExpect(HotKeyConflict.check(candidate: pin, slot: .capture, all: all) == .pin,
             "截图槽位录到贴图的组合 → 冲突在贴图")
    hcExpect(HotKeyConflict.check(candidate: capture, slot: .recording, all: all) == .capture,
             "录屏槽位录到截图的组合 → 冲突在截图")
    hcExpect(HotKeyConflict.check(candidate: pin, slot: .recording, all: all) == .pin,
             "录屏槽位录到贴图的组合 → 冲突在贴图")
    hcExpect(HotKeyConflict.check(candidate: capture, slot: .pin, all: all) == .capture,
             "贴图槽位录到截图的组合 → 冲突在截图")
    hcExpect(HotKeyConflict.check(candidate: recording, slot: .pin, all: all) == .recording,
             "贴图槽位录到录屏的组合 → 冲突在录屏")
    hcExpect(HotKeyConflict.check(candidate: history, slot: .capture, all: all) == .history,
             "截图槽位录到历史截图的组合 → 冲突在历史截图")
    hcExpect(HotKeyConflict.check(candidate: ocr, slot: .history, all: all) == .ocr,
             "历史截图槽位录到 OCR 的组合 → 冲突在 OCR")
    hcExpect(HotKeyConflict.check(candidate: pin, slot: .ocr, all: all) == .pin,
             "OCR 槽位录到贴图的组合 → 冲突在贴图")
    hcExpect(HotKeyConflict.check(candidate: fullScreen, slot: .window, all: all) == .fullScreen,
             "窗口截图槽位录到全屏截图的组合 → 冲突在全屏截图")
    hcExpect(HotKeyConflict.check(candidate: window, slot: .fullScreen, all: all) == .window,
             "全屏截图槽位录到窗口截图的组合 → 冲突在窗口截图")
    hcExpect(HotKeyConflict.check(candidate: fullScreen, slot: .capture, all: all) == .fullScreen,
             "截图槽位录到全屏截图的组合 → 冲突在全屏截图")
    hcExpect(HotKeyConflict.check(candidate: capture, slot: .window, all: all) == .capture,
             "窗口截图槽位录到截图的组合 → 冲突在截图")
    hcExpect(HotKeyConflict.check(candidate: colorPicker, slot: .capture, all: all) == .colorPicker,
             "截图槽位录到取色的组合 → 冲突在取色")
    hcExpect(HotKeyConflict.check(candidate: capture, slot: .colorPicker, all: all) == .capture,
             "取色槽位录到截图的组合 → 冲突在截图")
    hcExpect(HotKeyConflict.check(candidate: ocr, slot: .colorPicker, all: all) == .ocr,
             "取色槽位录到 OCR 的组合 → 冲突在 OCR")

    // 全新组合 → 不冲突
    let fresh = HotKeyConfig(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(controlKey | shiftKey))
    hcExpect(HotKeyConflict.check(candidate: fresh, slot: .capture, all: all) == nil, "全新组合 → 不冲突")
    for slot in HotKeySlot.allCases {
        hcExpect(HotKeyConflict.check(candidate: fresh, slot: slot, all: all) == nil,
                 "全新组合在 \(slot.rawValue) 槽位都不冲突")
    }

    // 改自己不算冲突（同槽位重复保存原值）
    hcExpect(HotKeyConflict.check(candidate: capture, slot: .capture, all: all) == nil,
             "截图上再次录到截图原值 → 不算冲突")
    hcExpect(HotKeyConflict.check(candidate: fullScreen, slot: .fullScreen, all: all) == nil,
             "全屏截图上再次录到全屏原值 → 不算冲突")
    hcExpect(HotKeyConflict.check(candidate: window, slot: .window, all: all) == nil,
             "窗口截图上再次录到窗口原值 → 不算冲突")
    hcExpect(HotKeyConflict.check(candidate: recording, slot: .recording, all: all) == nil,
             "录屏上再次录到录屏原值 → 不算冲突")
    hcExpect(HotKeyConflict.check(candidate: pin, slot: .pin, all: all) == nil,
             "贴图上再次录到贴图原值 → 不算冲突")
    hcExpect(HotKeyConflict.check(candidate: history, slot: .history, all: all) == nil,
             "历史截图上再次录到历史截图原值 → 不算冲突")
    hcExpect(HotKeyConflict.check(candidate: ocr, slot: .ocr, all: all) == nil,
             "OCR 上再次录到 OCR 原值 → 不算冲突")
    hcExpect(HotKeyConflict.check(candidate: colorPicker, slot: .colorPicker, all: all) == nil,
             "取色上再次录到取色原值 → 不算冲突")

    // 不合规的候选（没带 ⌘/⌥/⌃）不归这里管 → 不报冲突（由 isValid 拦）
    let invalid = HotKeyConfig(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(shiftKey))
    hcExpect(!invalid.isValid, "只按 ⇧ 不算合规快捷键")
    hcExpect(HotKeyConflict.check(candidate: invalid, slot: .recording, all: all) == nil,
             "不合规候选 → 冲突检测不拦（交给 isValid）")

    // 缺失某个槽位的配置 → 跳过（不崩）
    hcExpect(HotKeyConflict.check(candidate: recording, slot: .capture, all: [.recording: recording]) == .recording,
             "只有冲突槽位在表里 → 也能查出来")
    hcExpect(HotKeyConflict.check(candidate: fresh, slot: .capture, all: [:]) == nil, "空表 → 不冲突")

    // ============================================================
    // MARK: - 3) duplicates：全部槽位两两配对检查
    // ============================================================

    hcExpectEqual(HotKeyConflict.duplicates(in: all).count, 0, "默认八槽位互不冲突")
    let clashing: [HotKeySlot: HotKeyConfig] = [.capture: capture, .recording: capture, .pin: pin]
    let pairs = HotKeyConflict.duplicates(in: clashing)
    hcExpectEqual(pairs.count, 1, "截图与录屏撞车 → 1 对重复")
    hcExpect(pairs.first?.0 == .capture && pairs.first?.1 == .recording, "重复配对是（截图, 录屏）")
    let allSame: [HotKeySlot: HotKeyConfig] = [.capture: capture, .recording: capture, .pin: capture]
    hcExpectEqual(HotKeyConflict.duplicates(in: allSame).count, 3, "三个都一样 → 3 对重复")

    // ============================================================
    // MARK: - 4) 文案
    // ============================================================

    let names = HotKeySlot.allCases.map { HotKeyConflict.name(of: $0) }
    hcExpect(names.allSatisfy { !$0.isEmpty }, "槽位名都非空")
    hcExpectEqual(Set(names).count, 8, "八个槽位名互不相同")
    hcExpectEqual(HotKeyConflict.name(of: .capture), L10n.t("截图", "Capture"), "截图槽位名（当前语言）")
    hcExpectEqual(HotKeyConflict.name(of: .fullScreen), L10n.t("全屏截图", "Full Screen"), "全屏截图槽位名（当前语言）")
    hcExpectEqual(HotKeyConflict.name(of: .window), L10n.t("窗口截图", "Window"), "窗口截图槽位名（当前语言）")
    hcExpectEqual(HotKeyConflict.name(of: .recording), L10n.t("录屏", "Recording"), "录屏槽位名（当前语言）")
    hcExpectEqual(HotKeyConflict.name(of: .pin), L10n.t("贴图", "Pin"), "贴图槽位名（当前语言）")
    hcExpectEqual(HotKeyConflict.name(of: .history), L10n.t("历史截图", "History"), "历史截图槽位名（当前语言）")
    hcExpectEqual(HotKeyConflict.name(of: .ocr), L10n.t("文字识别", "OCR"), "文字识别槽位名（当前语言）")
    hcExpectEqual(HotKeyConflict.name(of: .colorPicker), L10n.t("取色", "Color Picker"), "取色槽位名（当前语言）")

    let message = HotKeyConflict.message(conflictingSlot: .recording)
    hcExpect(message.contains(HotKeyConflict.name(of: .recording)), "冲突提示带槽位名（实际 \(message)）")
    hcExpect(message.count <= 30, "冲突提示够短，能塞进录制框（实际 \(message.count) 字符）")
    hcExpect(HotKeyConflict.message(conflictingSlot: .capture) != HotKeyConflict.message(conflictingSlot: .pin),
             "不同槽位的提示文案不同")

    if hcFailures == 0 {
        print("✅ 快捷键冲突检测 \(hcChecks) 项断言全部通过")
    } else {
        print("❌ 快捷键冲突检测 \(hcFailures)/\(hcChecks) 项断言失败")
    }
    return hcFailures
}
