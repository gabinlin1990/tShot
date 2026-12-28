import Cocoa

// 标注草稿的生成 / 落成 / 平移 / 手柄改形
extension SelectionView {
    // MARK: - 标注草稿 / 编辑

    func updateDraft(to point: CGPoint) {
        guard var draft = drag.draftAnnotation else { return }
        let inner = clampedToSelection(point)
        switch draft.shape {
        case .rectangle:
            draft.shape = .rectangle(SelectionGeometry.rect(from: drag.anchor, to: inner))
        case .ellipse:
            draft.shape = .ellipse(rect: SelectionGeometry.rect(from: drag.anchor, to: inner))
        case .arrow:
            draft.shape = .arrow(from: drag.anchor, to: inner)
        case .line:
            draft.shape = .line(from: drag.anchor, to: inner)
        case .brush(let points):
            var updated = points
            if let last = updated.last, hypot(inner.x - last.x, inner.y - last.y) >= 1.5 {
                updated.append(inner)
            }
            draft.shape = .brush(points: updated)
        case .highlighter(let points):
            var updated = points
            if let last = updated.last, hypot(inner.x - last.x, inner.y - last.y) >= 1.5 {
                updated.append(inner)
            }
            draft.shape = .highlighter(points: updated)
        case .text, .step, .redaction:
            break
        }
        drag.draftAnnotation = draft
    }

    /// 橡皮擦拖动：把本次落点加入擦除路径，并从按下前快照重算（不累积破坏原始笔迹点）
    func updateEraser(to point: CGPoint) {
        let inner = clampedToSelection(point)
        if let last = drag.eraserPath.last {
            if hypot(inner.x - last.x, inner.y - last.y) < 1.5 { return }
            drag.eraserPath.append(inner)
        } else {
            drag.eraserPath = [inner]
        }
        let radius = max(4, style(for: .eraser).lineWidth / 2)
        let erased = AnnotationGeometry.erasing(drag.eraseBaseAnnotations, along: drag.eraserPath, radius: radius)
        annotations = erased
        // 擦除可能删掉 / 拆分了已选中的标注：把不存在的选中 id 移出选中集合
        session.retainSelection(in: Set(annotations.map(\.id)))
        needsDisplay = true
    }

    /// 松手：够大才落成正式标注，并让它保持选中（焦点留在刚画的标注上）
    func finishDraft() {
        guard let draft = drag.draftAnnotation else { return }
        drag.draftAnnotation = nil

        // 打码工具：拖动时是矩形预览，落成打码区域（样式取工具当前选的类型）
        var finalDraft = draft
        if session.activeTool == .mosaic, case .rectangle(let rect) = draft.shape {
            finalDraft.shape = .redaction(rect: rect, style: styleStore.redactionStyle)
        }

        guard isAnnotationUsable(finalDraft) else { return }
        performEdit {
            annotations.append(finalDraft)
            session.didAddAnnotation(id: finalDraft.id)
            syncStyleFromSelectedAnnotation()
        }
        recordStyleUsage(finalDraft)
    }

    func isAnnotationUsable(_ annotation: Annotation) -> Bool {
        switch annotation.shape {
        case .rectangle(let rect):
            return rect.width >= 3 && rect.height >= 3
        case .ellipse(let rect):
            return rect.width >= 3 && rect.height >= 3
        case .arrow(let tail, let tip):
            return hypot(tip.x - tail.x, tip.y - tail.y) >= 5
        case .line(let start, let end):
            return hypot(end.x - start.x, end.y - start.y) >= 5
        case .brush(let points), .highlighter(let points):
            guard points.count >= 2 else { return false }
            var length: CGFloat = 0
            for index in 0..<(points.count - 1) {
                length += hypot(points[index + 1].x - points[index].x, points[index + 1].y - points[index].y)
            }
            return length >= 3
        case .text(let rect, let text, _):
            return rect.width >= 8 && rect.height >= 8 && !text.isEmpty
        case .step:
            return true
        case .redaction(let rect, _):
            return rect.width >= 3 && rect.height >= 3
        }
    }

