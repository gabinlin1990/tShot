import Carbon.HIToolbox
import Cocoa

/// 全局取色模式的全屏遮罩窗：画的是一张冻结的鼠标所在屏截图。
/// 不抢焦点之外的行为与截图遮罩一致（`.screenSaver` 层级、可跨全屏 App / Space）。
/// 窗口本身只负责盖住整屏，交互与绘制都在 `ColorPickerOverlayView`。
final class ColorPickerOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    init(screen: NSScreen, snapshot: ScreenSnapshot) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        colorSpace = .sRGB
        hasShadow = false
        isMovable = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        setFrame(screen.frame, display: true)
        contentView = ColorPickerOverlayView(
            frame: CGRect(origin: .zero, size: screen.frame.size),
            snapshot: snapshot
        )
    }
}

/// 全局取色视图：冻结画面铺底 + 十字线 + 跟随光标的放大镜（坐标 + 当前格式色值）+ 最近取色色块行。
/// 纯计算在 `ColorMagnifier` / `ColorPickerOverlayLayout`（有单测），这里只做事件与绘制。
/// 内存：底图进 `CALayer.contents`（原始分辨率冻结图），放大镜 / 色块行 / 提示条都是小尺寸子视图，
/// 不分配整屏窗口位图 backing。
final class ColorPickerOverlayView: NSView {
    let snapshot: ScreenSnapshot
    /// 当前取色格式（HEX / RGB / HSL）：放大镜信息行与复制到剪贴板都用它
    var format: ColorValueFormat = .hex
    /// 最近取色历史（最新在前），底部色块行展示；点一下=复制那个颜色
    var recentColors: [ColorMagnifier.Sample] = []
    /// 光标位置（视图坐标；y 向上）
    var cursorPoint: CGPoint?
    /// 单击取到了颜色（色块行点中也是它）→ 交给流程控制器写剪贴板 / 记历史 / 关窗
    var onCopy: ((ColorMagnifier.Sample) -> Void)?
    /// Esc / 右键取消
    var onCancel: (() -> Void)?

    private let baseLayer = CALayer()
    private let crosshairHorizontal = CALayer()
    private let crosshairVertical = CALayer()
    private let magnifierView = ColorPickerMagnifierView()
    private let recentPanel = ColorPickerRecentPanelView()
    private let hintView = ColorPickerHintView()
    private var cursorTrackingArea: NSTrackingArea?

