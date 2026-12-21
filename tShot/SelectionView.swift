import Cocoa

/// 铺满单块屏幕的选区视图。
/// 它画的是一张"冻结的屏幕截图"（不是透明挖洞）：整屏都是我们自己的不透明内容，
/// 所以鼠标/键盘事件永远只落在本视图上，碰不到下面的任何真实窗口。
class SelectionView: NSView {
    static let minSide: CGFloat = 4

    private enum DragMode {
        case none
        case creating                   // 从空白处/选区外按下：重新拉选区
        case moving                     // 按住选区内部：整体移动
        case resizing(Handle)           // 按住边/角手柄：拉伸
    }

    private enum Handle {
        case bottomLeft, bottom, bottomRight, right, topRight, top, topLeft, left
    }

    private let screenshotImage: NSImage

    private var mode: DragMode = .none

    private var anchor: CGPoint = .zero            // 创建选区时的起点
    private var selection: CGRect = .null          // 当前选区（视图坐标）
    private var moveGrabOffset: CGPoint = .zero    // 移动时：鼠标相对选区左下角的偏移
    private var resizeBaseRect: CGRect = .null     // 拉伸时：按下那一刻的选区

    /// 回车确认：把选区（视图坐标）交出去
    var onConfirm: ((CGRect) -> Void)?
    /// ESC / 右键取消
    var onCancel: (() -> Void)?

    init(frame frameRect: NSRect, screenshot: CGImage) {
        screenshotImage = NSImage(cgImage: screenshot, size: frameRect.size)
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    /// App 还没激活时，第一下点击也直接交给这个视图当拖动起点（不用先点一下"进入"遮罩）
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        // 1. 先铺满冻结的屏幕截图（原始亮度）
        screenshotImage.draw(in: bounds)

        // 2. 除选区外蒙一层半透明黑（偶奇规则：大矩形 + 选区 → 选区保持原亮度）
        let dim = NSColor(white: 0, alpha: 0.45)
        let mask = NSBezierPath(rect: bounds)
        if !selection.isNull {
            mask.appendRect(selection)
        }
        mask.windingRule = .evenOdd
        dim.setFill()
        mask.fill()

        // 还没拖出选区就只画暗色
        guard !selection.isNull, !selection.isEmpty else { return }

        // 3. 选区边框
        let border = NSBezierPath(rect: selection)
        border.lineWidth = 1
        NSColor.white.setStroke()
        border.stroke()

        // 4. 八个小手柄（四角 + 四边中点），提示可以拉伸
        drawHandles()

        // 5. 选区尺寸（像素）
        let scale = window?.backingScaleFactor ?? 2
        let text = "\(Int(selection.width * scale)) × \(Int(selection.height * scale))"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        NSAttributedString(string: text, attributes: attributes)
            .draw(at: CGPoint(x: selection.minX, y: selection.minY - 20))
    }

