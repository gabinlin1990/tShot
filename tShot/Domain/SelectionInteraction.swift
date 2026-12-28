import CoreGraphics

/// 鼠标按下（工具栏、色盘、文本编辑这些上层 UI 判定之后）该进入的交互状态。
/// 从 `SelectionView.mouseDown` 的 ②–⑦ 判定顺序原样抽出，纯函数、不依赖 AppKit、可单测。
enum SelectionPress: Equatable {
    case resizeSelectedAnnotation(handle: AnnotationHandle)   // 抓住选中标注的手柄
    case drawNew(tool: AnnotationTool)                         // 激活工具 + 点在选区内 → 画新标注
    case moveAnnotation(index: Int)                            // 没工具 + 点中已有标注主体
    case lockedSelection                                       // 已有标注 + 没点手柄 → 大选区锁定（只取消选中）
    case resizingSelection(handle: SelectionGeometry.Handle)  // 选区手柄（八向拉伸）
    case movingSelection                                       // 选区内部（整体移动）
    case creatingSelection                                     // 空白处 / 选区外 → 重新框选
}

/// 选区/标注交互的纯决策逻辑（与视图状态解耦，可单测）。
enum SelectionInteraction {
    /// 按下点 → 交互结果。判定顺序即优先级（iShot 式：描边选中/拖动，框内继续叠加画）：
    /// ② 选中标注的手柄 > ③ 已有标注的**边缘**命中（方框/文本/马赛克=边框带；箭头/画笔=整条线；后画的在上）
    /// > ④ 没工具时点中标注主体（框内也认）→ 选中/拖动
    /// > ⑤ 选区手柄（只吃外侧 / 边框线；有标注也能拉，标注不动）> ⑥ 激活工具 + 选区内（空白或旧框内部）→ 画新的
    /// > ⑦ 有标注则锁定大选区 > ⑧ 选区内部整体移动 > ⑨ 空白处重新拉选区
    static func press(at point: CGPoint,
                      selection: CGRect,
                      annotations: [Annotation],
                      selectedAnnotationIndex: Int?,
                      activeTool: AnnotationTool?,
                      allowsMovingSelectionWithAnnotations: Bool = false,
                      measure: MeasureHitContext = .none) -> SelectionPress {
        // ② 选中标注的手柄：不论工具是否激活，抓住手柄就能拉伸/改大小（画的优先级让给手柄）
        //    测量线：数字标签手柄 > 两端端点 > 线身（`handle` 里按这个顺序判）
        if let index = selectedAnnotationIndex, annotations.indices.contains(index),
           let handle = handle(at: point, for: annotations[index], measure: measure) {
            return .resizeSelectedAnnotation(handle: handle)
        }

        // ②.5 橡皮擦工具：选区内按下优先擦（不被已有标注的边缘 / 主体命中抢走）
        if activeTool == .eraser, !selection.isNull, selection.contains(point) {
            if case .handle(let handle) = SelectionGeometry.hitTest(point, in: selection),
               !SelectionGeometry.isStrictlyInside(point, in: selection) {
                return .resizingSelection(handle: handle)
            }
            return .drawNew(tool: .eraser)
        }

        // ③ 边缘命中已有标注 → 选中并拖动它（倒序：后画的在上层）。
        //    方框/文本/马赛克只有**边框带**算命中，框内部留给叠加画（比如在马赛克上写文本）；
        //    箭头/画笔本身是线条，整条都算边。
        for index in annotations.indices.reversed()
            where edgeHit(at: point, annotation: annotations[index], measure: measure) {
            return .moveAnnotation(index: index)
        }

        // ④ 没选工具时：点中已有标注主体（框内部也算）→ 选中并拖动它
        if activeTool == nil {
            for index in annotations.indices.reversed() where bodyHit(at: point, annotation: annotations[index]) {
                return .moveAnnotation(index: index)
            }
        }

        // ⑤ 选区手柄（**只吃外侧 / 边框线**）：已经有标注也能拖手柄改选区大小（标注不删，超出选区的部分不裁剪）。
        //    排在「激活工具 + 选区内」前面：工具还开着（画完不退出）时拖外侧手柄是拉伸选区，不是画新标注。
        //    但严格在选区内侧按下不算手柄（`hitTest` 的 8pt 容差内外两侧都返回 `.handle`，这里再筛掉内侧）：
        //    内侧近角 / 近边的点放行给 ⑥ 画标注 / ⑦ 锁定 / ⑧ 移动选区
        if !selection.isNull,
           case .handle(let handle) = SelectionGeometry.hitTest(point, in: selection),
           !SelectionGeometry.isStrictlyInside(point, in: selection) {
            return .resizingSelection(handle: handle)
        }

        // ⑥ 选着工具 + 点在选区内（空白或旧标注框内部都行）→ 按当前工具效果画新标注（可叠加）
        if let tool = activeTool, !selection.isNull, selection.contains(point) {
            return .drawNew(tool: tool)
        }

        // ⑦ 已经有标注（且没点外侧手柄）→ 大选区锁定：不允许移动 / 重新框选
        //    历史编辑窗口例外：标注锚在画布上，选区只是导出裁切框 → 允许移动选区（不清标注）
        if !annotations.isEmpty, !allowsMovingSelectionWithAnnotations {
            return .lockedSelection
        }

        // ⑧ 点在外侧手柄之外、选区内部（含内侧的 8pt 手柄带）→ 整体移动选区。
        //    内侧近手柄的点在 ⑤ 被放行下来时 `hitTest` 仍返回 `.handle`（不是 `.inside`），这里一并算内部，
        //    否则会掉到 ⑨ 把选区重置成新建
        if !selection.isNull {
            switch SelectionGeometry.hitTest(point, in: selection) {
            case .inside, .handle: return .movingSelection
            case .outside: break
            }
        }

        // ⑨ 空白处（或选区外）按下 → 重新拉一个选区
        return .creatingSelection
    }

