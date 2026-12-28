import CoreGraphics

/// 遮罩上的鼠标光标语义（纯逻辑，可单测）。到 `NSCursor` 的映射在 `SelectionCursor+AppKit`。
enum SelectionCursorShape: Equatable {
    case arrow                      // 工具栏 / 色盘 / 选区锁定时的空白
    case crosshair                  // 选区外、拉选区、画标注：十字准星（和十字线呼应）
    case openHand                   // 选区内部可移动 / 可抓标注
    case closedHand                 // 正在移动选区 / 拖动标注
    case resizeHorizontal           // ↔ 左右边手柄
    case resizeVertical             // ↕ 上下边手柄
    case resizeDiagonalDownRight    // ＼ 左上 / 右下角手柄
    case resizeDiagonalUpRight      // ／ 右上 / 左下角手柄
}

/// 光标形状的纯判定：直接复用 `SelectionInteraction.press`（"按下去会干什么"），
/// 所以光标提示和真实交互永远一致，不会出现"看着能拖结果按下是别的"。
enum SelectionCursor {
    /// 悬停在该点时的光标。工具栏 / 色盘上永远给箭头（那里是按钮，不是画布）。
    /// - Parameter locksSelectionGeometry: 多窗口选区（几何锁定，只允许标注）：选区手柄 / 移动 / 重框都不可用 → 箭头
    static func shape(at point: CGPoint,
                      selection: CGRect,
                      annotations: [Annotation],
                      selectedAnnotationIndex: Int?,
                      activeTool: AnnotationTool?,
                      isOverToolbar: Bool = false,
                      locksSelectionGeometry: Bool = false,
                      measure: MeasureHitContext = .none) -> SelectionCursorShape {
        guard !isOverToolbar else { return .arrow }

        switch SelectionInteraction.press(at: point, selection: selection, annotations: annotations,
                                          selectedAnnotationIndex: selectedAnnotationIndex,
                                          activeTool: activeTool,
                                          measure: measure) {
        case .resizeSelectedAnnotation(let handle):
            return shape(for: handle)
        case .drawNew:
            return .crosshair
        case .moveAnnotation:
            return .openHand
        case .lockedSelection:
            return .arrow
        case .resizingSelection(let handle):
            return locksSelectionGeometry ? .arrow : shape(for: handle)
        case .movingSelection:
            return locksSelectionGeometry ? .arrow : .openHand
        case .creatingSelection:
            return locksSelectionGeometry ? .arrow : .crosshair
        }
    }

    /// 选区八向手柄 → 对应方向的拉伸光标
    static func shape(for handle: SelectionGeometry.Handle) -> SelectionCursorShape {
        switch handle {
        case .left, .right: return .resizeHorizontal
        case .top, .bottom: return .resizeVertical
        case .topLeft, .bottomRight: return .resizeDiagonalDownRight
        case .topRight, .bottomLeft: return .resizeDiagonalUpRight
        }
    }

    /// 标注手柄 → 光标：方框 / 椭圆 / 马赛克四角按对角线拉；箭头 / 直线两端、测量标签是"可拖"的抓手
    static func shape(for handle: AnnotationHandle) -> SelectionCursorShape {
        switch handle {
        case .rectTopLeft, .rectBottomRight: return .resizeDiagonalDownRight
        case .rectTopRight, .rectBottomLeft: return .resizeDiagonalUpRight
        case .arrowTail, .arrowTip, .measureLabel: return .openHand
        }
    }
}