    /// 信息行左侧颜色小方块占位宽度（与选区放大镜一致）
    static let magnifierSwatchWidth: CGFloat = 14
    static let magnifierInfoFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)

    init(frame frameRect: NSRect, snapshot: ScreenSnapshot) {
        self.snapshot = snapshot
        super.init(frame: frameRect)
        wantsLayer = true

        baseLayer.frame = bounds
        baseLayer.contentsGravity = .resize
        baseLayer.contents = snapshot.previewImage
        baseLayer.masksToBounds = true
        layer?.addSublayer(baseLayer)

        for bar in [crosshairHorizontal, crosshairVertical] {
            bar.backgroundColor = NSColor(white: 1, alpha: 0.45).cgColor
            bar.isHidden = true
            layer?.addSublayer(bar)
        }

        magnifierView.isHidden = true
        addSubview(magnifierView)
        addSubview(recentPanel)
        addSubview(hintView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 响应链 / 追踪

    override var acceptsFirstResponder: Bool { true }

    /// 第一下点击直接当取色（不用先点一下「进入」遮罩）
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.acceptsMouseMovedEvents = true
        let scale = window.backingScaleFactor
        layer?.contentsScale = scale
        baseLayer.contentsScale = scale
        refreshOverlays()
    }

    /// 进遮罩前设置当前取色格式 + 最近取色历史（提示条 / 色块行跟着刷新）
    func configure(format: ColorValueFormat, recentColors: [ColorMagnifier.Sample]) {
        self.format = format
        self.recentColors = recentColors
        refreshOverlays()
    }

    /// 刷新色块行 / 提示条的文案与位置（窗口上屏后 / 配置变化时）
    private func refreshOverlays() {
        if let row = ColorPickerOverlayLayout.swatchRow(count: recentColors.count, in: bounds) {
            recentPanel.isHidden = false
            recentPanel.frame = row.panel
            recentPanel.refresh(colors: recentColors, row: row)
        } else {
            recentPanel.isHidden = true
            recentPanel.frame = .zero
            recentPanel.refresh(colors: [], row: nil)
        }
        hintView.setText(hintText())
        hintView.frame = hintFrame(size: hintView.contentSize)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorTrackingArea { removeTrackingArea(cursorTrackingArea) }
        // activeAlways：非 key 状态下也要收到 mouseMoved（一般本窗口就是 key）
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        cursorTrackingArea = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    // MARK: - 鼠标 / 键盘

    override func mouseMoved(with event: NSEvent) {
        updateCursor(convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        updateCursor(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        cursorPoint = nil
        crosshairHorizontal.isHidden = true
        crosshairVertical.isHidden = true
        magnifierView.isHidden = true
    }

    override func mouseDown(with event: NSEvent) {
        let point = clamped(convert(event.locationInWindow, from: nil))
        // 先看是不是点在「最近取色」色块上：点中哪个就直接复制哪个颜色
        if let row = ColorPickerOverlayLayout.swatchRow(count: recentColors.count, in: bounds),
           let index = row.index(at: point), recentColors.indices.contains(index) {
            onCopy?(recentColors[index])
            return
        }
        guard let picked = sample(atViewPoint: point) else {
            NSSound.beep()
            return
        }
        onCopy?(picked.sample)
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if Int(event.keyCode) == kVK_Escape {
            onCancel?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    // MARK: - 光标 / 取样

    func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX),
                y: min(max(point.y, bounds.minY), bounds.maxY))
    }

    /// 光标下的像素与颜色（放大镜与单击取色共用）
    func sample(atViewPoint point: CGPoint) -> (pixel: (x: Int, y: Int), sample: ColorMagnifier.Sample)? {
        let pixel = ColorMagnifier.pixelCoordinate(viewPoint: clamped(point),
                                                   viewSize: bounds.size,
                                                   imageSize: snapshot.pixelSize)
        guard let sample = snapshot.sample(atPixel: pixel) else { return nil }
        return (pixel: pixel, sample: sample)
    }

    /// 更新光标位置对应的十字线 / 放大镜（进入遮罩时也会用初始光标调一次）
    func updateCursor(_ point: CGPoint) {
        let cursor = clamped(point)
        cursorPoint = cursor
        updateCrosshair(at: cursor)
        updateMagnifier(at: cursor)
    }

    private func updateCrosshair(at cursor: CGPoint) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        crosshairHorizontal.isHidden = false
        crosshairVertical.isHidden = false
        crosshairHorizontal.frame = CGRect(x: bounds.minX, y: cursor.y.rounded(), width: bounds.width, height: 1)
        crosshairVertical.frame = CGRect(x: cursor.x.rounded(), y: bounds.minY, width: 1, height: bounds.height)
        CATransaction.commit()
    }

    private func updateMagnifier(at cursor: CGPoint) {
        guard let picked = sample(atViewPoint: cursor) else {
            magnifierView.isHidden = true
            return
        }
        let text = infoText(pixelX: picked.pixel.x, pixelY: picked.pixel.y,
                            colorText: format.string(for: picked.sample))
        let infoWidth = text.size().width + Self.magnifierSwatchWidth
        let size = ColorMagnifier.panelSize(infoWidth: infoWidth)
        let panel = ColorMagnifier.panelFrame(cursor: cursor, panelSize: size, bounds: bounds)
        magnifierView.isHidden = false
        magnifierView.frame = panel
        magnifierView.render(snapshot: snapshot,
                             pixel: picked.pixel,
                             region: ColorMagnifier.zoomRegion(imageSize: snapshot.pixelSize, center: picked.pixel),
                             sample: picked.sample,
                             infoText: text)
    }

    /// 放大镜信息行：坐标 + 当前格式色值
    func infoText(pixelX: Int, pixelY: Int, colorText: String) -> NSAttributedString {
        NSAttributedString(string: "\(pixelX), \(pixelY)   \(colorText)", attributes: [
            .font: ColorPickerOverlayView.magnifierInfoFont,
            .foregroundColor: PanelStyle.currentPalette.textPrimary
        ])
    }

    /// 顶部提示条文案：当前格式 + 操作方式
    func hintText() -> String {
        let action = L10n.t("单击复制 · Esc / 右键取消", "Click to copy · Esc / right-click to cancel")
        return "\(format.shortName) · \(action)"
    }

    // MARK: - 色块行 / 提示条布局

    private func hintFrame(size: CGSize) -> CGRect {
        let width = size.width + 24
        let height = size.height + 12
        return CGRect(x: (bounds.midX - width / 2).rounded(),
                      y: bounds.maxY - 44 - height,
                      width: width, height: height)
    }
}

// MARK: - 放大镜小窗（只画放大镜面板本身，尺寸很小，重画不碰整屏）

private final class ColorPickerMagnifierView: NSView {
    private var snapshot: ScreenSnapshot?
    private var pixel: (x: Int, y: Int) = (0, 0)
    private var region: CGRect = .zero
    private var sample: ColorMagnifier.Sample?
    private var infoText: NSAttributedString = NSAttributedString()

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func render(snapshot: ScreenSnapshot, pixel: (x: Int, y: Int), region: CGRect,
                sample: ColorMagnifier.Sample, infoText: NSAttributedString) {
        self.snapshot = snapshot
        self.pixel = pixel
        self.region = region
        self.sample = sample
        self.infoText = infoText
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let panel = bounds
        let lens = ColorMagnifier.lensRect(in: panel)
        let info = ColorMagnifier.infoRect(in: panel)

        // 面板：统一面板配色（Increase Contrast / Reduce Transparency 自动适配）
        let palette = PanelStyle.currentPalette
        let panelPath = PanelStyle.panelPath(in: panel, cornerRadius: 7, borderWidth: palette.borderWidth)
        palette.fillColor.setFill()
        panelPath.fill()
        palette.borderColor.setStroke()
        panelPath.lineWidth = palette.borderWidth
        panelPath.stroke()

        // 镜片：最近邻放大 + 网格 + 光标处像素白框（与选区放大镜同一套画法）
        let columns = Int(region.width)
        let rows = Int(region.height)
        if columns > 0, rows > 0, let snapshot, let crop = snapshot.croppedImage(pixelRect: region) {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: lens, xRadius: 4, yRadius: 4).addClip()

            let cropImage = NSImage(cgImage: crop, size: CGSize(width: CGFloat(columns), height: CGFloat(rows)))
            let graphics = NSGraphicsContext.current
            let previousInterpolation = graphics?.imageInterpolation
            graphics?.imageInterpolation = .none
            cropImage.draw(in: lens, from: .zero, operation: .sourceOver, fraction: 1,
                           respectFlipped: false, hints: nil)
            graphics?.imageInterpolation = previousInterpolation ?? .default

            let cellWidth = lens.width / CGFloat(columns)
            let cellHeight = lens.height / CGFloat(rows)
            let grid = NSBezierPath()
            grid.lineWidth = 0.5
            for column in 0...columns {
                let x = lens.minX + CGFloat(column) * cellWidth
                grid.move(to: CGPoint(x: x, y: lens.minY))
                grid.line(to: CGPoint(x: x, y: lens.maxY))
            }
            for row in 0...rows {
                let y = lens.minY + CGFloat(row) * cellHeight
                grid.move(to: CGPoint(x: lens.minX, y: y))
                grid.line(to: CGPoint(x: lens.maxX, y: y))
            }
            NSColor(white: 1, alpha: 0.12).setStroke()
            grid.stroke()

            // 光标下的像素：白框圈出来（图像 y 向下 → 视图 y 向上要翻一下）
            let columnOffset = CGFloat(pixel.x) - region.minX
            let rowOffset = CGFloat(pixel.y) - region.minY
            let cell = CGRect(x: lens.minX + columnOffset * cellWidth,
                              y: lens.maxY - (rowOffset + 1) * cellHeight,
                              width: cellWidth, height: cellHeight)
            let outline = NSBezierPath(rect: cell.insetBy(dx: 0.5, dy: 0.5))
            outline.lineWidth = 1
            NSColor(white: 1, alpha: 0.95).setStroke()
            outline.stroke()

            NSGraphicsContext.restoreGraphicsState()
        }

        // 信息行：颜色小方块 + 坐标 / 当前格式色值
        let swatchSide: CGFloat = 10
        let swatchRect = CGRect(x: info.minX, y: info.midY - swatchSide / 2,
                                width: swatchSide, height: swatchSide)
        let swatchPath = NSBezierPath(roundedRect: swatchRect, xRadius: 2, yRadius: 2)
        (sample?.nsColor ?? .clear).setFill()
        swatchPath.fill()
        NSColor(white: 1, alpha: 0.35).setStroke()
        swatchPath.lineWidth = 1
        swatchPath.stroke()

        let textSize = infoText.size()
        infoText.draw(at: CGPoint(x: info.minX + ColorPickerOverlayView.magnifierSwatchWidth,
                                 y: info.midY - textSize.height / 2))
    }
}

