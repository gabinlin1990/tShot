import Cocoa
import CoreText

/// 水印的**纯几何 / 纯文案**算法（不碰绘图，全部可单测）：
/// - 占位符替换（注入 now 保持可测）
/// - 单个水印项的尺寸（文字按字号量墨迹，图片按宽度 + 宽高比）
/// - 平铺的中心点（铺满整张画布：含旋转后边缘外扩，不留露白角落）
/// - 单条的中心点（九宫格锚点 + 偏移）
///
/// 所有长度都用**画布单位**（预览 = 点、导出 = 输出像素），百分比一律按画布短边换算，
/// 所以 1x / 2x 导出与屏幕预览的排布完全一致。
enum WatermarkLayout {
    static let datePlaceholder = "{date}"
    static let timePlaceholder = "{time}"

    // MARK: - 占位符

    /// 替换 `{date}` → yyyy-MM-dd、`{time}` → HH:mm（固定 POSIX 数字格式，与系统语言无关）
    static func resolvedText(_ text: String, now: Date, timeZone: TimeZone = .current) -> String {
        guard text.contains("{") else { return text }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let date = formatter.string(from: now)
        formatter.dateFormat = "HH:mm"
        let time = formatter.string(from: now)
        return text
            .replacingOccurrences(of: datePlaceholder, with: date)
            .replacingOccurrences(of: timePlaceholder, with: time)
    }

