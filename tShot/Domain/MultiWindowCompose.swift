import CoreGraphics

/// 多窗口截图的合成几何与拼图（纯函数，不依赖 AppKit / 窗口，可单测）。
///
/// 「独立截图」出图：每个窗口取完整窗口图（不裁剪屏幕外部分），按网格平铺拼在一起——**互不重叠**；
/// 排序按屏幕位置（上 → 下、左 → 右，行优先），2 个窗口 = 左右并排，3/4 个 = 2 列网格，更多按 √N 列；
/// 顶对齐 / 左对齐，放不满的格子保持透明；选了桌面壁纸底板时先铺壁纸（画布至少和整屏一样大，可看到壁纸）。
/// 「按实际遮罩出图」见 `maskedImage`。
enum MultiWindowCompose {
    /// 一块窗口的摆放方案
    struct Piece: Equatable {
        let windowID: CGWindowID
        /// 在画布上的像素矩形（左上原点）
        let placement: CGRect
    }

    /// 一次多窗口合成的完整方案
    struct Plan: Equatable {
        /// 画布像素尺寸
        let canvasSize: CGSize
        /// 画布像素 ÷ 点（= 屏幕像素比）
        let scale: CGFloat
        /// 摆放顺序：按屏幕位置（上 → 下、左 → 右，行优先）平铺
        let pieces: [Piece]
        /// 是否先铺桌面壁纸底图（选了桌面）
        let fillsDesktopBackground: Bool
    }

    /// 算出平铺方案；选择为空 / 像素比无效 → nil。
    /// - Parameters:
    ///   - selection: 多窗口选择（全局 Cocoa 点）
    ///   - scale: 屏幕像素比（点 → 像素）
    static func plan(selection: MultiWindowSelection, scale: CGFloat) -> Plan? {
        guard scale > 0 else { return nil }
        let ordered = selection.windows
            .filter { $0.fullFrame.width > 0 && $0.fullFrame.height > 0 }
            .sorted { lhs, rhs in
                // 屏幕位置阅读顺序：上边更靠上的在前；同高按左边更靠左的在前（top → bottom / left → right）
                if lhs.fullFrame.maxY != rhs.fullFrame.maxY { return lhs.fullFrame.maxY > rhs.fullFrame.maxY }
                if lhs.fullFrame.minX != rhs.fullFrame.minX { return lhs.fullFrame.minX < rhs.fullFrame.minX }
                return lhs.windowID < rhs.windowID
            }
        guard !ordered.isEmpty || selection.includesDesktop else { return nil }

        let count = ordered.count
        let columns = count <= 1 ? max(count, 1) : Int(Double(count).squareRoot().rounded(.up))
        let rows = count == 0 ? 0 : Int((Double(count) / Double(columns)).rounded(.up))

        var sizes: [CGSize] = []
        for target in ordered {
            let width = max(1, Int((target.fullFrame.width * scale).rounded()))
            let height = max(1, Int((target.fullFrame.height * scale).rounded()))
            sizes.append(CGSize(width: width, height: height))
        }

        // 网格：列宽 / 行高取该列 / 行最大；后面放不满的格子保持透明
        var columnWidths = [CGFloat](repeating: 0, count: columns)
        var rowHeights = [CGFloat](repeating: 0, count: rows)
        for (index, size) in sizes.enumerated() {
            let column = index % columns
            let row = index / columns
            columnWidths[column] = max(columnWidths[column], size.width)
            rowHeights[row] = max(rowHeights[row], size.height)
        }
        var columnX = [CGFloat](repeating: 0, count: columns)
        var runningX: CGFloat = 0
        for column in 0..<columns {
            columnX[column] = runningX
            runningX += columnWidths[column]
        }
        var rowY = [CGFloat](repeating: 0, count: rows)
        var runningY: CGFloat = 0
        for row in 0..<rows {
            rowY[row] = runningY
            runningY += rowHeights[row]
        }

        var pieces: [Piece] = []
        for (index, target) in ordered.enumerated() {
            let column = index % columns
            let row = index / columns
            let size = sizes[index]
            // 顶对齐、左对齐（左上原点像素）
            let placement = CGRect(x: columnX[column], y: rowY[row],
                                   width: size.width, height: size.height)
            pieces.append(Piece(windowID: target.windowID, placement: placement))
        }

        var canvasWidth = max(runningX, 1)
        var canvasHeight = max(runningY, 1)
        if selection.includesDesktop {
            // 壁纸底板：画布至少整屏大小（没有窗口时 = 整屏壁纸；有窗口时窗口从左上开始平铺，空白处露壁纸）
            let screenWidth = max(1, (selection.screenFrame.width * scale).rounded())
            let screenHeight = max(1, (selection.screenFrame.height * scale).rounded())
            canvasWidth = max(canvasWidth, screenWidth)
            canvasHeight = max(canvasHeight, screenHeight)
        }
        return Plan(canvasSize: CGSize(width: canvasWidth, height: canvasHeight), scale: scale,
                    pieces: pieces, fillsDesktopBackground: selection.includesDesktop)
    }