    /// 点中的已有标注下标（倒序：后画的在上层；先判边缘再判主体）——⌘/⇧ 多选切换用
    static func annotationIndex(at point: CGPoint, annotations: [Annotation],
                                measure: MeasureHitContext = .none) -> Int? {
        for index in annotations.indices.reversed()
            where edgeHit(at: point, annotation: annotations[index], measure: measure) {
            return index
        }
        for index in annotations.indices.reversed() where bodyHit(at: point, annotation: annotations[index]) {
            return index
        }
        return nil
    }

    /// 标注手柄命中：方框/椭圆/马赛克 → 四角；箭头/直线 → 两端；画笔没有手柄；文本自动尺寸（随字数长）也没有手柄。
    /// 测量线多一个数字标签手柄，且**标签优先于端点**（标签热区 ≥ 20 点，细线也好点中）
    static func handle(at point: CGPoint, for annotation: Annotation,
                       measure: MeasureHitContext = .none) -> AnnotationHandle? {
        switch annotation.shape {
        case .rectangle(let rect), .ellipse(let rect), .redaction(let rect, _):
            return AnnotationGeometry.rectHandle(at: point, in: rect)
        case .arrow(let tail, let tip):
            return AnnotationGeometry.arrowHandle(at: point, from: tail, to: tip)
        case .line(let tail, let tip):
            if measureLabelHit(at: point, annotation: annotation, measure: measure) { return .measureLabel }
            return AnnotationGeometry.arrowHandle(at: point, from: tail, to: tip)
        case .brush, .highlighter, .text, .step:
            return nil
        }
    }

    /// 按下的点是否落在测量线的数字标签热区内（非测量线恒为 false）
    static func measureLabelHit(at point: CGPoint, annotation: Annotation,
                                measure: MeasureHitContext = .none) -> Bool {
        guard annotation.isMeasureLine,
              let layout = MeasureAnnotation.labelLayout(for: annotation, pixelScale: measure.pixelScale,
                                                         bounds: measure.labelBounds) else { return false }
        return layout.hitRect.contains(point)
    }

    /// 悬停光标语义（纯判定）：可抓 → 张开抓手；其余 → 箭头。
    /// 注：遮罩上真正用的细分光标（十字准星 / 八向拉伸 / 闭手）在 `SelectionCursor`，
    /// 它直接复用下面的 `press` 判定，保证"光标提示"和"按下去干什么"一致；这里保留给老的断言用。
    enum HoverCursor: Equatable {
        case arrow
        case grab
    }

    /// 鼠标悬停在该点时：选中标注的手柄 / 标注边缘（方框/文本/马赛克边框带、箭头/画笔线身）/
    /// 没工具时的标注主体 → 可抓（抓手）；其余空白 → 箭头。
    static func hoverCursor(at point: CGPoint,
                            selection: CGRect,
                            annotations: [Annotation],
                            selectedAnnotationIndex: Int?,
                            activeTool: AnnotationTool?,
                            measure: MeasureHitContext = .none) -> HoverCursor {
        // 选中标注的手柄
        if let index = selectedAnnotationIndex, annotations.indices.contains(index),
           handle(at: point, for: annotations[index], measure: measure) != nil {
            return .grab
        }
        // 边缘命中（与 press 的 ③ 一致）
        for index in annotations.indices.reversed()
            where edgeHit(at: point, annotation: annotations[index], measure: measure) {
            return .grab
        }
        // 没选工具时：框内主体也能抓（与 press 的 ④ 一致）
        if activeTool == nil {
            for index in annotations.indices.reversed() where bodyHit(at: point, annotation: annotations[index]) {
                return .grab
            }
        }
        return .arrow
    }

