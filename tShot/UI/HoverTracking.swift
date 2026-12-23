import Cocoa

extension NSView {
    /// 重建鼠标悬停追踪区（`updateTrackingAreas` 用）：先移除旧的，再加一块 `inVisibleRect` 的追踪区。
    /// - Parameters:
    ///   - storage: 调用方保存的追踪区属性（会被更新成新区域）
    ///   - mouseMoved: 是否连 `mouseMoved` 一起收（十字线 / 放大镜 / 高亮跟随鼠标时需要）
    ///   - alwaysActive: 非 key 窗口也收事件（多屏遮罩、浮窗用）；false 则只在 key 窗口收
    @discardableResult
    func rebuildHoverTrackingArea(_ storage: inout NSTrackingArea?,
                                  mouseMoved: Bool = false,
                                  alwaysActive: Bool = false) -> NSTrackingArea {
        if let storage { removeTrackingArea(storage) }
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .inVisibleRect]
        if mouseMoved { options.insert(.mouseMoved) }
        options.insert(alwaysActive ? .activeAlways : .activeInKeyWindow)
        let area = NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        storage = area
        return area
    }
}
