import Cocoa

/// 铺满单块屏幕的选区视图。
/// 它画的是一张"冻结的屏幕截图"（不是透明挖洞）：整屏都是我们自己的不透明内容，
/// 所以鼠标/键盘事件永远只落在本视图上，碰不到下面的任何真实窗口。
/// 几何计算都在 `SelectionGeometry` 里（纯函数，有单测）。
class SelectionView: NSView {
    private enum DragMode {
        case none
        case creating                   // 从空白处/选区外按下：重新拉选区
        case moving                     // 按住选区内部：整体移动
        case resizing(SelectionGeometry.Handle)   // 按住边/角手柄：拉伸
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
        for point in SelectionGeometry.handlePoints(for: selection) {
            let square = CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side)
            let path = NSBezierPath(rect: square)
            path.fill()
            path.lineWidth = 1
            path.stroke()
        }
    }

    // MARK: - 鼠标

    override func mouseDown(with event: NSEvent) {
        let point = clamped(convert(event.locationInWindow, from: nil))

        if !selection.isNull {
            switch SelectionGeometry.hitTest(point, in: selection) {
            case .handle(let handle):
                // ① 按在边/角手柄上 → 拉伸
                mode = .resizing(handle)
                resizeBaseRect = selection
                return
            case .inside:
                // ② 按在选区内部 → 整体移动
                mode = .moving
                moveGrabOffset = CGPoint(x: point.x - selection.minX, y: point.y - selection.minY)
                return
            case .outside:
                break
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
            selection = SelectionGeometry.rect(from: anchor, to: point)
        case .moving:
            selection = SelectionGeometry.moved(rect: selection, to: point, grabOffset: moveGrabOffset, bounds: bounds)
        case .resizing(let handle):
            selection = SelectionGeometry.resized(base: resizeBaseRect, handle: handle, to: point)
        case .none:
            return
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let point = clamped(convert(event.locationInWindow, from: nil))
        switch mode {
        case .creating:
            selection = SelectionGeometry.rect(from: anchor, to: point)
        case .moving:
            selection = SelectionGeometry.moved(rect: selection, to: point, grabOffset: moveGrabOffset, bounds: bounds)
        case .resizing(let handle):
            selection = SelectionGeometry.resized(base: resizeBaseRect, handle: handle, to: point)
        case .none:
            break
        }
        mode = .none

        // 太小的（只是点了一下）不算选区，清掉
        if !selection.isNull, !SelectionGeometry.isValid(selection) {
            selection = .null
        }
        needsDisplay = true
        print("选区（点）: \(selection)")
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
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
        guard SelectionGeometry.isValid(selection) else { return }
        onConfirm?(selection)
    }

    // MARK: - 几何辅助

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(point.x, bounds.minX), bounds.maxX),
            y: min(max(point.y, bounds.minY), bounds.maxY)
        )
    }
}
