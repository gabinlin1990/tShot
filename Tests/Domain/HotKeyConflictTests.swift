import Carbon.HIToolbox
import Cocoa

private let tb = TestBed("HotKeyConflictTests.swift")

// 快捷键冲突检测单测（HotKeyConflict）：录制到的新组合是否与别的槽位撞车

func runHotKeyConflictTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let optCmd = UInt32(optionKey | cmdKey)
    let capture = HotKeyConfig(keyCode: UInt32(kVK_ANSI_A), modifiers: optCmd)
    let fullScreen = HotKeyConfig(keyCode: UInt32(kVK_ANSI_F), modifiers: optCmd)
    let window = HotKeyConfig(keyCode: UInt32(kVK_ANSI_W), modifiers: optCmd)
    let recording = HotKeyConfig(keyCode: UInt32(kVK_ANSI_R), modifiers: optCmd)
    let fullScreenRecording = HotKeyConfig(keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(optionKey | cmdKey | shiftKey))
    let windowRecording = HotKeyConfig(keyCode: UInt32(kVK_ANSI_W), modifiers: UInt32(optionKey | cmdKey | shiftKey))
    let pin = HotKeyConfig(keyCode: UInt32(kVK_ANSI_P), modifiers: optCmd)
    let history = HotKeyConfig(keyCode: UInt32(kVK_ANSI_H), modifiers: optCmd)
    let ocr = HotKeyConfig(keyCode: UInt32(kVK_ANSI_O), modifiers: optCmd)
    let colorPicker = HotKeyConfig(keyCode: UInt32(kVK_ANSI_C), modifiers: optCmd)
    let all: [HotKeySlot: HotKeyConfig] = [
        .capture: capture,
        .fullScreen: fullScreen,
        .window: window,
        .recording: recording,
        .fullScreenRecording: fullScreenRecording,
        .windowRecording: windowRecording,
        .pin: pin,
        .history: history,
        .ocr: ocr,
        .colorPicker: colorPicker
    ]

    // ============================================================
    // MARK: - 1) same：键码 + 有效修饰键相同才算同一个组合
    // ============================================================

    tb.expect(HotKeyConflict.same(capture, capture), "同一个配置 → 相同")
    tb.expect(!HotKeyConflict.same(capture, recording), "键码不同 → 不同")
    tb.expect(!HotKeyConflict.same(capture, HotKeyConfig(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(cmdKey))),
             "修饰键不同（⌥⌘ vs ⌘）→ 不同")
    // 有效修饰键之外的位不算差异
    let captureWithExtraBits = HotKeyConfig(keyCode: capture.keyCode, modifiers: capture.modifiers | UInt32(1 << 20))
    tb.expect(HotKeyConflict.same(capture, captureWithExtraBits), "无关修饰位不参与比较")

    // ============================================================
    // MARK: - 2) check：与其它槽位撞车 → 返回那个槽位
    // ============================================================

    tb.expect(HotKeyConflict.check(candidate: recording, slot: .capture, all: all) == .recording,
             "截图槽位录到录屏的组合 → 冲突在录屏")
    tb.expect(HotKeyConflict.check(candidate: pin, slot: .capture, all: all) == .pin,
             "截图槽位录到贴图的组合 → 冲突在贴图")
    tb.expect(HotKeyConflict.check(candidate: capture, slot: .recording, all: all) == .capture,
             "录屏槽位录到截图的组合 → 冲突在截图")
    tb.expect(HotKeyConflict.check(candidate: pin, slot: .recording, all: all) == .pin,
             "录屏槽位录到贴图的组合 → 冲突在贴图")
    tb.expect(HotKeyConflict.check(candidate: capture, slot: .pin, all: all) == .capture,
             "贴图槽位录到截图的组合 → 冲突在截图")
    tb.expect(HotKeyConflict.check(candidate: recording, slot: .pin, all: all) == .recording,
             "贴图槽位录到录屏的组合 → 冲突在录屏")
    tb.expect(HotKeyConflict.check(candidate: history, slot: .capture, all: all) == .history,
             "截图槽位录到历史截图的组合 → 冲突在历史截图")
    tb.expect(HotKeyConflict.check(candidate: ocr, slot: .history, all: all) == .ocr,
             "历史截图槽位录到 OCR 的组合 → 冲突在 OCR")
    tb.expect(HotKeyConflict.check(candidate: pin, slot: .ocr, all: all) == .pin,
             "OCR 槽位录到贴图的组合 → 冲突在贴图")
    tb.expect(HotKeyConflict.check(candidate: fullScreen, slot: .window, all: all) == .fullScreen,
             "窗口截图槽位录到全屏截图的组合 → 冲突在全屏截图")
    tb.expect(HotKeyConflict.check(candidate: window, slot: .fullScreen, all: all) == .window,
             "全屏截图槽位录到窗口截图的组合 → 冲突在窗口截图")
    tb.expect(HotKeyConflict.check(candidate: fullScreen, slot: .capture, all: all) == .fullScreen,
             "截图槽位录到全屏截图的组合 → 冲突在全屏截图")
    tb.expect(HotKeyConflict.check(candidate: capture, slot: .window, all: all) == .capture,
             "窗口截图槽位录到截图的组合 → 冲突在截图")
    tb.expect(HotKeyConflict.check(candidate: colorPicker, slot: .capture, all: all) == .colorPicker,
             "截图槽位录到取色的组合 → 冲突在取色")
    tb.expect(HotKeyConflict.check(candidate: capture, slot: .colorPicker, all: all) == .capture,
             "取色槽位录到截图的组合 → 冲突在截图")
    tb.expect(HotKeyConflict.check(candidate: ocr, slot: .colorPicker, all: all) == .ocr,
             "取色槽位录到 OCR 的组合 → 冲突在 OCR")
    tb.expect(HotKeyConflict.check(candidate: fullScreenRecording, slot: .capture, all: all) == .fullScreenRecording,
             "截图槽位录到全屏录屏的组合 → 冲突在全屏录屏")
    tb.expect(HotKeyConflict.check(candidate: windowRecording, slot: .recording, all: all) == .windowRecording,
             "录屏槽位录到窗口录屏的组合 → 冲突在窗口录屏")
    tb.expect(HotKeyConflict.check(candidate: fullScreenRecording, slot: .windowRecording, all: all) == .fullScreenRecording,
             "窗口录屏槽位录到全屏录屏的组合 → 冲突在全屏录屏")
    tb.expect(HotKeyConflict.check(candidate: recording, slot: .fullScreenRecording, all: all) == .recording,
             "全屏录屏槽位录到录屏的组合 → 冲突在录屏")
    // Shift 区分：⌥⌘R（录屏） vs ⌥⇧⌘R（全屏录屏）不算同一个组合
    tb.expect(!HotKeyConflict.same(recording, fullScreenRecording), "录屏与全屏录屏（多 Shift）不算相同")

    // 全新组合 → 不冲突
    let fresh = HotKeyConfig(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(controlKey | shiftKey))
    tb.expect(HotKeyConflict.check(candidate: fresh, slot: .capture, all: all) == nil, "全新组合 → 不冲突")
    for slot in HotKeySlot.allCases {
        tb.expect(HotKeyConflict.check(candidate: fresh, slot: slot, all: all) == nil,
                 "全新组合在 \(slot.rawValue) 槽位都不冲突")
    }

    // 改自己不算冲突（同槽位重复保存原值）
    tb.expect(HotKeyConflict.check(candidate: capture, slot: .capture, all: all) == nil,
             "截图上再次录到截图原值 → 不算冲突")
    tb.expect(HotKeyConflict.check(candidate: fullScreen, slot: .fullScreen, all: all) == nil,
             "全屏截图上再次录到全屏原值 → 不算冲突")
    tb.expect(HotKeyConflict.check(candidate: window, slot: .window, all: all) == nil,
             "窗口截图上再次录到窗口原值 → 不算冲突")
    tb.expect(HotKeyConflict.check(candidate: recording, slot: .recording, all: all) == nil,
             "录屏上再次录到录屏原值 → 不算冲突")
    tb.expect(HotKeyConflict.check(candidate: fullScreenRecording, slot: .fullScreenRecording, all: all) == nil,
             "全屏录屏上再次录到全屏录屏原值 → 不算冲突")
    tb.expect(HotKeyConflict.check(candidate: windowRecording, slot: .windowRecording, all: all) == nil,
             "窗口录屏上再次录到窗口录屏原值 → 不算冲突")
    tb.expect(HotKeyConflict.check(candidate: pin, slot: .pin, all: all) == nil,
             "贴图上再次录到贴图原值 → 不算冲突")
    tb.expect(HotKeyConflict.check(candidate: history, slot: .history, all: all) == nil,
             "历史截图上再次录到历史截图原值 → 不算冲突")
    tb.expect(HotKeyConflict.check(candidate: ocr, slot: .ocr, all: all) == nil,
             "OCR 上再次录到 OCR 原值 → 不算冲突")
    tb.expect(HotKeyConflict.check(candidate: colorPicker, slot: .colorPicker, all: all) == nil,
             "取色上再次录到取色原值 → 不算冲突")

    // 不合规的候选（没带 ⌘/⌥/⌃）不归这里管 → 不报冲突（由 isValid 拦）
    let invalid = HotKeyConfig(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(shiftKey))
    tb.expect(!invalid.isValid, "只按 ⇧ 不算合规快捷键")
    tb.expect(HotKeyConflict.check(candidate: invalid, slot: .recording, all: all) == nil,
             "不合规候选 → 冲突检测不拦（交给 isValid）")

    // 缺失某个槽位的配置 → 跳过（不崩）
    tb.expect(HotKeyConflict.check(candidate: recording, slot: .capture, all: [.recording: recording]) == .recording,
             "只有冲突槽位在表里 → 也能查出来")
    tb.expect(HotKeyConflict.check(candidate: fresh, slot: .capture, all: [:]) == nil, "空表 → 不冲突")

    // ============================================================
    // MARK: - 3) duplicates：全部槽位两两配对检查
    // ============================================================

    tb.expectEqual(HotKeyConflict.duplicates(in: all).count, 0, "默认十槽位互不冲突")
    let clashing: [HotKeySlot: HotKeyConfig] = [.capture: capture, .recording: capture, .pin: pin]
    let pairs = HotKeyConflict.duplicates(in: clashing)
    tb.expectEqual(pairs.count, 1, "截图与录屏撞车 → 1 对重复")
    tb.expect(pairs.first?.0 == .capture && pairs.first?.1 == .recording, "重复配对是（截图, 录屏）")
    let allSame: [HotKeySlot: HotKeyConfig] = [.capture: capture, .recording: capture, .pin: capture]
    tb.expectEqual(HotKeyConflict.duplicates(in: allSame).count, 3, "三个都一样 → 3 对重复")

    // ============================================================
    // MARK: - 4) 文案
    // ============================================================

    let names = HotKeySlot.allCases.map { HotKeyConflict.name(of: $0) }
    tb.expect(names.allSatisfy { !$0.isEmpty }, "槽位名都非空")
    tb.expectEqual(Set(names).count, 10, "十个槽位名互不相同")
    tb.expectEqual(HotKeyConflict.name(of: .capture), L10n.t("截图", "Capture"), "截图槽位名（当前语言）")
    tb.expectEqual(HotKeyConflict.name(of: .fullScreen), L10n.t("全屏截图", "Full Screen"), "全屏截图槽位名（当前语言）")
    tb.expectEqual(HotKeyConflict.name(of: .window), L10n.t("窗口截图", "Window"), "窗口截图槽位名（当前语言）")
    tb.expectEqual(HotKeyConflict.name(of: .recording), L10n.t("录屏", "Recording"), "录屏槽位名（当前语言）")
    tb.expectEqual(HotKeyConflict.name(of: .fullScreenRecording), L10n.t("全屏录屏", "Full Screen Recording"), "全屏录屏槽位名（当前语言）")
    tb.expectEqual(HotKeyConflict.name(of: .windowRecording), L10n.t("窗口录屏", "Window Recording"), "窗口录屏槽位名（当前语言）")
    tb.expectEqual(HotKeyConflict.name(of: .pin), L10n.t("贴图", "Pin"), "贴图槽位名（当前语言）")
    tb.expectEqual(HotKeyConflict.name(of: .history), L10n.t("历史截图", "History"), "历史截图槽位名（当前语言）")
    tb.expectEqual(HotKeyConflict.name(of: .ocr), L10n.t("文字 / 二维码识别", "Text / QR Recognition"), "OCR 槽位名（当前语言）")
    tb.expectEqual(HotKeyConflict.name(of: .colorPicker), L10n.t("取色", "Color Picker"), "取色槽位名（当前语言）")

    let message = HotKeyConflict.message(conflictingSlot: .recording)
    tb.expect(message.contains(HotKeyConflict.name(of: .recording)), "冲突提示带槽位名（实际 \(message)）")
    tb.expect(message.count <= 30, "冲突提示够短，能塞进录制框（实际 \(message.count) 字符）")
    tb.expect(HotKeyConflict.message(conflictingSlot: .capture) != HotKeyConflict.message(conflictingSlot: .pin),
             "不同槽位的提示文案不同")

    if tb.failures == 0 {
        print("✅ 快捷键冲突检测 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 快捷键冲突检测 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
