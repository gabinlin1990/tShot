import Cocoa
import ObjectiveC

/// 自绘控件的虚拟无障碍元素：把一个 `AccessibilityItem` 包成 VoiceOver 能读、能按的 `NSAccessibilityElement`。
///
/// 元素的**身份必须稳定**：AppKit / 系统 AX 服务把交给外部客户端（VoiceOver、AX 自动化、System Events）的
/// 元素按对象身份记成引用；如果每次 `accessibilityChildren()` 都现造一批新对象、又没人强引用它们，
/// 数组返回后元素就被释放，外部客户端拿着元素引用再读 `AXRole` / `AXIdentifier` 等属性会得到
/// `kAXErrorInvalidUIElement (-25202)`。所以这些元素由容器视图的 `VirtualAccessibilityElementCache`
/// 按 `item.id` 强引用缓存、原地更新（见下方缓存）；AppKit 文档也明确要求元素 vendor 在 UI 存活期间持有它们。
final class VirtualAccessibilityElement: NSAccessibilityElement {
    /// role = button：VoiceOver 按下（VO+空格）
    var onPress: (() -> Void)?
    /// role = slider：VoiceOver 增 / 减一档（VO+↑ / VO+↓）
    var onIncrement: (() -> Void)?
    var onDecrement: (() -> Void)?

    /// 所属容器视图（弱引用）。
    /// 不能调 `setAccessibilityParent(view)`：`NSAccessibilityElement` 会**强引用** parent，而容器视图又强引用
    /// 元素缓存，会形成 `view → cache → element → view` 的环（容器窗口永远释放不掉）；
    /// 这里用一个弱引用 + 覆写 `accessibilityParent()` / `accessibilityWindow()` 达到同样效果。
    weak var parentView: NSView?

    override func accessibilityParent() -> Any? { parentView }

    override func accessibilityWindow() -> Any? { parentView?.window }

    override func accessibilityTopLevelUIElement() -> Any? { parentView?.window }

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

/// 容器视图的虚拟无障碍元素缓存：按 `AccessibilityItem.id` 复用同一个 `VirtualAccessibilityElement`。
///
/// - 同 id 的元素对象身份永远不变（外部 AX 引用不会失效）；每次同步把 role / label / help / value /
///   frame / enabled / parent / 动作回调**原地更新**成最新状态（不会读到脏数据，也不会换新对象）；
/// - 清单里消失的 id（色盘收起、属性区收回、标注删除）立即清回调与 parent 并从缓存移除，元素随之释放；
/// - 返回顺序与传入的元素清单一致。
final class VirtualAccessibilityElementCache {
    private var elements: [String: VirtualAccessibilityElement] = [:]
    /// 上一次同步后的 id 顺序（与返回值一致；测试 / 诊断用）
    private(set) var orderedIDs: [String] = []

    var count: Int { elements.count }

    func element(forID id: String) -> VirtualAccessibilityElement? { elements[id] }

    /// 把当前元素清单同步进缓存并返回对应元素（按清单顺序）。
    /// 同一 id 复用已有元素并更新全部属性；`items` 里没有的 id 会被清理掉。
    @discardableResult
    func sync(_ items: [AccessibilityItem],
              in view: NSView,
              perform: @escaping (AccessibilityItem.Action, AccessibilityItem.Invocation) -> Void) -> [VirtualAccessibilityElement] {
        var ordered: [VirtualAccessibilityElement] = []
        ordered.reserveCapacity(items.count)
        var newIDs: [String] = []
        newIDs.reserveCapacity(items.count)
        var seen = Set<String>()

        for item in items {
            // 同一批里重复 id（理论上不会出现）：只保留第一个，避免返回同一个对象两次
            guard seen.insert(item.id).inserted else { continue }
            let element: VirtualAccessibilityElement
            if let cached = elements[item.id] {
                element = cached
            } else {
                element = VirtualAccessibilityElement()
                elements[item.id] = element
            }
            update(element, with: item, in: view, perform: perform)
            ordered.append(element)
            newIDs.append(item.id)
        }

        // 清理清单里已经没有的元素（先取快照再改字典，避免遍历中修改集合）
        let live = Set(newIDs)
        let staleIDs = elements.keys.filter { !live.contains($0) }
        for id in staleIDs {
            guard let element = elements.removeValue(forKey: id) else { continue }
            detach(element)
        }
        orderedIDs = newIDs
        return ordered
    }

    /// 清空缓存（容器销毁 / 测试用）
    func removeAll() {
        for element in elements.values {
            detach(element)
        }
        elements.removeAll()
        orderedIDs.removeAll()
    }