    /// 平移选中的标注（单选 / 多选整组；坐标按整组包围盒夹在选区内，保持相对位置）
    func moveAnnotation(to point: CGPoint) {
        let bases = drag.annotationDragBases
        guard !bases.isEmpty else { return }
        let delta = CGSize(width: point.x - drag.annotationDragStart.x, height: point.y - drag.annotationDragStart.y)
        let clamped = AnnotationGeometry.clampedDelta(for: bases.map(\.shape), delta: delta, within: selection)
        for base in bases {
            guard let index = annotations.firstIndex(where: { $0.id == base.id }) else { continue }
            annotations[index].shape = AnnotationGeometry.movedShape(base.shape, delta: clamped, within: selection)
        }
    }

    /// 拖标注手柄：方框改角（改大小/坐标）、箭头改两端（拖尖端 = 像钟针一样转指向，同时可改长度）
    func resizeAnnotation(handle: AnnotationHandle, to point: CGPoint) {
        guard let index = selectedAnnotationIndex,
              let base = drag.annotationDragBase else { return }
        let p = clampedToSelection(point)

        switch (base.shape, handle) {
        case (.rectangle(let rect), _):
            annotations[index].shape = .rectangle(AnnotationGeometry.resizedRect(rect, handle: handle, to: p))
        case (.ellipse(let rect), _):
            annotations[index].shape = .ellipse(rect: AnnotationGeometry.resizedRect(rect, handle: handle, to: p))
        case (.redaction(let rect, let style), _):
            annotations[index].shape = .redaction(rect: AnnotationGeometry.resizedRect(rect, handle: handle, to: p),
                                                  style: style)
        case (.arrow(_, let tip), .arrowTail):
            annotations[index].shape = .arrow(from: p, to: tip)
        case (.arrow(let tail, _), .arrowTip):
            annotations[index].shape = .arrow(from: tail, to: p)
        case (.line(_, let end), .arrowTail):
            annotations[index].shape = .line(from: p, to: end)
        case (.line(let start, _), .arrowTip):
            annotations[index].shape = .line(from: start, to: p)
        case (.line, .measureLabel):
            // 测量线：拖数字标签（只改标签位置，几何不变）
            dragMeasureLabel(to: point)
        default:
            break
        }
    }

    // MARK: - 测量线（直线 / 测量）

    /// 拖测量标签：把标签中心换算成「沿线比例 + 垂直偏移」存进标注（几何不动、不拆线）。
    /// 拖动全过程由按下 / 松手的 `beginEdit` / `endEdit` 记成一步撤销。
    func dragMeasureLabel(to point: CGPoint) {
        guard let index = selectedAnnotationIndex,
              annotations[index].isMeasureLine,
              case .line(let start, let end) = annotations[index].shape else { return }
        let size = MeasureAnnotation.labelMetrics(from: start, to: end, pixelScale: measurePixelScale,
                                                 lineWidth: annotations[index].lineWidth).size
        // 夹在参照区里（整块标签可见，不会被导出裁掉），再反算回「沿线比例 + 垂直偏移」
        let center = MeasureAnnotation.clampedLabelCenter(point, labelSize: size, bounds: measureLabelBounds)
        annotations[index].measureLabel = MeasureAnnotation.placement(forLabelCenter: center,
                                                                     from: start, to: end)
    }

    /// 双击命中的测量标签所在的标注下标（倒序：后画的在上层）
    func measureLabelIndex(at point: CGPoint) -> Int? {
        let measure = measureHitContext()
        for index in annotations.indices.reversed() {
            guard annotations[index].isMeasureLine else { continue }
            if SelectionInteraction.measureLabelHit(at: point, annotation: annotations[index], measure: measure) {
                return index
            }
        }
        return nil
    }