// MARK: - 最近取色色块行

private final class ColorPickerRecentPanelView: NSView {
    private var colors: [ColorMagnifier.Sample] = []
    /// 父视图算好的整行几何（本视图 frame = row.panel，画的时候平移成自身局部坐标）
    private var row: ColorPickerOverlayLayout.SwatchRow?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }   // 命中由父视图统一判定

    func refresh(colors: [ColorMagnifier.Sample], row: ColorPickerOverlayLayout.SwatchRow?) {
        self.colors = colors
        self.row = row
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !colors.isEmpty, let row else { return }
        let origin = row.panel.origin
        func local(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: -origin.x, dy: -origin.y) }

        let palette = PanelStyle.currentPalette
        let panelPath = PanelStyle.panelPath(in: bounds, cornerRadius: 7, borderWidth: palette.borderWidth)
        palette.fillColor.setFill()
        panelPath.fill()
        palette.borderColor.setStroke()
        panelPath.lineWidth = palette.borderWidth
        panelPath.stroke()

        let title = NSAttributedString(string: L10n.t("最近取色", "Recent colors"), attributes: [
            .font: NSFont.systemFont(ofSize: 10, weight: .medium),
            .foregroundColor: palette.textSecondary
        ])
        let titleRect = local(row.title)
        title.draw(at: CGPoint(x: titleRect.minX, y: titleRect.midY - title.size().height / 2))

        for (index, rect) in row.swatches.enumerated() where colors.indices.contains(index) {
            let path = NSBezierPath(roundedRect: local(rect), xRadius: 3, yRadius: 3)
            colors[index].nsColor.setFill()
            path.fill()
            NSColor(white: 1, alpha: 0.4).setStroke()
            path.lineWidth = 1
            path.stroke()
        }
    }
}

// MARK: - 顶部操作提示条

private final class ColorPickerHintView: NSView {
    private var text = NSAttributedString()
    private var textSize = CGSize.zero

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setText(_ string: String) {
        text = NSAttributedString(string: string, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: PanelStyle.currentPalette.textPrimary
        ])
        textSize = text.size()
        needsDisplay = true
    }

    /// 文案尺寸（外层按它加内边距定 frame）
    var contentSize: CGSize { textSize }

    override func draw(_ dirtyRect: NSRect) {
        let palette = PanelStyle.currentPalette
        let path = PanelStyle.panelPath(in: bounds, cornerRadius: 8, borderWidth: palette.borderWidth)
        palette.fillColor.setFill()
        path.fill()
        palette.borderColor.setStroke()
        path.lineWidth = palette.borderWidth
        path.stroke()
        text.draw(at: CGPoint(x: (bounds.width - text.size().width) / 2,
                              y: (bounds.height - text.size().height) / 2))
    }
}
