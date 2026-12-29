import CoreGraphics

/// 跨屏截图（两块屏各一个选区）的拼接几何与合成（纯逻辑，可单测）。
///
/// 规则（与设置 → 截图 → 跨屏截图 对齐）：
/// - 最多支持 2 块屏、每块屏一个选区；
/// - 两块屏水平排列 → 左右拼（顶对齐）；垂直排列 → 上下拼（左对齐）；没有覆盖到的角落保持透明；
/// - 顺序按设置：按屏幕位置（默认：左 → 右 / 上 → 下）或按选择顺序；
/// - 像素比不同的屏（1x + 2x）按最大像素比归一：低倍屏的选区放大到同一像素比，不缩小高倍屏。
enum CrossScreenCombine {
    /// 一块屏的选区输入
    struct Piece: Equatable {
        /// `images` 数组里的下标
        let imageIndex: Int
        /// 选区点尺寸
        let pointSize: CGSize
        /// 选区抓图像素尺寸
        let pixelSize: CGSize
        /// 所在屏 frame（全局 Cocoa 点，用于判断横 / 竖排列与屏幕位置顺序）
        let screenFrame: CGRect
        /// 选择顺序（越小越早；按选择顺序拼接时用）
        let selectionOrder: Int
    }

    struct Placed: Equatable {
        let imageIndex: Int
        /// 画布上的像素矩形（左上原点）
        let placement: CGRect
        let targetPixelSize: CGSize
    }

    struct Plan: Equatable {
        let canvasSize: CGSize
        /// 画布像素 ÷ 点（取参与屏里最大的像素比）
        let scale: CGFloat
        /// 绘制顺序（左 → 右 / 上 → 下）
        let placed: [Placed]
    }

    /// 算出拼接方案；没有有效块 / 尺寸无效 → nil。传入多于 2 块时只取前 2 块（正常 UI 已限制）。
    static func plan(pieces: [Piece], order: CrossScreenOrderMode) -> Plan? {
        guard !pieces.isEmpty else { return nil }
        // 脏块（点尺寸 / 像素尺寸非有限或非正）直接丢掉：留着会在下面算目标像素尺寸时 `Int(NaN)` 崩
        let usable = pieces.prefix(2).filter {
            isFiniteSize($0.pointSize) && isFiniteSize($0.pixelSize)
                && $0.pointSize.width > 0 && $0.pointSize.height > 0
                && $0.pixelSize.width > 0 && $0.pixelSize.height > 0
        }
        guard !usable.isEmpty else { return nil }

        // 归一像素比：取各块里最大的「像素 ÷ 点」
        var scale: CGFloat = 0
        for piece in usable {
            let sx = piece.pixelSize.width / piece.pointSize.width
            let sy = piece.pixelSize.height / piece.pointSize.height
            scale = max(scale, max(sx, sy))
        }
        guard scale > 0, scale.isFinite else { return nil }

        // 横 / 竖：两块屏中心水平距离 >= 垂直距离 → 左右拼；否则上下拼（单块默认左右）
        let horizontal: Bool
        if usable.count >= 2 {
            let first = usable[0].screenFrame
            let second = usable[1].screenFrame
            horizontal = abs(first.midX - second.midX) >= abs(first.midY - second.midY)
        } else {
            horizontal = true
        }

        // 先按屏幕位置定出「基准顺序」，按屏幕位置时直接用它；按选择顺序时按 selectionOrder 重排（相等回退基准顺序）
        var baseOrdered = Array(usable.enumerated())
        if horizontal {
            baseOrdered.sort { $0.element.screenFrame.midX < $1.element.screenFrame.midX }
        } else {
            // Cocoa y 向上：maxY 越大越靠上
            baseOrdered.sort { $0.element.screenFrame.maxY > $1.element.screenFrame.maxY }
        }
        var ordered: [Piece]
        switch order {
        case .screenPosition:
            ordered = baseOrdered.map(\.element)
        case .selectionOrder:
            // 用 uniquingKeysWith 而不是 uniqueKeysWithValues：重复 imageIndex 时不会 trap（保留先出现的）
            let baseRank: [Int: Int] = Dictionary(
                baseOrdered.enumerated().map { ($0.element.element.imageIndex, $0.offset) },
                uniquingKeysWith: { first, _ in first }
            )
            ordered = usable.sorted { lhs, rhs in
                if lhs.selectionOrder != rhs.selectionOrder { return lhs.selectionOrder < rhs.selectionOrder }
                return (baseRank[lhs.imageIndex] ?? 0) < (baseRank[rhs.imageIndex] ?? 0)
            }
        }

        // 统一像素比后的目标像素尺寸
        var sizes: [CGSize] = []
        for piece in ordered {
            sizes.append(CGSize(width: pixelSide(piece.pointSize.width, scale: scale),
                                height: pixelSide(piece.pointSize.height, scale: scale)))
        }

        var placed: [Placed] = []
        var offset: CGFloat = 0
        var crossExtent: CGFloat = 0
        for (index, piece) in ordered.enumerated() {
            let size = sizes[index]
            let placement = horizontal
                ? CGRect(x: offset, y: 0, width: size.width, height: size.height)   // 顶对齐
                : CGRect(x: 0, y: offset, width: size.width, height: size.height)   // 左对齐
            placed.append(Placed(imageIndex: piece.imageIndex, placement: placement, targetPixelSize: size))
            offset += horizontal ? size.width : size.height
            crossExtent = max(crossExtent, horizontal ? size.height : size.width)
        }
        let canvasSize = horizontal
            ? CGSize(width: offset, height: crossExtent)
            : CGSize(width: crossExtent, height: offset)
        return Plan(canvasSize: canvasSize, scale: scale, placed: placed)
    }