    /// 「按实际遮罩出图」用：从冻结屏裁出来的画布图里只保留选中窗口矩形内的实际像素，其余透明。
    /// 选了桌面底板 → 整屏都在遮罩内，原样返回（整屏所见）。
    /// - Parameters:
    ///   - selection: 多窗口选择（画布 = `selection.canvasRect` 的全局坐标）
    ///   - croppedCanvas: 按 `canvasRect` 从该屏冻结快照裁出来的图（像素尺寸可能与 点×scale 有取整差，按实际宽高换算）
    static func maskedImage(selection: MultiWindowSelection, croppedCanvas: CGImage) -> CGImage? {
        guard let canvas = selection.canvasRect, canvas.width > 0, canvas.height > 0,
              croppedCanvas.width > 0, croppedCanvas.height > 0 else { return nil }
        if selection.includesDesktop { return croppedCanvas }

        let width = croppedCanvas.width
        let height = croppedCanvas.height
        let scaleX = CGFloat(width) / canvas.width
        let scaleY = CGFloat(height) / canvas.height
        // 输出上下文沿用冻结屏裁剪图的 RGB 色彩空间（P3 屏保持 P3）；非 RGB → DeviceRGB（旧行为）
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: PixelColorSpace.output(for: croppedCanvas),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))

        // 选中窗口矩形（同一方向多个矩形 → nonzero 绕数即并集，重叠不会互相抵消）
        let clipPath = CGMutablePath()
        var hasRect = false
        for target in selection.windows {
            let frame = target.frame
            guard !frame.isNull, frame.width > 0, frame.height > 0 else { continue }
            let left = ((frame.minX - canvas.minX) * scaleX).rounded()
            let right = ((frame.maxX - canvas.minX) * scaleX).rounded()
            let top = ((canvas.maxY - frame.maxY) * scaleY).rounded()
            let bottom = ((canvas.maxY - frame.minY) * scaleY).rounded()
            let rect = CGRect(x: left,
                              y: CGFloat(height) - bottom,   // 左上原点 → CGContext 左下原点
                              width: max(1, right - left),
                              height: max(1, bottom - top))
            clipPath.addRect(rect)
            hasRect = true
        }
        guard hasRect else { return nil }
        ctx.addPath(clipPath)
        ctx.clip()
        ctx.draw(croppedCanvas, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    /// 画布（含壁纸底图）的输出上下文色彩空间：按平铺顺序取第一张能透传的 RGB 源图（窗口抓图优先，
    /// 没有窗口才看壁纸）→ DeviceRGB。合成画布只有一个色域，其余来源由 CG 转换到它。
    private static func outputColorSpace(plan: Plan, windowImages: [CGWindowID: CGImage],
                                         background: CGImage?) -> CGColorSpace {
        var sources: [CGImage] = []
        for piece in plan.pieces {
            if let image = windowImages[piece.windowID] { sources.append(image) }
        }
        if let background { sources.append(background) }
        return PixelColorSpace.output(for: sources)
    }

    /// 画布上的窗口映射：窗口完整 frame 在遮罩视图里的矩形 + 视图点 → 画布点变换
    struct WindowMapping: Equatable {
        let viewRect: CGRect
        let transform: CGAffineTransform
    }

    /// 平铺画布的点尺寸（画布像素 ÷ 像素比）
    static func canvasPointSize(of plan: Plan) -> CGSize {
        ComposedCanvasGeometry.canvasPointSize(pixelSize: plan.canvasSize, scale: plan.scale)
    }

    /// 某个窗口：遮罩视图点坐标（窗口 fullFrame 对应矩形 `fullViewRect`）→ 平铺画布点坐标
    static func viewToCanvasTransform(plan: Plan, windowID: CGWindowID,
                                      fullViewRect: CGRect) -> CGAffineTransform? {
        guard let piece = plan.pieces.first(where: { $0.windowID == windowID }) else { return nil }
        return ComposedCanvasGeometry.viewToCanvasTransform(viewRect: fullViewRect,
                                                            placement: piece.placement,
                                                            canvasPixelSize: plan.canvasSize,
                                                            scale: plan.scale)
    }

    /// 把遮罩视图坐标里的矢量标注换算到平铺画布点坐标（独立截图文档用）。
    /// - 每条标注落到「中心点所在的窗口」（按传入窗口顺序，通常前 → 后；重叠窗口选前面的）；
    /// - 中心不在任何窗口里时，选与标注包围盒交叠面积最大的窗口；
    /// - 与所有窗口都不相交的标注（画在窗口外空白处，原出图也会被裁掉）直接丢弃；
    /// - 只做几何映射（`Annotation.mapped(by:)`），线宽 / 字号 / 颜色 / id 不变。
    /// 限制：跨多个窗口的标注只归属一个窗口，不会像原逐窗烧录那样在多块窗口图里各裁一份。
    static func canvasAnnotations(_ annotations: [Annotation], windows: [WindowMapping]) -> [Annotation] {
        guard !windows.isEmpty else { return [] }
        var result: [Annotation] = []
        result.reserveCapacity(annotations.count)
        for annotation in annotations {
            guard let box = approximateBounds(of: annotation), !box.isNull else { continue }
            let center = CGPoint(x: box.midX, y: box.midY)
            if let hit = windows.firstIndex(where: { $0.viewRect.contains(center) }) {
                result.append(annotation.mapped(by: windows[hit].transform))
                continue
            }
            let padded = box.insetBy(dx: -1, dy: -1)
            var bestIndex: Int?
            var bestScore: CGFloat = 0
            for (index, mapping) in windows.enumerated() {
                let overlap = padded.intersection(mapping.viewRect)
                guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { continue }
                let score = overlap.width * overlap.height
                if score > bestScore {
                    bestScore = score
                    bestIndex = index
                }
            }
            guard let bestIndex else { continue }
            result.append(annotation.mapped(by: windows[bestIndex].transform))
        }
        return result
    }

    /// 标注在视图坐标里的近似包围盒（带线宽余量）：用于归属窗口判定
    private static func approximateBounds(of annotation: Annotation) -> CGRect? {
        let rect: CGRect
        switch annotation.shape {
        case .rectangle(let r), .ellipse(let r), .redaction(let r, _), .text(let r, _, _):
            rect = r
        case .arrow(let from, let to), .line(let from, let to):
            rect = CGRect(x: min(from.x, to.x), y: min(from.y, to.y),
                          width: abs(to.x - from.x), height: abs(to.y - from.y))
        case .brush(let points), .highlighter(let points):
            guard let first = points.first else { return nil }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for point in points.dropFirst() {
                minX = min(minX, point.x); maxX = max(maxX, point.x)
                minY = min(minY, point.y); maxY = max(maxY, point.y)
            }
            rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        case .step(let center, _):
            rect = AnnotationGeometry.stepRect(center: center, lineWidth: annotation.lineWidth)
        }
        let pad = max(annotation.lineWidth / 2, 2)
        return rect.insetBy(dx: -pad, dy: -pad)
    }

    /// 按平铺方案把完整窗口抓图（+ 可选壁纸底图）拼成一张 RGBA 画布（互不重叠）。
    /// - Parameters:
    ///   - plan: `plan(selection:scale:)` 的结果
    ///   - windowImages: 窗口号 → 完整窗口抓图（像素尺寸以实际返回为准）
    ///   - background: 选了桌面时的壁纸底图（应已是画布像素尺寸；nil = 不铺底、保持透明）
    /// - Returns: 合成画布；窗口抓图缺失时该窗口位置留空；建上下文失败 → nil
    static func compose(plan: Plan, windowImages: [CGWindowID: CGImage], background: CGImage?) -> CGImage? {
        let width = Int(plan.canvasSize.width.rounded())
        let height = Int(plan.canvasSize.height.rounded())
        guard width > 0, height > 0 else { return nil }
        // 输出上下文沿用窗口抓图（屏幕色域）的色彩空间；没有可透传的 → DeviceRGB（旧行为）
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: outputColorSpace(plan: plan, windowImages: windowImages, background: background),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))

        // 先铺壁纸（如有），再把各窗口完整抓图画到各自网格位置（互不重叠）
        if plan.fillsDesktopBackground, let background {
            ctx.draw(background, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        for piece in plan.pieces {
            guard let image = windowImages[piece.windowID] else { continue }
            // placement 是「左上原点像素」，CGContext 是左下原点 → 翻 y
            let rect = CGRect(x: piece.placement.minX, y: CGFloat(height) - piece.placement.maxY,
                              width: piece.placement.width, height: piece.placement.height)
            ctx.draw(image, in: rect)
        }
        return ctx.makeImage()
    }
}