    /// 水印文字只画单行：换行折成空格（水印是图案，不排版段落）
    static func singleLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }

    // MARK: - 尺寸

    /// 画布短边（长宽较小的一边）
    static func shortSide(canvasSize: CGSize) -> CGFloat {
        max(min(canvasSize.width, canvasSize.height), 0)
    }

    /// 文字字号 = 画布短边 × sizePercent%
    static func fontSize(for watermark: Watermark, canvasSize: CGSize) -> CGFloat {
        let percent = Watermark.clampedSizePercent(watermark.sizePercent, kind: .text)
        return max(shortSide(canvasSize: canvasSize) * percent / 100, 1)
    }

    /// 文字墨迹（字形轮廓）的紧包围盒尺寸：用实际的单行 attributed 排版量，和绘制同一份字体
    static func textSize(_ text: String, fontFamily: String, fontSize: CGFloat) -> CGSize {
        let line = singleLine(text)
        guard !line.isEmpty, fontSize > 0 else { return .zero }
        let font = TextBoxRenderer.font(family: fontFamily, size: fontSize)
        let attributed = NSAttributedString(string: line, attributes: [.font: font])
        let ctLine = CTLineCreateWithAttributedString(attributed as CFAttributedString)
        let bounds = CTLineGetBoundsWithOptions(ctLine, [.useGlyphPathBounds])
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else {
            return .zero
        }
        return CGSize(width: bounds.width, height: bounds.height)
    }

    /// 单个水印项的尺寸（画布单位）
    /// - Parameters:
    ///   - now: 占位符替换用的时间（可注入，测试固定日期）
    ///   - imagePixelSize: 图片水印取「资产像素尺寸」；取不到（没选图片 / 资产不见了）→ nil（该项不画）
    static func itemSize(for watermark: Watermark,
                         canvasSize: CGSize,
                         now: Date = Date(),
                         imagePixelSize: (String) -> CGSize? = { _ in nil }) -> CGSize? {
        switch watermark.kind {
        case .text:
            let text = singleLine(resolvedText(watermark.text, now: now))
            let size = textSize(text, fontFamily: watermark.fontFamily,
                                fontSize: fontSize(for: watermark, canvasSize: canvasSize))
            guard size.width > 0, size.height > 0 else { return nil }
            return size
        case .image:
            guard !watermark.assetID.isEmpty,
                  let pixel = imagePixelSize(watermark.assetID),
                  pixel.width > 0, pixel.height > 0 else { return nil }
            let percent = Watermark.clampedSizePercent(watermark.sizePercent, kind: .image)
            let width = max(shortSide(canvasSize: canvasSize) * percent / 100, 1)
            let height = max(width * pixel.height / pixel.width, 1)
            guard width.isFinite, height.isFinite else { return nil }
            return CGSize(width: width, height: height)
        }
    }

    // MARK: - 旋转

    /// 项旋转 `angleDegrees` 之后（以外接矩形算）的半宽 / 半高：平铺要按它外扩才不会露边
    static func rotatedHalfExtents(itemSize: CGSize, angleDegrees: CGFloat) -> CGSize {
        let radians = Watermark.clampedAngle(angleDegrees) * .pi / 180
        let cosValue = abs(cos(radians))
        let sinValue = abs(sin(radians))
        return CGSize(width: (itemSize.width * cosValue + itemSize.height * sinValue) / 2,
                      height: (itemSize.width * sinValue + itemSize.height * cosValue) / 2)
    }

    // MARK: - 平铺

    /// 平铺：返回每一项的中心点（画布坐标，左下原点）。
    ///
    /// 铺满策略：先按「旋转后外接矩形 + 间距」算出行 / 列步长，再按**覆盖整张画布**所需的最少行列数
    /// 铺满并整体居中 —— 于是最外圈项的中心会超出画布边缘，边缘 / 角落不会被切出一条空白带；
    /// 旋转角度越大，外接矩形越大，网格自动向外扩得越多。
    static func tileCenters(canvas: CGRect,
                            itemSize: CGSize,
                            horizontalSpacing: CGFloat,
                            verticalSpacing: CGFloat,
                            staggered: Bool,
                            angleDegrees: CGFloat) -> [CGPoint] {
        guard canvas.width > 0, canvas.height > 0, itemSize.width > 0, itemSize.height > 0 else { return [] }
        let half = rotatedHalfExtents(itemSize: itemSize, angleDegrees: angleDegrees)
        let gapX = horizontalSpacing.isFinite ? max(horizontalSpacing, 0) : 0
        let gapY = verticalSpacing.isFinite ? max(verticalSpacing, 0) : 0
        var pitchX = max(2 * half.width + gapX, 0.5)
        var pitchY = max(2 * half.height + gapY, 0.5)

        func counts() -> (columns: Int, rows: Int) {
            // 需要「首尾两项都盖过画布边缘」：n 项跨 n-1 个步长，总覆盖 = (n-1)*pitch + 2*half ≥ 画布边长
            let columns = max(1, Int(ceil(max(canvas.width - 2 * half.width, 0) / pitchX)) + 1)
            let rows = max(1, Int(ceil(max(canvas.height - 2 * half.height, 0) / pitchY)) + 1)
            return (columns, rows)
        }

        var (columns, rows) = counts()
        // 极端参数（字号极小 + 间距 0）会算出成千上万个格子：等比拉大步长直到不超过上限
        for _ in 0..<8 where columns * rows > Watermark.maxTileCount {
            let factor = (CGFloat(columns * rows) / CGFloat(Watermark.maxTileCount)).squareRoot()
            pitchX *= factor
            pitchY *= factor
            (columns, rows) = counts()
        }

        let spanX = CGFloat(columns - 1) * pitchX
        let spanY = CGFloat(rows - 1) * pitchY
        let startX = canvas.midX - spanX / 2
        let startY = canvas.midY - spanY / 2
        let shift = staggered ? pitchX / 2 : 0

        var centers: [CGPoint] = []
        centers.reserveCapacity(columns * rows)
        for row in 0..<rows {
            let offsetX = (staggered && row % 2 == 1) ? shift : 0
            for column in 0..<columns {
                centers.append(CGPoint(x: startX + CGFloat(column) * pitchX + offsetX,
                                       y: startY + CGFloat(row) * pitchY))
            }
        }
        return centers
    }

    // MARK: - 单条

    /// 单条：九宫格锚点 + 偏移。项完整落在画布内 —— 锚点取自「画布内缩半个项尺寸」的可用矩形
    /// （四角 / 四边紧贴画布边，正中就是画布正中）；项比画布还大时退回画布中心。
    static func singleCenter(canvas: CGRect,
                             itemSize: CGSize,
                             anchor: WatermarkAnchor,
                             offsetX: CGFloat,
                             offsetY: CGFloat) -> CGPoint {
        let insetX = min(max(itemSize.width, 0) / 2, canvas.width / 2)
        let insetY = min(max(itemSize.height, 0) / 2, canvas.height / 2)
        let usable = canvas.insetBy(dx: insetX, dy: insetY)
        let unit = anchor.unitPoint
        let dx = offsetX.isFinite ? offsetX : 0
        let dy = offsetY.isFinite ? offsetY : 0
        return CGPoint(x: usable.minX + usable.width * unit.x + dx,
                       y: usable.minY + usable.height * unit.y + dy)
    }

    // MARK: - 统一入口（百分比 → 画布单位）

    /// 按水印配置算出全部中心点（平铺一组 / 单条一个）——绘制与单测共用这一条路
    static func centers(for watermark: Watermark,
                        canvas: CGRect,
                        itemSize: CGSize,
                        now: Date = Date()) -> [CGPoint] {
        guard canvas.width > 0, canvas.height > 0, itemSize.width > 0, itemSize.height > 0 else { return [] }
        let short = shortSide(canvasSize: canvas.size)
        switch watermark.placement {
        case .tile(let horizontalSpacing, let verticalSpacing, let staggered):
            let gapX = short * Watermark.clampedSpacing(horizontalSpacing) / 100
            let gapY = short * Watermark.clampedSpacing(verticalSpacing) / 100
            return tileCenters(canvas: canvas, itemSize: itemSize,
                               horizontalSpacing: gapX, verticalSpacing: gapY,
                               staggered: staggered, angleDegrees: watermark.angle)
        case .single(let anchor, let offsetX, let offsetY):
            let dx = short * Watermark.clampedOffset(offsetX) / 100
            let dy = short * Watermark.clampedOffset(offsetY) / 100
            return [singleCenter(canvas: canvas, itemSize: itemSize, anchor: anchor,
                                 offsetX: dx, offsetY: dy)]
        }
    }
}