    private func drawHandles() {
        let side: CGFloat = 6
        NSColor.white.setFill()
        NSColor(calibratedWhite: 0, alpha: 0.6).setStroke()
        for point in handlePoints() {
            let square = CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side)
            let path = NSBezierPath(rect: square)
            path.fill()
            path.lineWidth = 1
            path.stroke()
        }
    }

    /// 八个手柄的中心点（顺序：四角 + 四边中点）
    private func handlePoints() -> [CGPoint] {
        let r = selection
        return [
            CGPoint(x: r.minX, y: r.minY),   // 左下
            CGPoint(x: r.maxX, y: r.minY),   // 右下
            CGPoint(x: r.minX, y: r.maxY),   // 左上
            CGPoint(x: r.maxX, y: r.maxY),   // 右上
            CGPoint(x: r.midX, y: r.minY),   // 下
            CGPoint(x: r.midX, y: r.maxY),   // 上
            CGPoint(x: r.minX, y: r.midY),   // 左
            CGPoint(x: r.maxX, y: r.midY)    // 右
        ]
    }

    // MARK: - 鼠标

    override func mouseDown(with event: NSEvent) {
        let point = clamped(convert(event.locationInWindow, from: nil))

        if !selection.isNull {
            // ① 按在边/角手柄上 → 拉伸
            if let handle = handle(at: point) {
                mode = .resizing(handle)
                resizeBaseRect = selection
                return
            }
            // ② 按在选区内部 → 整体移动
            if selection.contains(point) {
                mode = .moving
                moveGrabOffset = CGPoint(x: point.x - selection.minX, y: point.y - selection.minY)
                return
            }
        }

        // ③ 空白处（或选区外）按下 → 重新拉一个选区
        mode = .creating
        anchor = point
        selection = CGRect(origin: point, size: .zero)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = clamped(convert(event.locationInWindow, from: nil))
        switch mode {
        case .creating:
            selection = Self.rect(from: anchor, to: point)
        case .moving:
            moveSelection(to: point)
        case .resizing(let handle):
            resizeSelection(handle: handle, to: point)
        case .none:
            return
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let point = clamped(convert(event.locationInWindow, from: nil))
        switch mode {
        case .creating:
            selection = Self.rect(from: anchor, to: point)
        case .moving:
            moveSelection(to: point)
        case .resizing(let handle):
            resizeSelection(handle: handle, to: point)
        case .none:
            break
        }
        mode = .none

        // 太小的（只是点了一下）不算选区，清掉
        if !selection.isNull, selection.width < Self.minSide || selection.height < Self.minSide {
            selection = .null
        }
        needsDisplay = true
        print("选区（点）: \(selection)")
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    // MARK: - 移动 / 拉伸

    private func moveSelection(to point: CGPoint) {
        var x = point.x - moveGrabOffset.x
        var y = point.y - moveGrabOffset.y
        // 不许移出屏幕
        x = min(max(x, bounds.minX), bounds.maxX - selection.width)
        y = min(max(y, bounds.minY), bounds.maxY - selection.height)
        selection.origin = CGPoint(x: x, y: y)
    }

    private func resizeSelection(handle: Handle, to point: CGPoint) {
        var minX = resizeBaseRect.minX
        var maxX = resizeBaseRect.maxX
        var minY = resizeBaseRect.minY
        var maxY = resizeBaseRect.maxY

        switch handle {
        case .bottomLeft:  minX = point.x; minY = point.y
        case .bottom:      minY = point.y
        case .bottomRight: maxX = point.x; minY = point.y
        case .right:       maxX = point.x
        case .topRight:    maxX = point.x; maxY = point.y
        case .top:         maxY = point.y
        case .topLeft:     minX = point.x; maxY = point.y
        case .left:        minX = point.x
        }

        // 拖过对边就自动翻转（min/abs 归一化）
        selection = CGRect(
            x: min(minX, maxX),
            y: min(minY, maxY),
            width: abs(maxX - minX),
            height: abs(maxY - minY)
        )
    }

    /// 鼠标点在哪个手柄上（判定半径 8 点，优先四角）
    private func handle(at point: CGPoint) -> Handle? {
        guard !selection.isNull else { return nil }
        let r = selection
        let tolerance: CGFloat = 8

        let corners: [(Handle, CGPoint)] = [
            (.bottomLeft, CGPoint(x: r.minX, y: r.minY)),
            (.bottomRight, CGPoint(x: r.maxX, y: r.minY)),
            (.topLeft, CGPoint(x: r.minX, y: r.maxY)),
            (.topRight, CGPoint(x: r.maxX, y: r.maxY))
        ]
        for (handle, p) in corners
        where abs(point.x - p.x) <= tolerance && abs(point.y - p.y) <= tolerance {
            return handle
        }

        if abs(point.y - r.minY) <= tolerance && point.x > r.minX && point.x < r.maxX { return .bottom }
        if abs(point.y - r.maxY) <= tolerance && point.x > r.minX && point.x < r.maxX { return .top }
        if abs(point.x - r.minX) <= tolerance && point.y > r.minY && point.y < r.maxY { return .left }
        if abs(point.x - r.maxX) <= tolerance && point.y > r.minY && point.y < r.maxY { return .right }
        return nil
    }

    // MARK: - 键盘

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53:          // ESC
            onCancel?()
        case 36, 76:      // 回车 / 小键盘回车
            confirm()
        default:
            super.keyDown(with: event)
        }
    }

    private func confirm() {
        guard !selection.isNull,
              selection.width >= Self.minSide,
              selection.height >= Self.minSide else { return }
        onConfirm?(selection)
    }

    // MARK: - 几何辅助

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(point.x, bounds.minX), bounds.maxX),
            y: min(max(point.y, bounds.minY), bounds.maxY)
        )
    }

    /// 两点 → 矩形（往哪个方向拖都对）
    private static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: abs(a.x - b.x),
            height: abs(a.y - b.y)
        )
    }
}
