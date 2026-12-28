import CoreGraphics

/// 跨屏选区的几何换算（纯函数，不依赖 AppKit 窗口和事件，可单测）。
///
/// ## 跨屏选区是怎么做的（方案与取舍）
/// 每块屏一个遮罩窗口 + 一个 `SelectionView`，这一点不变。跨屏的做法是：
/// 1. **选区只在起始屏那个视图里维护**（视图坐标），但拖框 / 拉伸时不再把鼠标点夹回本屏 `bounds`，
///    所以选区矩形可以越过本屏边缘，一路延伸到相邻屏（AppKit 的鼠标拖动是隐式捕获的，
///    指针跑出窗口后事件仍然发给按下时的那个窗口，`convert(event.locationInWindow, from: nil)`
///    会自然给出超出 `bounds` 的坐标）。这比"拖动中途把控制权交给另一块屏的视图"简单得多，
///    也没有跨窗口事件转发的时序问题（后者要处理 mouseUp 落在哪块屏、光标捕获怎么交接）。
/// 2. 相邻屏的遮罩视图只做**显示**：控制器把选区的全局坐标广播过去，各视图把落在自己屏上的那一块
///    高亮画出来（`SelectionView.crossScreenHighlight`），不做交互。
/// 3. 确认 / 保存 / 贴图时把选区换算成全局屏幕坐标，交给这里算出一份「拼接方案」：
///    与选区相交的每块屏各裁一块（用它自己的冻结整屏图，`ScreenCapturer` 的贴图白名单逻辑不变），
///    再按各屏在全局坐标里的相对位置拼到一张画布上。
/// 4. 标注仍然只有起始屏那一份，坐标是起始屏视图的局部坐标，导出时乘 `annotationTransform` 落到画布上。
///
/// 取舍说明：解耦成「纯几何方案 + 控制器按方案裁/拼」的好处是跨屏的正确性（裁剪 rect、画布尺寸、
/// 放置位置、1x/2x 混用的换算）全都能在命令行单测里验证；代价是标注只能画在起始屏那一屏上
/// （跨屏图上相邻屏那段没有预览标注），以及马赛克取样只覆盖起始屏。
enum CrossScreenCompose {
    /// 一块屏的几何信息（全局屏幕坐标 + 它的冻结整屏图尺寸）
    struct ScreenSpec: Equatable {
        /// 这块屏的 frame（全局屏幕坐标，点，左下原点）
        let frame: CGRect
        /// 这块屏冻结整屏图的像素尺寸（1x / 2x 可能不同）
        let pixelSize: CGSize

        init(frame: CGRect, pixelSize: CGSize) {
            self.frame = frame
            self.pixelSize = pixelSize
        }
    }

    /// 一块屏的裁剪 + 放置
    struct Piece: Equatable {
        /// 取自 `screens` 里的下标
        let screenIndex: Int
        /// 在源图里裁哪一块（像素、左上原点，直接给 `CGImage.cropping(to:)`）
        let crop: CGRect
        /// 裁下来的图放到画布的哪里（像素、左上原点）。1x 屏在 2x 画布上会被放到更大的矩形里（放大）
        let placement: CGRect
    }

    /// 一次跨屏合成的完整方案
    struct Plan: Equatable {
        /// 实际会出图的选区（全局点，已裁到屏幕并集；拖到屏幕外的部分被截掉）
        let selection: CGRect
        /// 合成画布像素尺寸
        let canvasSize: CGSize
        /// 画布像素 ÷ 点（参与拼接的屏里最大的那个像素比）
        let scale: CGFloat
        /// 每块屏的裁剪与放置（按传入 screens 的顺序）
        let pieces: [Piece]

        /// 真的跨屏了吗（>1 块）
        var isMultiScreen: Bool { pieces.count > 1 }
    }

