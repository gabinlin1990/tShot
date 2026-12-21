import Cocoa

/// 光标形状 → 系统 `NSCursor`（AppKit 侧；纯判定在 `SelectionCursor`）。
extension SelectionCursor {
    /// 把形状设成当前光标（重复设置同一形状由 AppKit 自己消化，不会闪）
    static func apply(_ shape: SelectionCursorShape) {
        cursor(for: shape).set()
    }

    static func cursor(for shape: SelectionCursorShape) -> NSCursor {
        switch shape {
        case .arrow: return .arrow
        case .crosshair: return .crosshair
        case .openHand: return .openHand
        case .closedHand: return .closedHand
        case .resizeHorizontal: return .resizeLeftRight
        case .resizeVertical: return .resizeUpDown
        case .resizeDiagonalDownRight: return diagonalCursor(pointingDownRight: true)
        case .resizeDiagonalUpRight: return diagonalCursor(pointingDownRight: false)
        }
    }

    /// 对角线拉伸光标：系统没有公开的斜向 resize 光标，自己画一个双向箭头（黑描边 + 白线芯，深浅背景都看得见）
    private static func diagonalCursor(pointingDownRight: Bool) -> NSCursor {
        if pointingDownRight, let cached = diagonalDownRightCursor { return cached }
        if !pointingDownRight, let cached = diagonalUpRightCursor { return cached }

        let side: CGFloat = 22
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            // 视图坐标（y 向上）："＼" = 左上 → 右下；"／" = 左下 → 右上
            let start = CGPoint(x: pointingDownRight ? 5 : 17, y: 17)
            let end = CGPoint(x: pointingDownRight ? 17 : 5, y: 5)
            let dx = end.x - start.x, dy = end.y - start.y
            let length = hypot(dx, dy)
            guard length > 0 else { return false }
            let ux = dx / length, uy = dy / length

            let path = NSBezierPath()
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: start)
            path.line(to: end)

            // 两端各画两条短边当箭头（沿线向另一端的反方向 ±32°）
            let headLength: CGFloat = 5.5
            let angle: CGFloat = 32 * .pi / 180
            for (tip, sign) in [(end, CGFloat(1)), (start, CGFloat(-1))] {
                let backX = -ux * sign, backY = -uy * sign
                for turn in [angle, -angle] {
                    let cosTurn = cos(turn), sinTurn = sin(turn)
                    let hx = backX * cosTurn - backY * sinTurn
                    let hy = backX * sinTurn + backY * cosTurn
                    path.move(to: tip)
                    path.line(to: CGPoint(x: tip.x + hx * headLength, y: tip.y + hy * headLength))
                }
            }

            NSColor.black.setStroke()
            path.lineWidth = 3.5
            path.stroke()
            NSColor.white.setStroke()
            path.lineWidth = 1.5
            path.stroke()
            return true
        }

        let cursor = NSCursor(image: image, hotSpot: NSPoint(x: side / 2, y: side / 2))
        if pointingDownRight {
            diagonalDownRightCursor = cursor
        } else {
            diagonalUpRightCursor = cursor
        }
        return cursor
    }
}

private var diagonalDownRightCursor: NSCursor?
private var diagonalUpRightCursor: NSCursor?
