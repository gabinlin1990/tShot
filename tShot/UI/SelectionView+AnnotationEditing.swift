import Cocoa

// 标注草稿的生成 / 落成 / 平移 / 手柄改形
extension SelectionView {
    // MARK: - 标注草稿 / 编辑

    func updateDraft(to point: CGPoint) {
        guard var draft = draftAnnotation else { return }
        let inner = clampedToSelection(point)
        switch draft.shape {
        case .rectangle:
            draft.shape = .rectangle(SelectionGeometry.rect(from: anchor, to: inner))
        case .arrow:
            draft.shape = .arrow(from: anchor, to: inner)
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
        case .text, .step, .mosaic:
            break
        }
        draftAnnotation = draft
    }

    /// 松手：够大才落成正式标注，并让它保持选中（焦点留在刚画的标注上）
    func finishDraft() {
        guard let draft = draftAnnotation else { return }
        draftAnnotation = nil

        // 马赛克工具：拖动时是矩形预览，落成马赛克区域
        var finalDraft = draft
        if session.activeTool == .mosaic, case .rectangle(let rect) = draft.shape {
            finalDraft.shape = .mosaic(rect: rect)
        }

        guard isAnnotationUsable(finalDraft) else { return }
        performEdit {
            annotations.append(finalDraft)
            session.didAddAnnotation(id: finalDraft.id)
            syncStyleFromSelectedAnnotation()
        }
    }

    func isAnnotationUsable(_ annotation: Annotation) -> Bool {
        switch annotation.shape {
        case .rectangle(let rect):
            return rect.width >= 3 && rect.height >= 3
        case .arrow(let tail, let tip):
            return hypot(tip.x - tail.x, tip.y - tail.y) >= 5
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
        case .mosaic(let rect):
            return rect.width >= 3 && rect.height >= 3
        }
    }

    /// 平移选中标注（坐标夹在选区内）
    func moveAnnotation(to point: CGPoint) {
        guard let index = selectedAnnotationIndex,
              let base = annotationDragBase else { return }
        let dx = point.x - annotationDragStart.x
        let dy = point.y - annotationDragStart.y

        switch base.shape {
        case .rectangle(let rect):
            let grabOffset = CGPoint(x: annotationDragStart.x - rect.minX, y: annotationDragStart.y - rect.minY)
            let moved = SelectionGeometry.moved(rect: rect, to: point, grabOffset: grabOffset, bounds: selection)
            annotations[index].shape = .rectangle(moved)
        case .text(let rect, let text, let family):
            let grabOffset = CGPoint(x: annotationDragStart.x - rect.minX, y: annotationDragStart.y - rect.minY)
            let moved = SelectionGeometry.moved(rect: rect, to: point, grabOffset: grabOffset, bounds: selection)
            annotations[index].shape = .text(rect: moved, text: text, fontFamily: family)
        case .mosaic(let rect):
            let grabOffset = CGPoint(x: annotationDragStart.x - rect.minX, y: annotationDragStart.y - rect.minY)
            let moved = SelectionGeometry.moved(rect: rect, to: point, grabOffset: grabOffset, bounds: selection)
            annotations[index].shape = .mosaic(rect: moved)
        case .arrow(let tail, let tip):
            let moved = AnnotationGeometry.movedArrow(tail: tail, tip: tip,
                                                       delta: CGSize(width: dx, height: dy),
                                                       within: selection)
            annotations[index].shape = .arrow(from: moved.tail, to: moved.tip)
        case .brush(let points):
            annotations[index].shape = .brush(points: AnnotationGeometry.movedPoints(
                points, delta: CGSize(width: dx, height: dy), within: selection
            ))
        case .highlighter(let points):
            annotations[index].shape = .highlighter(points: AnnotationGeometry.movedPoints(
                points, delta: CGSize(width: dx, height: dy), within: selection
            ))
        case .step(let center, let number):
            let moved = CGPoint(x: min(max(center.x + dx, selection.minX), selection.maxX),
                                y: min(max(center.y + dy, selection.minY), selection.maxY))
            annotations[index].shape = .step(center: moved, number: number)
        }
    }

    /// 拖标注手柄：方框改角（改大小/坐标）、箭头改两端（拖尖端 = 像钟针一样转指向，同时可改长度）
    func resizeAnnotation(handle: AnnotationHandle, to point: CGPoint) {
        guard let index = selectedAnnotationIndex,
              let base = annotationDragBase else { return }
        let p = clampedToSelection(point)

        switch (base.shape, handle) {
        case (.rectangle(let rect), _):
            annotations[index].shape = .rectangle(AnnotationGeometry.resizedRect(rect, handle: handle, to: p))
        case (.mosaic(let rect), _):
            annotations[index].shape = .mosaic(rect: AnnotationGeometry.resizedRect(rect, handle: handle, to: p))
        case (.arrow(_, let tip), .arrowTail):
            annotations[index].shape = .arrow(from: p, to: tip)
        case (.arrow(let tail, _), .arrowTip):
            annotations[index].shape = .arrow(from: tail, to: p)
        default:
            break
        }
    }
    // MARK: - 删除 / 复制选中标注

    /// 删除当前选中的标注（Delete / Backspace）；可撤销
    func deleteSelectedAnnotation() {
        guard let index = selectedAnnotationIndex else { return }
        performEdit {
            annotations.remove(at: index)
            session.setSelectedAnnotation(nil)
        }
    }

    /// 复制当前选中的标注（⌘D）：偏移 12pt 放到右下方，选中新复制出来的那个
    func duplicateSelectedAnnotation() {
        guard let index = selectedAnnotationIndex, annotations.indices.contains(index) else { return }
        let source = annotations[index]
        let copy = Annotation(shape: offsetShape(source.shape), color: source.color, lineWidth: source.lineWidth)
        performEdit {
            annotations.append(copy)
            session.selectAnnotation(id: copy.id)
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
        case .mosaic(let rect):
            return .mosaic(rect: SelectionGeometry.moved(rect: rect,
                                                   to: CGPoint(x: rect.minX + dx, y: rect.minY + dy),
                                                   grabOffset: .zero, bounds: selection))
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
