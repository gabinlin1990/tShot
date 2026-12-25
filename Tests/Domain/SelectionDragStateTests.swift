import Foundation
import CoreGraphics

private let tb = TestBed("SelectionDragStateTests.swift")

// 手势临时状态（SelectionDragState）单测：默认值 / 模式分类 / 值语义。

/// 跑手势临时状态单测，返回失败断言数（0 = 全过）
func runSelectionDragStateTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // 初始：没在拖动，所有按下期字段都是默认值
    var drag = SelectionDragState()
    tb.expectEqual(drag.mode, .none, "初始模式 = none")
    tb.expectEqual(drag.anchor, .zero, "初始建框起点 = 原点")
    tb.expectEqual(drag.moveGrabOffset, .zero, "初始移动抓取偏移 = 原点")
    tb.expectEqual(drag.resizeBaseRect, .null, "初始拉伸基准 = .null")
    tb.expect(drag.annotationDragBase == nil, "初始没有标注拖动基准")
    tb.expectEqual(drag.annotationDragStart, .zero, "初始标注拖动起点 = 原点")
    tb.expect(drag.draftAnnotation == nil, "初始没有标注草稿")
    tb.expect(drag.annotationDragBases.isEmpty, "初始没有多选拖动基准")
    tb.expect(drag.eraseBaseAnnotations.isEmpty && drag.eraserPath.isEmpty, "初始没有橡皮擦路径 / 快照")
    tb.expect(drag.controlDragAnchor == nil, "初始没有 ⌃ 拖动起点")
    tb.expectEqual(drag.controlDragStarted, false, "初始 ⌃ 拖动未起步")

    // 没在拖动 → 不算「正在调整选区」
    tb.expectEqual(drag.isAdjustingSelection, false, "none 不算调整选区")

    // 正在调整选区：拖框 / 移动 / 拉伸（任一方向手柄）
    for mode in [SelectionDragState.Mode.creating, .moving, .resizing(.topLeft), .resizing(.bottom)] {
        drag.mode = mode
        tb.expectEqual(drag.isAdjustingSelection, true, "\(mode) 算正在调整选区")
    }

    // 其余模式都不算「正在调整选区」（测量态装饰照旧收起）
    let others: [SelectionDragState.Mode] = [
        .none, .drawingAnnotation, .erasing, .movingAnnotation, .resizingAnnotation(.arrowTip),
        .pickerWheel, .pickerValue, .widthSlider
    ]
    for mode in others {
        drag.mode = mode
        tb.expectEqual(drag.isAdjustingSelection, false, "\(mode) 不算正在调整选区")
    }

    // 模式相等性把关联值一起比（手柄不同 = 不同模式）
    tb.expect(SelectionDragState.Mode.resizing(.topLeft) == .resizing(.topLeft), "同手柄模式相等")
    tb.expect(SelectionDragState.Mode.resizing(.topLeft) != .resizing(.bottom), "不同手柄模式不等")
    tb.expect(SelectionDragState.Mode.resizingAnnotation(.arrowTail) != .resizingAnnotation(.arrowTip),
              "不同标注手柄模式不等")
    tb.expect(SelectionDragState.Mode.moving != .movingAnnotation, "移动选区 ≠ 移动标注")

    // 值语义：拷一份互不影响（每个视图各持一份自己的手势状态）
    var original = SelectionDragState()
    original.mode = .moving
    original.anchor = CGPoint(x: 12, y: 34)
    original.controlDragAnchor = CGPoint(x: 56, y: 78)
    original.resizeBaseRect = CGRect(x: 1, y: 2, width: 3, height: 4)
    var copy = original
    copy.mode = .none
    copy.anchor = .zero
    copy.controlDragAnchor = nil
    copy.resizeBaseRect = .null
    tb.expectEqual(original.mode, .moving, "拷贝改模式不影响原状态")
    tb.expectEqual(original.anchor, CGPoint(x: 12, y: 34), "拷贝改起点不影响原状态")
    tb.expectEqual(original.controlDragAnchor, CGPoint(x: 56, y: 78), "拷贝清 ⌃ 起点不影响原状态")
    tb.expectEqual(original.resizeBaseRect, CGRect(x: 1, y: 2, width: 3, height: 4), "拷贝改拉伸基准不影响原状态")
    tb.expectEqual(copy.mode, .none, "拷贝自身的模式已复位")

    if tb.failures == 0 {
        print("✅ SelectionDragState \(tb.checks) 项断言全部通过")
    } else {
        print("❌ SelectionDragState \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
