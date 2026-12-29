import Cocoa

/// 设置页「导出装饰」的小预览：拿程序画的示意截图按当前模板渲染一张小图，aspect-fit 画在固定尺寸里。
/// 只做展示（不接收点击）；浅 / 深色设置页上都靠半透明底衬区分预览范围，不依赖 PanelStyle 深浅色。
final class ExportDecorationPreviewView: NSView {
    static let preferredSize = CGSize(width: 188, height: 104)

    var style: ExportDecorationStyle {
        didSet {
            guard style != oldValue else { return }
            reloadImage()
        }
    }

    private var image: CGImage?

    init(style: ExportDecorationStyle) {
        self.style = style
        super.init(frame: NSRect(origin: .zero, size: Self.preferredSize))
        setAccessibilityRole(.image)
        setAccessibilityLabel(L10n.t("导出装饰预览", "Export decoration preview"))
        reloadImage()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func reloadImage() {
        image = ExportDecorator.previewCGImage(style: style)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // 半透明底衬：浅 / 深色页面都看得出预览范围
        let backdrop = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        NSColor(calibratedWhite: 0.5, alpha: 0.10).setFill()
        backdrop.fill()

        guard let image, image.width > 0, image.height > 0 else { return }
        let inset = bounds.insetBy(dx: 8, dy: 8)
        let pixelSize = CGSize(width: image.width, height: image.height)
        let scale = min(inset.width / pixelSize.width, inset.height / pixelSize.height)
        let drawSize = CGSize(width: pixelSize.width * scale, height: pixelSize.height * scale)
        let drawRect = CGRect(x: inset.midX - drawSize.width / 2, y: inset.midY - drawSize.height / 2,
                              width: drawSize.width, height: drawSize.height)
        if let context = NSGraphicsContext.current?.cgContext {
            context.interpolationQuality = .high
            context.draw(image, in: drawRect)
        }
    }
}
