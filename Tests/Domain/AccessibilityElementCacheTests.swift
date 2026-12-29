import Cocoa

private let tb = TestBed("AccessibilityElementCacheTests.swift")

/// 虚拟无障碍元素缓存单测：
/// 身份稳定（同 id 同对象）/ 字段原地更新 / 父视图与窗口关联（弱引用、不形成环）/
/// 按下·增减动作路由与回调更新 / 清单里消失的元素清理 / 多容器互不串用。
/// 背景：这些元素以前每次 `accessibilityChildren()` 现造又不持有 → 外部 AX 读子元素属性全部
/// 返回 `kAXErrorInvalidUIElement (-25202)`；这里锁住「缓存复用」这条不变量。

private final class CacheHostView: NSView {}

private func cacheItem(_ id: String,
                       role: AccessibilityItem.Role = .button,
                       label: String = "label",
                       help: String? = nil,
                       value: String? = nil,
                       frame: CGRect = CGRect(x: 10, y: 20, width: 30, height: 40),
                       enabled: Bool = true,
                       action: AccessibilityItem.Action? = nil) -> AccessibilityItem {
    AccessibilityItem(id: id, role: role, label: label, help: help, value: value,
                      frame: frame, isEnabled: enabled, action: action)
}

func runAccessibilityElementCacheTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // MARK: 1) 身份稳定 + 返回顺序

    let view = CacheHostView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
    var invoked: [(AccessibilityItem.Action, AccessibilityItem.Invocation)] = []
    let baseItems: [AccessibilityItem] = [
        cacheItem("toolbar.tool.0", label: "方框", help: "画方框", value: "已选中",
                  action: .toolbar(.tool(.rectangle))),
        cacheItem("toolbar.undo", label: "撤销", enabled: false, action: .toolbar(.undo)),
        cacheItem("toolbar.slider", role: .slider, label: "线宽", value: "4", action: .sliderAdjust),
        cacheItem("picker.preset.0", label: "预设色：红", value: "#FF0000",
                  action: .pickerPickPresetColor(0)),
        cacheItem("picker.preset.1", label: "预设色：橙", value: "#FF7F00",
                  action: .pickerPickPresetColor(1)),
        cacheItem("annotation.0", role: .staticText, label: "方框 1")
    ]
    let first = AccessibilityElementFactory.make(baseItems, in: view) { action, invocation in
        invoked.append((action, invocation))
    }
    tb.expectEqual(first.count, 6, "第一批元素数量与清单一致")
    let firstVirtual = first.compactMap { $0 as? VirtualAccessibilityElement }
    tb.expectEqual(firstVirtual.count, 6, "返回的都是 VirtualAccessibilityElement")
    tb.expectEqual(view.virtualAccessibilityElementCache.count, 6, "缓存条数 = 清单条数")
    tb.expectEqual(view.virtualAccessibilityElementCache.orderedIDs,
                   ["toolbar.tool.0", "toolbar.undo", "toolbar.slider",
                    "picker.preset.0", "picker.preset.1", "annotation.0"],
                   "缓存内 id 顺序按清单")

    // 同 id 再来一次（状态没变）：返回同一批对象，外部 AX 拿到的元素引用不会失效
    let second = AccessibilityElementFactory.make(baseItems, in: view) { action, invocation in
        invoked.append((action, invocation))
    }
    tb.expectEqual(second.count, 6, "再次同步数量不变")
    for index in 0..<6 {
        tb.expect(first[index] === second[index], "第 \(index) 个元素同 id 复用同一对象")
    }
    tb.expectEqual(view.virtualAccessibilityElementCache.count, 6, "重复同步不新增缓存条目")

    // 顺序变化（比如属性区展开后元素插入/重排）：对象还是同一批，顺序跟随新清单（单独一个视图，不影响上面的对象）
    let reorderView = CacheHostView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
    let reorderBase = AccessibilityElementFactory.make(baseItems, in: reorderView) { _, _ in }
    let reordered = [baseItems[5], baseItems[0], baseItems[3]]
    let reorderedElements = AccessibilityElementFactory.make(reordered, in: reorderView) { _, _ in }
    tb.expectEqual(reorderedElements.count, 3, "重排后保留 3 个元素")
    tb.expect(reorderedElements[0] === reorderBase[5], "重排第 1 个仍是原 annotation 元素")
    tb.expect(reorderedElements[1] === reorderBase[0], "重排第 2 个仍是原 tool 元素")
    tb.expect(reorderedElements[2] === reorderBase[3], "重排第 3 个仍是原 preset 元素")
    tb.expectEqual(reorderView.virtualAccessibilityElementCache.orderedIDs,
                   ["annotation.0", "toolbar.tool.0", "picker.preset.0"], "重排后 id 顺序跟随清单")
    tb.expectEqual(reorderView.virtualAccessibilityElementCache.count, 3, "清单里没有的 id 已清理")

    // 另一个视图：同 id 是独立元素（缓存按视图隔离）
    let otherView = CacheHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
    let otherElements = AccessibilityElementFactory.make([baseItems[0]], in: otherView) { _, _ in }
    tb.expect(otherElements.count == 1, "另一视图单独同步 1 个元素")
    tb.expect(otherElements[0] !== first[0], "不同视图的缓存互不共享（同 id 也是不同对象）")

    // MARK: 2) 字段原地更新（同一对象、新状态）

    tb.expect(!firstVirtual[1].isAccessibilityEnabled(), "初始 undo 为禁用态（可变暗）")
    let updatedItems: [AccessibilityItem] = [
        cacheItem("toolbar.tool.0", label: "椭圆", help: "画椭圆", value: nil,
                  frame: CGRect(x: 50, y: 60, width: 30, height: 40),
                  action: .toolbar(.tool(.ellipse))),
        cacheItem("toolbar.undo", label: "撤销", enabled: true, action: .toolbar(.undo)),
        cacheItem("toolbar.slider", role: .slider, label: "线宽", value: "8",
                  frame: CGRect(x: 70, y: 80, width: 90, height: 10), action: .sliderAdjust),
        cacheItem("picker.preset.0", label: "预设色：蓝", value: "#0000FF",
                  action: .pickerPickPresetColor(0))
    ]
    let updated = AccessibilityElementFactory.make(updatedItems, in: view) { action, invocation in
        invoked.append((action, invocation))
    }
    tb.expect(updated[0] === first[0], "更新字段后仍是同一对象（tool）")
    tb.expect(updated[1] === first[1], "更新字段后仍是同一对象（undo）")
    tb.expect(updated[2] === first[2], "更新字段后仍是同一对象（slider）")
    tb.expect(updated[3] === first[3], "更新字段后仍是同一对象（preset）")
    let toolEl = updated[0] as! VirtualAccessibilityElement
    tb.expectEqual(toolEl.accessibilityIdentifier(), "toolbar.tool.0", "id 保持")
    tb.expectEqual(toolEl.accessibilityLabel(), "椭圆", "label 原地更新")
    tb.expectEqual(toolEl.accessibilityHelp(), "画椭圆", "help 原地更新")
    tb.expect(toolEl.accessibilityValue() == nil, "value 清空为 nil")
    tb.expectEqual(toolEl.accessibilityRole(), .button, "role 保持 button")
    tb.expectEqual(toolEl.accessibilityFrame(), CGRect(x: 50, y: 60, width: 30, height: 40),
                   "frame 原地更新（无窗口时视图坐标 = 屏幕坐标）")
    let undoEl = updated[1] as! VirtualAccessibilityElement
    tb.expect(undoEl.isAccessibilityEnabled(), "enabled 由 false 更新为 true")
    tb.expect(firstVirtual[1] === undoEl, "undo 更新前后是同一对象")
    let sliderEl = updated[2] as! VirtualAccessibilityElement
    tb.expectEqual(sliderEl.accessibilityValue() as? String, "8", "滑块 value 更新")
    tb.expectEqual(sliderEl.accessibilityRole(), .slider, "role 保持 slider")
    tb.expectEqual(updated[3].accessibilityLabel(), "预设色：蓝", "预设色块 label 更新")
    tb.expectEqual(updated[3].accessibilityValue() as? String, "#0000FF", "预设色块 value 更新")

    // role 也能原地切换（同一 id 的应用状态变化）
    let roleSwitched = AccessibilityElementFactory.make(
        [cacheItem("picker.role", role: .staticText, label: "只读")], in: view) { _, _ in }
    let switchedEl = roleSwitched[0] as! VirtualAccessibilityElement
    tb.expectEqual(switchedEl.accessibilityRole(), .staticText, "role 映射 staticText")
    let roleBack = AccessibilityElementFactory.make(
        [cacheItem("picker.role", role: .image, label: "图片")], in: view) { _, _ in }
    tb.expect(roleBack[0] === roleSwitched[0], "同一 id 换 role 仍复用同一对象")
    tb.expectEqual(roleBack[0].accessibilityRole(), .image, "role 原地切到 image")

    // 全部五种 role 映射
    let roleItems: [AccessibilityItem] = [
        cacheItem("role.button", role: .button),
        cacheItem("role.slider", role: .slider),
        cacheItem("role.staticText", role: .staticText),
        cacheItem("role.image", role: .image),
        cacheItem("role.group", role: .group)
    ]
    let roleElements = AccessibilityElementFactory.make(roleItems, in: view) { _, _ in }
    tb.expectEqual(roleElements[0].accessibilityRole(), .button, "role button")
    tb.expectEqual(roleElements[1].accessibilityRole(), .slider, "role slider")
    tb.expectEqual(roleElements[2].accessibilityRole(), .staticText, "role staticText")
    tb.expectEqual(roleElements[3].accessibilityRole(), .image, "role image")
    tb.expectEqual(roleElements[4].accessibilityRole(), .group, "role group")

    // MARK: 3) 按下 / 增减动作路由 + 回调更新

    invoked.removeAll()
    // 上一段 roleItems 没带 action，按一下什么都不该发生
    tb.expect(!roleElements[0].accessibilityPerformPress(), "无动作元素 press 返回 false")
    tb.expect(!roleElements[1].accessibilityPerformIncrement(), "无动作滑块 increment 返回 false")
    tb.expect(!roleElements[1].accessibilityPerformDecrement(), "无动作滑块 decrement 返回 false")
    tb.expectEqual(invoked.count, 0, "无动作元素不触发 perform")

    // 带动作的按钮 / 滑块（用 base 里的对象，前面已被 reordered 之后的清单清掉了，重新同步）
    _ = AccessibilityElementFactory.make(baseItems, in: view) { action, invocation in
        invoked.append((action, invocation))
    }
    let undoButton = view.virtualAccessibilityElementCache.element(forID: "toolbar.undo")!
    tb.expect(undoButton.accessibilityPerformPress(), "按钮 press 返回 true")
    tb.expectEqual(invoked.count, 1, "按钮 press 触发一次")
    if invoked.count == 1 {
        tb.expectEqual(invoked[0].0, .toolbar(.undo), "按钮 press 路由到原动作")
        tb.expectEqual(invoked[0].1, .press, "按钮动作形态 = press")
    }
    let slider = view.virtualAccessibilityElementCache.element(forID: "toolbar.slider")!
    invoked.removeAll()
    tb.expect(slider.accessibilityPerformIncrement(), "滑块 increment 返回 true")
    tb.expect(slider.accessibilityPerformDecrement(), "滑块 decrement 返回 true")
    tb.expect(slider.accessibilityPerformPress(), "滑块 press 也支持")
    tb.expectEqual(invoked.count, 3, "滑块三次动作都触发")
    if invoked.count == 3 {
        tb.expectEqual(invoked[0].0, .sliderAdjust, "increment 路由到 sliderAdjust")
        tb.expectEqual(invoked[0].1, .increment, "increment 动作形态")
        tb.expectEqual(invoked[1].1, .decrement, "decrement 动作形态")
        tb.expectEqual(invoked[2].1, .press, "press 动作形态")
    }
    let preset0 = view.virtualAccessibilityElementCache.element(forID: "picker.preset.0")!
    invoked.removeAll()
    tb.expect(preset0.accessibilityPerformPress(), "预设色块 press")
    tb.expectEqual(invoked.count, 1, "预设色块触发一次")
    if invoked.count == 1 {
        tb.expectEqual(invoked[0].0, .pickerPickPresetColor(0), "预设色块路由到 pickerPickPresetColor(0)")
    }
    let annotationEl = view.virtualAccessibilityElementCache.element(forID: "annotation.0")!
    tb.expect(!annotationEl.accessibilityPerformPress(), "只读标注元素无 press 动作")
    tb.expect(!annotationEl.accessibilityPerformIncrement(), "只读标注元素无 increment 动作")

    // 同一 id 下次动作变了：回调跟着换（不能留旧闭包）
    invoked.removeAll()
    let actionChanged = AccessibilityElementFactory.make(
        [cacheItem("toolbar.undo", label: "撤销", action: .toolbar(.redo))], in: view) { action, invocation in
        invoked.append((action, invocation))
    }
    tb.expect(actionChanged[0] === undoButton, "动作变化仍复用同一对象")
    _ = actionChanged[0].accessibilityPerformPress()
    if invoked.count == 1 {
        tb.expectEqual(invoked[0].0, .toolbar(.redo), "press 调用更新后的动作（不是旧闭包）")
    } else {
        tb.expectEqual(invoked.count, 1, "press 触发一次")
    }
    // 动作改成 nil：旧回调必须清掉
    invoked.removeAll()
    _ = AccessibilityElementFactory.make(
        [cacheItem("toolbar.undo", label: "撤销")], in: view) { action, invocation in
        invoked.append((action, invocation))
    }
    tb.expect(!actionChanged[0].accessibilityPerformPress(), "动作清空后 press 返回 false")
    tb.expectEqual(invoked.count, 0, "动作清空后不触发 perform")
    // slider → button：increment / decrement 回调清掉（role 非 slider 不再挂增减）
    let sliderToButton = AccessibilityElementFactory.make(
        [cacheItem("toolbar.slider", role: .button, label: "按钮", action: .toolbar(.save))], in: view) { _, _ in }
    tb.expect(!sliderToButton[0].accessibilityPerformIncrement(), "改回 button 后 increment 失效")
    tb.expect(!sliderToButton[0].accessibilityPerformDecrement(), "改回 button 后 decrement 失效")
    tb.expect(sliderToButton[0].accessibilityPerformPress(), "改回 button 后 press 仍可用")

    // MARK: 4) 移除元素：清回调、清 parent、释放缓存引用

    invoked.removeAll()
    let removalView = CacheHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
    let removalItems: [AccessibilityItem] = [
        cacheItem("keep", label: "保留", action: .toolbar(.undo)),
        cacheItem("gone", label: "消失", action: .toolbar(.redo)),
        cacheItem("picker.preset.0", label: "预设色：红", action: .pickerPickPresetColor(0))
    ]
    var removalFirst: [NSAccessibilityElement]? = AccessibilityElementFactory.make(removalItems, in: removalView) { action, invocation in
        invoked.append((action, invocation))
    }
    let keptBefore = removalFirst![0]
    let presetBefore = removalFirst![2]
    var heldGone: VirtualAccessibilityElement? = removalFirst![1] as? VirtualAccessibilityElement
    removalFirst = nil
    let weakGone = WeakBox(heldGone)
    tb.expect(removalView.virtualAccessibilityElementCache.count == 3, "移除前缓存 3 条")
    let removalSecond = AccessibilityElementFactory.make([removalItems[0], removalItems[2]], in: removalView) { action, invocation in
        invoked.append((action, invocation))
    }
    tb.expect(removalSecond[0] === keptBefore, "保留的 id 仍是同一对象")
    tb.expect(removalSecond[1] === presetBefore, "后面的 id 仍是同一对象")
    tb.expectEqual(removalView.virtualAccessibilityElementCache.count, 2, "移除后缓存剩 2 条")
    tb.expectEqual(removalView.virtualAccessibilityElementCache.orderedIDs, ["keep", "picker.preset.0"],
                   "移除后 id 顺序")
    tb.expect(removalView.virtualAccessibilityElementCache.element(forID: "gone") == nil, "被移除 id 查不到")
    // 外部还拿着被移除元素的引用：不再挂在容器上、不能再触发（旧回调已清）
    tb.expect(heldGone?.accessibilityParent() == nil, "移除后元素不再挂 parent")
    tb.expect(heldGone?.accessibilityWindow() == nil, "移除后元素窗口为 nil")
    tb.expect(heldGone?.accessibilityPerformPress() == false, "移除后元素按不动")
    tb.expectEqual(invoked.count, 0, "移除后不会误触发回调")
    // 释放外部强引用后元素应被释放（缓存里没有它了）
    heldGone = nil
    tb.expect(weakGone.value == nil, "移除后元素没有任何强引用（已释放）")

    // 清空清单：全部移除
    _ = AccessibilityElementFactory.make([], in: removalView) { _, _ in }
    tb.expectEqual(removalView.virtualAccessibilityElementCache.count, 0, "空清单清空缓存")
    tb.expectEqual(removalView.virtualAccessibilityElementCache.orderedIDs, [], "空清单 id 顺序为空")

    // 重复 id 容错：同一批只产出第一个，不会返回同一个对象两次
    let dupFirst = AccessibilityElementFactory.make(
        [cacheItem("dup", label: "第一个"), cacheItem("dup", label: "第二个")], in: removalView) { _, _ in }
    tb.expectEqual(dupFirst.count, 1, "重复 id 只保留一个元素")
    tb.expectEqual(dupFirst[0].accessibilityLabel(), "第一个", "重复 id 保留第一个标签")
    tb.expectEqual(removalView.virtualAccessibilityElementCache.orderedIDs, ["dup"], "重复 id 只记一次")

    // MARK: 5) 父子关系 / 窗口关联（弱引用，不形成环）

    let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    let winView = CacheHostView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    window.contentView = winView
    let winRect = CGRect(x: 10, y: 20, width: 30, height: 40)
    let winElements = AccessibilityElementFactory.make(
        [cacheItem("win.button", label: "按钮", frame: winRect, action: .toolbar(.confirm))], in: winView) { _, _ in }
    let winEl = winElements[0] as! VirtualAccessibilityElement
    tb.expect(winEl.accessibilityParent() as AnyObject? === winView, "元素 parent 指向容器视图")
    tb.expect(winEl.accessibilityWindow() as AnyObject? === window, "元素 window 指向容器所在窗口")
    tb.expect(winEl.accessibilityTopLevelUIElement() as AnyObject? === window, "topLevelUIElement 指向窗口")
    let expectedScreenRect = CGRect(x: 110, y: 220, width: 30, height: 40)
    tb.expectEqual(winEl.accessibilityFrame(), expectedScreenRect,
                   "frame 换算成屏幕坐标（窗口原点 100,200 + 视图内 10,20）")
    tb.expectEqual(winEl.accessibilityFrame(), winView.accessibilityScreenRect(for: winRect),
                   "frame 与容器换算结果一致")

    // 视图从窗口摘下：window / topLevel 动态变 nil（不用重新同步也能跟上），parent 仍是容器
    window.contentView = nil
    tb.expect(winView.window == nil, "容器视图已离窗")
    tb.expect(winEl.accessibilityParent() as AnyObject? === winView, "离窗后 parent 仍指向容器")
    tb.expect(winEl.accessibilityWindow() == nil, "离窗后 window 动态为 nil")
    tb.expect(winEl.accessibilityTopLevelUIElement() == nil, "离窗后 topLevel 动态为 nil")

    // 生命周期：元素只弱引用容器，容器销毁时元素缓存一起释放，不留 view ↔ element 强引用环
    weak var weakWinView: CacheHostView?
    weak var weakWinEl: VirtualAccessibilityElement?
    var heldWinEl: VirtualAccessibilityElement?
    autoreleasepool {
        let host = CacheHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        weakWinView = host
        let made = AccessibilityElementFactory.make(
            [cacheItem("held", label: "被外部持有", action: .toolbar(.undo))], in: host) { _, _ in }
        heldWinEl = made[0] as? VirtualAccessibilityElement
        weakWinEl = heldWinEl
        tb.expectEqual(makeCacheCount(host), 1, "宿主持有 1 条缓存")
    }
    tb.expect(weakWinView == nil, "容器视图已释放（缓存不反向强持有容器）")
    tb.expect(heldWinEl != nil, "外部强持有的元素仍存活")
    tb.expect(heldWinEl?.accessibilityParent() == nil, "容器释放后元素 parent 自动置 nil")
    heldWinEl = nil
    tb.expect(weakWinEl == nil, "外部释放后元素随之释放（缓存未泄漏）")

    if tb.failures == 0 {
        print("✅ AccessibilityElementCache \(tb.checks) 项断言全部通过")
    } else {
        print("❌ AccessibilityElementCache \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}

/// 小工具：读当前视图缓存条数（避免在测试里直接访问 long 表达式）
private func makeCacheCount(_ view: NSView) -> Int {
    view.virtualAccessibilityElementCache.count
}

/// 弱引用盒子（避免测试里局部强引用意外把待释放对象续命）
private final class WeakBox<T: AnyObject> {
    weak var value: T?
    init(_ value: T?) { self.value = value }
}
