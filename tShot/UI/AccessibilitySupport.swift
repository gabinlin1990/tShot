import Cocoa

/// 自绘控件的虚拟无障碍元素：把一个 `AccessibilityItem` 包成 VoiceOver 能读、能按的 `NSAccessibilityElement`。
///
/// 这些元素**只在容器的 `accessibilityChildren()` 里现造**（不缓存、不持有），控件状态一变，
/// 下次 VoiceOver 来问就是最新的标签 / 可用状态 / 位置，不会读到脏数据。
final class VirtualAccessibilityElement: NSAccessibilityElement {
    /// role = button：VoiceOver 按下（VO+空格）
    var onPress: (() -> Void)?
    /// role = slider：VoiceOver 增 / 减一档（VO+↑ / VO+↓）
    var onIncrement: (() -> Void)?
    var onDecrement: (() -> Void)?

    override func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        onPress()
        return true
    }

    override func accessibilityPerformIncrement() -> Bool {
        guard let onIncrement else { return false }
        onIncrement()
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        guard let onDecrement else { return false }
        onDecrement()
        return true
    }
}

/// 纯数据模型 → AppKit 无障碍元素的薄封装（只做字段搬运，逻辑都在 `AccessibilityItems` 里，有单测）
enum AccessibilityElementFactory {
    /// 一批元素：`perform` 在 VoiceOver 触发某个元素时被调用（带上动作与动作形态）
    static func make(_ items: [AccessibilityItem],
                     in view: NSView,
                     perform: @escaping (AccessibilityItem.Action, AccessibilityItem.Invocation) -> Void) -> [NSAccessibilityElement] {
        items.map { make($0, in: view, perform: perform) }
    }

    static func make(_ item: AccessibilityItem,
                     in view: NSView,
                     perform: @escaping (AccessibilityItem.Action, AccessibilityItem.Invocation) -> Void) -> VirtualAccessibilityElement {
        let element = VirtualAccessibilityElement()
        element.setAccessibilityIdentifier(item.id)
        element.setAccessibilityRole(role(for: item.role))
        element.setAccessibilityLabel(item.label)
        element.setAccessibilityHelp(item.help)
        element.setAccessibilityValue(item.value)
        element.setAccessibilityFrame(view.accessibilityScreenRect(for: item.frame))
        element.setAccessibilityParent(view)
        // 灰掉的按钮（撤销 / 重做、还没拼出图时的完成 / 保存）：VoiceOver 读成「变暗」且不能按
        element.setAccessibilityEnabled(item.isEnabled)

        if let action = item.action {
            element.onPress = { perform(action, .press) }
            if item.role == .slider {
                element.onIncrement = { perform(action, .increment) }
                element.onDecrement = { perform(action, .decrement) }
            }
        }
        return element
    }

    private static func role(for role: AccessibilityItem.Role) -> NSAccessibility.Role {
        switch role {
        case .button: return .button
        case .slider: return .slider
        case .staticText: return .staticText
        case .image: return .image
        case .group: return .group
        }
    }
}

extension NSView {
    /// 视图坐标里的矩形 → 屏幕坐标（`NSAccessibilityElement.accessibilityFrame` 要屏幕坐标）。
    /// 先用 `convert(_:to: nil)` 换成窗口坐标，再请窗口给出坐标系原点在屏幕上的位置。
    func accessibilityScreenRect(for rect: CGRect) -> CGRect {
        let inWindow = convert(rect, to: nil)
        guard let window else { return inWindow }
        let windowOrigin = window.convertToScreen(CGRect(origin: .zero, size: .zero)).origin
        return AccessibilityItems.screenRect(windowRect: inWindow, windowOriginOnScreen: windowOrigin)
    }

    /// 自绘控件的无障碍元素变了（显隐 / 展开属性区 / 可用状态）：告诉 VoiceOver 重新读一遍
    func postAccessibilityLayoutChanged() {
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }
}
