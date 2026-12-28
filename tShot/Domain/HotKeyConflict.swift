import Carbon.HIToolbox
import Foundation

/// 快捷键冲突检测（纯逻辑，可单测）：录制到的新组合是否与别的槽位撞车。
/// 设置窗口录制框用它做校验——冲突就拒绝保存、红边提示用户换一个。
enum HotKeyConflict {
    /// 参与比较的修饰键（cmd/option/control/shift）；其它位（fn/capsLock 之类）不参与
    static let relevantModifiers: UInt32 = UInt32(cmdKey | optionKey | controlKey | shiftKey)

    /// 两个配置是不是同一个组合（键码相同 + 有效修饰键相同）
    static func same(_ lhs: HotKeyConfig, _ rhs: HotKeyConfig) -> Bool {
        lhs.keyCode == rhs.keyCode && (lhs.modifiers & relevantModifiers) == (rhs.modifiers & relevantModifiers)
    }

    /// 候选配置与其它槽位是否冲突：冲突返回**那个槽位**，不冲突返回 nil。
    /// 同一槽位不算冲突（那是在改自己）；候选自身不合规（没带 ⌘/⌥/⌃ 或不支持的键）也返回 nil
    /// ——合规性由 `HotKeyConfig.isValid` 管，这里只管撞车。
    static func check(candidate: HotKeyConfig,
                      slot: HotKeySlot,
                      all: [HotKeySlot: HotKeyConfig]) -> HotKeySlot? {
        guard candidate.isValid else { return nil }
        for other in HotKeySlot.allCases where other != slot {
            guard let config = all[other] else { continue }
            if same(candidate, config) { return other }
        }
        return nil
    }

    /// 全部槽位里两两重复的配对（诊断 / 自检用；顺序稳定：按槽位声明顺序）
    static func duplicates(in all: [HotKeySlot: HotKeyConfig]) -> [(HotKeySlot, HotKeySlot)] {
        let slots = HotKeySlot.allCases
        var result: [(HotKeySlot, HotKeySlot)] = []
        for (offset, first) in slots.enumerated() {
            guard let firstConfig = all[first], firstConfig.isValid else { continue }
            for second in slots.dropFirst(offset + 1) {
                guard let secondConfig = all[second] else { continue }
                if same(firstConfig, secondConfig) { result.append((first, second)) }
            }
        }
        return result
    }

    /// 槽位名字（截图 / 全屏截图 / 窗口截图 / 录屏 / 贴图 / 历史截图 / 文字识别 / 取色）
    static func name(of slot: HotKeySlot) -> String {
        switch slot {
        case .capture: return L10n.t("截图", "Capture")
        case .fullScreen: return L10n.t("全屏截图", "Full Screen")
        case .window: return L10n.t("窗口截图", "Window")
        case .recording: return L10n.t("录屏", "Recording")
        case .fullScreenRecording: return L10n.t("全屏录屏", "Full Screen Recording")
        case .windowRecording: return L10n.t("窗口录屏", "Window Recording")
        case .pin: return L10n.t("贴图", "Pin")
        case .history: return L10n.t("历史截图", "History")
        case .ocr: return L10n.t("文字 / 二维码识别", "Text / QR Recognition")
        case .colorPicker: return L10n.t("取色", "Color Picker")
        }
    }

    /// 录制框里的红边提示（要够短，能塞进 190pt 宽的录制框）
    static func message(conflictingSlot: HotKeySlot) -> String {
        L10n.t("与「%@」冲突", "Conflicts with %@", String(describing: (name(of: conflictingSlot))))
    }
}