    /// 边缘命中（iShot 式）：
    /// - 方框 / 椭圆 / 文本 / 马赛克：框的**边框带**算命中（内部不算 → 工具激活时可在框内继续叠加画新的）
    /// - 箭头 / 直线 / 画笔：本身就是线条，整条都算"边"
    /// - 测量线：除了线身，数字标签热区也算（点标签就能选中这条线，选中后标签才是可拖手柄）
    static func edgeHit(at point: CGPoint, annotation: Annotation,
                        measure: MeasureHitContext = .none) -> Bool {
        switch annotation.shape {
        case .rectangle(let rect):
            return isNearBorder(point, rect: rect, tolerance: max(4, annotation.lineWidth / 2 + 2))
        case .ellipse(let rect):
            return AnnotationGeometry.hitTestEllipseBorder(
                at: point, in: rect, tolerance: max(4, annotation.lineWidth / 2 + 2)
            )
        case .text(let rect, _, _):
            return isNearBorder(point, rect: rect, tolerance: 6)
        case .redaction(let rect, _):
            return isNearBorder(point, rect: rect, tolerance: 6)
        case .arrow(let tail, let tip):
            return AnnotationGeometry.hitTestArrow(at: point, from: tail, to: tip, lineWidth: annotation.lineWidth)
        case .line(let start, let end):
            if measureLabelHit(at: point, annotation: annotation, measure: measure) { return true }
            return AnnotationGeometry.hitTestLine(at: point, from: start, to: end, lineWidth: annotation.lineWidth)
        case .brush(let points):
            return AnnotationGeometry.hitTestBrush(at: point, points: points, lineWidth: annotation.lineWidth)
        case .highlighter(let points):
            return AnnotationGeometry.hitTestBrush(at: point, points: points, lineWidth: annotation.lineWidth)
        case .step(let center, _):
            return AnnotationGeometry.hitTestStep(at: point, center: center, lineWidth: annotation.lineWidth)
        }
    }

    /// 点在矩形边框的容差带内（外扩 tolerance 内、内缩 tolerance 之外）
    private static func isNearBorder(_ point: CGPoint, rect: CGRect, tolerance: CGFloat) -> Bool {
        let outer = rect.insetBy(dx: -tolerance, dy: -tolerance)
        guard outer.contains(point) else { return false }
        let inner = rect.insetBy(dx: tolerance, dy: tolerance)
        if inner.width > 0, inner.height > 0, inner.contains(point) { return false }
        return true
    }

    /// 标注主体命中
    static func bodyHit(at point: CGPoint, annotation: Annotation) -> Bool {
        switch annotation.shape {
        case .rectangle(let rect), .text(let rect, _, _), .redaction(let rect, _):
            return AnnotationGeometry.hitTestRect(at: point, in: rect)
        case .ellipse(let rect):
            return AnnotationGeometry.hitTestEllipse(at: point, in: rect, tolerance: 4)
        case .arrow(let tail, let tip):
            return AnnotationGeometry.hitTestArrow(at: point, from: tail, to: tip, lineWidth: annotation.lineWidth)
        case .line(let start, let end):
            return AnnotationGeometry.hitTestLine(at: point, from: start, to: end, lineWidth: annotation.lineWidth)
        case .brush(let points):
            return AnnotationGeometry.hitTestBrush(at: point, points: points, lineWidth: annotation.lineWidth)
        case .highlighter(let points):
            return AnnotationGeometry.hitTestBrush(at: point, points: points, lineWidth: annotation.lineWidth)
        case .step(let center, _):
            return AnnotationGeometry.hitTestStep(at: point, center: center, lineWidth: annotation.lineWidth)
        }
    }

    /// 双击要重新编辑的文本标注：按框命中（带容差），只认 `.text`，重叠时取上层（后画的）
    static func textAnnotationIndex(at point: CGPoint, annotations: [Annotation]) -> Int? {
        for index in annotations.indices.reversed() {
            guard case .text(let rect, _, _) = annotations[index].shape else { continue }
            if AnnotationGeometry.hitTestRect(at: point, in: rect) { return index }
        }
        return nil
    }
}