    /// 算出一份拼接方案。
    /// - Parameters:
    ///   - selection: 选区，全局屏幕坐标（点，左下原点）；可以超出屏幕边缘
    ///   - screens: 所有屏幕（顺序即 `pieces.screenIndex` 的含义）
    /// - Returns: 没有任何屏与选区相交（或选区为空、屏幕信息不全）时返回 nil
    static func plan(selection: CGRect, screens: [ScreenSpec]) -> Plan? {
        let wanted = selection.standardized
        guard wanted.width > 0, wanted.height > 0, isFiniteRect(wanted) else { return nil }

        var portions: [(index: Int, rect: CGRect, crop: CGRect, spec: ScreenSpec)] = []
        for (index, spec) in screens.enumerated() {
            // 屏幕信息必须有限：`>= 1` 挡不住 inf（会给出 scale = inf 的假方案）
            guard spec.frame.width > 0, spec.frame.height > 0,
                  spec.pixelSize.width >= 1, spec.pixelSize.height >= 1,
                  isFiniteRect(spec.frame), isFiniteSize(spec.pixelSize) else { continue }
            let portion = wanted.intersection(spec.frame)
            // 至少要有 1 点 × 1 点的交集：再小也裁不出像素（也避免只有一条边"擦过"屏幕就带进一块）
            guard !portion.isNull, portion.width >= 1, portion.height >= 1 else { continue }
            guard let crop = CaptureGeometry.pixelRect(for: portion,
                                                       screenFrame: spec.frame,
                                                       imageSize: spec.pixelSize) else { continue }
            portions.append((index, portion, crop, spec))
        }
        guard !portions.isEmpty else { return nil }

        // 有效选区 = 各屏相交部分的并集（拖到屏幕外的部分直接丢掉）
        var effective = portions[0].rect
        for portion in portions.dropFirst() {
            effective = effective.union(portion.rect)
        }

        // 画布像素比 = 参与拼接的屏里最大的像素比：1x + 2x 混用时统一按 2x 出图（1x 那块放大），
        // 这样画布上的点坐标和屏幕上的点坐标一一对应，拼接位置不会因为像素密度不同而错位。
        var scale: CGFloat = 0
        for portion in portions {
            let factorX = portion.spec.pixelSize.width / portion.spec.frame.width
            let factorY = portion.spec.pixelSize.height / portion.spec.frame.height
            scale = max(scale, max(factorX, factorY))
        }
        guard scale > 0, scale.isFinite else { return nil }

        // 单屏：完全沿用旧的裁剪结果（尺寸 = 裁剪矩形 size，原点归零），不重采样、不二次取整，
        // 保证普通单屏截图和改跨屏之前逐像素一致。
        if portions.count == 1 {
            let only = portions[0]
            return Plan(
                selection: effective,
                canvasSize: only.crop.size,
                scale: scale,
                pieces: [
                    Piece(screenIndex: only.index,
                          crop: only.crop,
                          placement: CGRect(origin: .zero, size: only.crop.size))
                ]
            )
        }

        // 多屏：放置矩形用「先把两条边各自舍入、再相减」算，
        // 相邻两块的公共边因此严格相等 —— 拼出来既不会出现 1px 缝，也不会重叠。
        var pieces: [Piece] = []
        for portion in portions {
            let left = ((portion.rect.minX - effective.minX) * scale).rounded()
            let right = ((portion.rect.maxX - effective.minX) * scale).rounded()
            let top = ((effective.maxY - portion.rect.maxY) * scale).rounded()
            let bottom = ((effective.maxY - portion.rect.minY) * scale).rounded()
            let placement = CGRect(x: left, y: top,
                                   width: max(1, right - left),
                                   height: max(1, bottom - top))
            pieces.append(Piece(screenIndex: portion.index, crop: portion.crop, placement: placement))
        }

        // 画布尺寸 = 所有放置矩形的并集（正常就是 round(选区 × scale)，
        // 非整数像素比时用它兜底，保证任何一块都不会被画布裁掉）
        var bounds = CGRect.null
        for piece in pieces {
            bounds = bounds.union(piece.placement)
        }
        let canvasSize = CGSize(width: max(1, bounds.maxX), height: max(1, bounds.maxY))

        return Plan(selection: effective, canvasSize: canvasSize, scale: scale, pieces: pieces)
    }

    /// 有限性判定（NaN / ±inf 都算不合法）
    private static func isFiniteRect(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite && rect.size.width.isFinite && rect.size.height.isFinite
    }

    private static func isFiniteSize(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite
    }

    /// 某块屏的「视图坐标（点，左下原点）→ 合成画布坐标（像素，左下原点、y 向上）」的仿射变换。
    /// 标注坐标是起始屏视图的局部坐标：乘上它（`AnnotationRenderer.render(on:transform:annotations:)`）
    /// 就落到了画布上该屏的位置。
    static func annotationTransform(plan: Plan, screenFrame: CGRect) -> CGAffineTransform {
        CGAffineTransform(
            a: plan.scale, b: 0, c: 0, d: plan.scale,
            tx: (screenFrame.minX - plan.selection.minX) * plan.scale,
            ty: (screenFrame.minY - plan.selection.minY) * plan.scale
        )
    }
}