    private func update(_ element: VirtualAccessibilityElement,
                        with item: AccessibilityItem,
                        in view: NSView,
                        perform: @escaping (AccessibilityItem.Action, AccessibilityItem.Invocation) -> Void) {
        element.setAccessibilityIdentifier(item.id)
        element.setAccessibilityRole(AccessibilityElementFactory.role(for: item.role))
        element.setAccessibilityLabel(item.label)
        element.setAccessibilityHelp(item.help)
        element.setAccessibilityValue(item.value)
        element.setAccessibilityFrame(view.accessibilityScreenRect(for: item.frame))
        // 灰掉的按钮（撤销 / 重做、还没拼出图时的完成 / 保存）：VoiceOver 读成「变暗」且不能按
        element.setAccessibilityEnabled(item.isEnabled)
        element.parentView = view
        // 每次都重设动作回调：同一 id 的动作可能变化，旧回调不能留
        element.onPress = nil
        element.onIncrement = nil
        element.onDecrement = nil
        if let action = item.action {
            element.onPress = { perform(action, .press) }
            if item.role == .slider {
                element.onIncrement = { perform(action, .increment) }
                element.onDecrement = { perform(action, .decrement) }
            }
        }
    }

    private func detach(_ element: VirtualAccessibilityElement) {
        element.parentView = nil
        element.onPress = nil
        element.onIncrement = nil
        element.onDecrement = nil
    }
}

private var virtualAccessibilityElementCacheKey: UInt8 = 0

extension NSView {
    /// 每个容器视图一份的虚拟无障碍元素缓存（懒建；用关联对象挂到视图上，随视图销毁释放）。
    /// 元素只由这里的缓存强引用 —— 外部 AX 客户端拿到的元素引用才一直有效。
    var virtualAccessibilityElementCache: VirtualAccessibilityElementCache {
        if let existing = objc_getAssociatedObject(self, &virtualAccessibilityElementCacheKey) as? VirtualAccessibilityElementCache {
            return existing
        }
        let cache = VirtualAccessibilityElementCache()
        objc_setAssociatedObject(self, &virtualAccessibilityElementCacheKey, cache, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return cache
    }
}

/// 纯数据模型 → AppKit 无障碍元素的薄封装（只做字段搬运，逻辑都在 `AccessibilityItems` 里，有单测）
enum AccessibilityElementFactory {
    /// 一批元素：按 id 稳定缓存 / 复用（同一视图多次调用返回同一批对象），
    /// `perform` 在 VoiceOver 触发某个元素时被调用（带上动作与动作形态）
    static func make(_ items: [AccessibilityItem],
                     in view: NSView,
                     perform: @escaping (AccessibilityItem.Action, AccessibilityItem.Invocation) -> Void) -> [NSAccessibilityElement] {
        view.virtualAccessibilityElementCache.sync(items, in: view, perform: perform)
    }

    static func role(for role: AccessibilityItem.Role) -> NSAccessibility.Role {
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

    /// 键盘操作反馈播报（切工具 / 取色 / OCR / 不可用原因等）：发 VoiceOver announcement
    func announceAccessibility(_ message: String, priority: NSAccessibilityPriorityLevel = .medium) {
        AccessibilityAnnouncement.post(message, priority: priority)
    }

    /// 键盘焦点环（自绘控件用；Increase Contrast 时自动加粗）
    func drawAccessibilityFocusRing(in rect: CGRect, cornerRadius: CGFloat,
                                    palette: PanelStyle.Palette = PanelStyle.currentPalette) {
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 1.5, dy: 1.5),
                                xRadius: cornerRadius, yRadius: cornerRadius)
        path.lineWidth = palette.focusRingWidth
        palette.focusRingColor.setStroke()
        path.stroke()
    }
}

/// VoiceOver 操作反馈的统一出口（不依赖具体视图；应用级公告）
enum AccessibilityAnnouncement {
    static func post(_ message: String, priority: NSAccessibilityPriorityLevel = .medium) {
        guard !message.isEmpty else { return }
        NSAccessibility.post(element: NSApp as Any,
                             notification: .announcementRequested,
                             userInfo: [
                                .announcement: message,
                                .priority: priority.rawValue
                             ])
    }

    /// 测试 / 诊断用：拼出 announcement 的 userInfo（不真正发给系统）
    static func userInfo(for message: String,
                         priority: NSAccessibilityPriorityLevel = .medium) -> [NSAccessibility.NotificationUserInfoKey: Any] {
        [.announcement: message, .priority: priority.rawValue]
    }
}
