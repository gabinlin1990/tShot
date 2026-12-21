//
//  SelectionView.swift
//  tShot
//
//  Created by 林嘉斌 on 2026/12/21.
//

import Cocoa

class SelectionView: NSView {
    /// 先用一个写死的矩形看效果，下一节课换成鼠标拖出来的
    private let demoRect = CGRect(x: 400, y: 400, width: 500, height: 300)

    override func draw(_ dirtyRect: NSRect) {
        // 1. 整屏半透明黑，但把选区"挖空"
        let dim = NSColor(white: 0, alpha: 0.45)
        let mask = NSBezierPath(rect: bounds)
        mask.appendRect(demoRect)
        mask.windingRule = .evenOdd
        dim.setFill()
        mask.fill()

        // 2. 选区边框
        let border = NSBezierPath(rect: demoRect)
        border.lineWidth = 1
        NSColor.white.setStroke()
        border.stroke()

        // 3. 选区尺寸（单位：像素）
        let scale = window?.backingScaleFactor ?? 2
        let pixelWidth = Int(demoRect.width * scale)
        let pixelHeight = Int(demoRect.height * scale)
        let text = "\(pixelWidth) × \(pixelHeight)"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        NSAttributedString(string: text, attributes: attributes)
            .draw(at: CGPoint(x: demoRect.minX, y: demoRect.minY - 20))
    }
}