    /// 双击测量标签：标签归位（回到默认「贴线中点 + 法线偏移」，清掉自定义位置）；一步撤销
    func resetMeasureLabel(at index: Int) {
        guard annotations.indices.contains(index) else { return }
        if !session.isSelected(annotations[index].id) { selectAnnotation(index) }
        guard annotations[index].measureLabel != nil else { return }
        performEdit {
            annotations[index].measureLabel = nil
        }
    }
    /// 图层顺序：选中标注上移 / 下移一层（可撤销；选中的 id 保持不变，选中集合不动）
    func reorderSelectedAnnotations(_ move: AnnotationZOrderMove) {
        let ids = session.selectedAnnotationIDs
        guard !ids.isEmpty else { return }
        let reordered = AnnotationDocument.reordered(annotations, selectedIDs: ids, move: move)
        guard reordered.map(\.id) != annotations.map(\.id) else { return }
        performEdit {
            annotations = reordered
        }
    }

    // MARK: - 删除 / 复制选中标注

    /// 删除当前选中的所有标注（Delete / Backspace）；可撤销
    func deleteSelectedAnnotation() {
        let ids = session.selectedAnnotationIDs
        guard !ids.isEmpty else { return }
        performEdit {
            annotations.removeAll { ids.contains($0.id) }
            session.deselectAnnotation()
        }
    }

    /// 复制当前选中的所有标注（⌘D）：偏移 12pt 放到右下方，选中新复制出来的那一组
    func duplicateSelectedAnnotation() {
        let indices = selectedAnnotationIndices
        guard !indices.isEmpty else { return }
        let copies = indices.map { index -> Annotation in
            let source = annotations[index]
            return Annotation(shape: offsetShape(source.shape), color: source.color, lineWidth: source.lineWidth,
                              opacity: source.opacity, textDecoration: source.textDecoration,
                              lineStyle: source.lineStyle, isMeasure: source.isMeasure,
                              measureLabel: source.measureLabel)
        }
        performEdit {
            annotations.append(contentsOf: copies)
            session.selectAnnotations(Set(copies.map(\.id)))
        }
    }

    /// 复制时把形状往右下方挪 12pt（夹在选区内）
    private func offsetShape(_ shape: Annotation.Shape) -> Annotation.Shape {
        let dx: CGFloat = 12, dy: CGFloat = -12
        switch shape {
        case .rectangle(let rect):
            return .rectangle(SelectionGeometry.moved(rect: rect,
                                                      to: CGPoint(x: rect.minX + dx, y: rect.minY + dy),
                                                      grabOffset: .zero, bounds: selection))
        case .ellipse(let rect):
            return .ellipse(rect: SelectionGeometry.moved(rect: rect,
                                                          to: CGPoint(x: rect.minX + dx, y: rect.minY + dy),
                                                          grabOffset: .zero, bounds: selection))
        case .redaction(let rect, let style):
            return .redaction(rect: SelectionGeometry.moved(rect: rect,
                                                            to: CGPoint(x: rect.minX + dx, y: rect.minY + dy),
                                                            grabOffset: .zero, bounds: selection),
                              style: style)
        case .text(let rect, let text, let family):
            return .text(rect: SelectionGeometry.moved(rect: rect,
                                                       to: CGPoint(x: rect.minX + dx, y: rect.minY + dy),
                                                       grabOffset: .zero, bounds: selection),
                         text: text, fontFamily: family)
        case .arrow(let from, let to):
            let moved = AnnotationGeometry.movedArrow(tail: from, tip: to,
                                                      delta: CGSize(width: dx, height: dy),
                                                      within: selection)
            return .arrow(from: moved.tail, to: moved.tip)
        case .line(let from, let to):
            let moved = AnnotationGeometry.movedArrow(tail: from, tip: to,
                                                      delta: CGSize(width: dx, height: dy),
                                                      within: selection)
            return .line(from: moved.tail, to: moved.tip)
        case .brush(let points):
            return .brush(points: AnnotationGeometry.movedPoints(points,
                                                                 delta: CGSize(width: dx, height: dy),
                                                                 within: selection))
        case .highlighter(let points):
            return .highlighter(points: AnnotationGeometry.movedPoints(points,
                                                                       delta: CGSize(width: dx, height: dy),
                                                                       within: selection))
        case .step(let center, let number):
            let moved = CGPoint(x: min(max(center.x + dx, selection.minX), selection.maxX),
                                y: min(max(center.y + dy, selection.minY), selection.maxY))
            return .step(center: moved, number: number)
        }
    }

}