    /// 单边目标像素上限：极小点尺寸配极大像素比（脏输入）不能把 `Int(_:)` 撑爆
    private static let maximumPixelSide: CGFloat = 1_000_000

    /// 目标像素单边：点尺寸 × 像素比四舍五入，最小 1；非有限 / 非正值回退成 1
    private static func pixelSide(_ points: CGFloat, scale: CGFloat) -> Int {
        let scaled = points * scale
        guard scaled.isFinite, scaled > 0 else { return 1 }
        return max(Int(min(scaled, maximumPixelSide).rounded()), 1)
    }

    /// 有限性判定（NaN / ±inf 都算不合法）
    private static func isFiniteSize(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite
    }

    /// 拼接画布的点尺寸（像素尺寸 ÷ 统一后的像素比）
    static func canvasPointSize(of plan: Plan) -> CGSize {
        ComposedCanvasGeometry.canvasPointSize(pixelSize: plan.canvasSize, scale: plan.scale)
    }

    /// 某块参与拼接的图：屏幕视图坐标（点，左下原点）→ 拼接画布坐标（点，左下原点）。
    ///
    /// 映射关系：该屏视图里的选区 `viewRect` 对应画布上的 `placement`（像素、左上原点、顶对齐 / 左对齐），
    /// 画布点尺寸 = `canvasSize ÷ scale`；先归一化到选区内部 (u,v)，再落到 placement，
    /// 最后把像素翻到画布的「左下原点点坐标」（y 轴翻转）。几何是纯平移 + 缩放（无旋转）。
    /// 用于把各屏的矢量标注换算到「未标注合成底图」的文档坐标（跨屏拼成一张图的历史再编辑）。
    static func viewToCanvasTransform(plan: Plan, imageIndex: Int, viewRect: CGRect) -> CGAffineTransform? {
        guard let placed = plan.placed.first(where: { $0.imageIndex == imageIndex }) else { return nil }
        return ComposedCanvasGeometry.viewToCanvasTransform(viewRect: viewRect,
                                                            placement: placed.placement,
                                                            canvasPixelSize: plan.canvasSize,
                                                            scale: plan.scale)
    }

    /// 某块屏的矢量标注 → 拼接画布坐标（调 `viewToCanvasTransform` 做几何映射；颜色 / 线宽等不变）
    static func canvasAnnotations(_ annotations: [Annotation], plan: Plan,
                                  imageIndex: Int, viewRect: CGRect) -> [Annotation]? {
        guard let transform = viewToCanvasTransform(plan: plan, imageIndex: imageIndex, viewRect: viewRect) else {
            return nil
        }
        return annotations.map { $0.mapped(by: transform) }
    }

    /// 按方案把各块图（通常是已渲染标注的选区图）画进一张透明画布；低倍屏的块会被放大到统一像素比。
    static func compose(plan: Plan, images: [CGImage]) -> CGImage? {
        let width = Int(plan.canvasSize.width.rounded())
        let height = Int(plan.canvasSize.height.rounded())
        guard width > 0, height > 0 else { return nil }
        // 输出上下文沿用参与拼接的源图（屏幕色域）的 RGB 色彩空间：按放置顺序取第一张可透传的图；
        // 都没有 → DeviceRGB（旧行为）。两块屏色域不同时其余块由 CG 转换到这个色域
        let sources = plan.placed.compactMap { item -> CGImage? in
            images.indices.contains(item.imageIndex) ? images[item.imageIndex] : nil
        }
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: PixelColorSpace.output(for: sources),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        for item in plan.placed {
            guard images.indices.contains(item.imageIndex) else { continue }
            // placement 是左上原点像素；CGContext 是左下原点 → 翻 y
            let rect = CGRect(x: item.placement.minX,
                              y: CGFloat(height) - item.placement.maxY,
                              width: item.placement.width,
                              height: item.placement.height)
            ctx.draw(images[item.imageIndex], in: rect)
        }
        return ctx.makeImage()
    }
}
