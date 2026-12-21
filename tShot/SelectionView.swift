//
//  SelectionView.swift
//  tShot
//
//  Created by 林嘉斌 on 2026/12/21.
//

import Cocoa

class SelectionView: NSView {
    static let minSide: CGFloat = 4

    private var anchor: CGPoint = .zero        // 按下时的起点
    private var selection: CGRect = .null      // 当前选区（视图坐标）

    /// 回车确认：把选区（视图坐标）交出去
    var onConfirm: ((CGRect) -> Void)?
    /// ESC / 右键取消
    var onCancel: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    /// App 还没激活时，第一下点击也直接交给这个视图当拖动起点（不用先点一下"进入"遮罩）
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        // 1. 整屏半透明黑，但把选区"挖空"
        let dim = NSColor(white: 0, alpha: 0.45)
        let mask = NSBezierPath(rect: bounds)
        if !selection.isNull {
            mask.appendRect(selection)
        }
        mask.windingRule = .evenOdd
        dim.setFill()
        mask.fill()

        // 还没拖出选区就只画暗色
        guard !selection.isNull, !selection.isEmpty else { return }

        // 2. 选区边框
        let border = NSBezierPath(rect: selection)
        border.lineWidth = 1
        NSColor.white.setStroke()
        border.stroke()

        // 3. 选区尺寸（像素）
        let scale = window?.backingScaleFactor ?? 2
        let text = "\(Int(selection.width * scale)) × \(Int(selection.height * scale))"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        NSAttributedString(string: text, attributes: attributes)
            .draw(at: CGPoint(x: selection.minX, y: selection.minY - 20))
    }

    // MARK: - 鼠标

    override func mouseDown(with event: NSEvent) {
        anchor = convert(event.locationInWindow, from: nil)
        selection = CGRect(origin: anchor, size: .zero)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        selection = Self.rect(from: anchor, to: point)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        selection = Self.rect(from: anchor, to: point)
        if selection.width < Self.minSide || selection.height < Self.minSide {
            // 只是点了一下没拖动：清空重来
            selection = .null
        }
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    // MARK: - 键盘

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53:          // ESC
            onCancel?()
        case 36, 76:      // 回车 / 小键盘回车
            confirm()
        default:
            super.keyDown(with: event)
        }
    }

    private func confirm() {
        guard !selection.isNull,
              selection.width >= Self.minSide,
              selection.height >= Self.minSide else { return }
        onConfirm?(selection)
    }

    /// 两点 → 矩形（往哪个方向拖都对）
    private static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: abs(a.x - b.x),
            height: abs(a.y - b.y)
        )
    }
}
