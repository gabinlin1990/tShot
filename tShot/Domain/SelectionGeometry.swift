import CoreGraphics

/// 选区的纯几何计算：建框、命中判定、移动、拉伸。
/// 不依赖 AppKit 事件和视图，方便在命令行里单测（`scripts/test.sh`）。
enum SelectionGeometry {
    /// 选区最小边长（点）——小于这个尺寸视为误触
    static let minSide: CGFloat = 4
    /// 手柄命中半径（点）
    static let handleHitRadius: CGFloat = 8

    /// 八个手柄：四角 + 四边中点（坐标系 y 向上）
    enum Handle: Equatable {
        case bottomLeft, bottom, bottomRight, right, topRight, top, topLeft, left
    }

    /// 鼠标按下时的命中结果
    enum Hit: Equatable {
        case handle(Handle)     // 按在手柄上 → 拉伸
        case inside             // 按在选区内部 → 整体移动
        case outside            // 按在选区外 → 重新拉选区
    }

    /// 两点 → 矩形（往哪个方向拖都对）
    static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: abs(a.x - b.x),
            height: abs(a.y - b.y)
        )
    }

    /// 建框按住 Control（从中心缩放）：以按下点 `anchor` 为圆心向两侧等量扩展。
    /// 半宽 / 半高 = 拖动点到中心点的距离 → 等价于 `点 = anchor + (p - anchor) * 2` 的对称矩形
    /// （矩形对角 = anchor 的镜像点 + 拖动点；往哪个方向拖都对称）。
    static func centeredRect(from anchor: CGPoint, to point: CGPoint) -> CGRect {
        let halfWidth = abs(point.x - anchor.x)
        let halfHeight = abs(point.y - anchor.y)
        return CGRect(x: anchor.x - halfWidth, y: anchor.y - halfHeight,
                      width: halfWidth * 2, height: halfHeight * 2)
    }

    /// 建框按住 Shift：把拖动点按「长边」拉到正方形角上（方向保持：左/右、上/下跟原点同向）
    static func squarePoint(from anchor: CGPoint, to point: CGPoint) -> CGPoint {
        let dx = point.x - anchor.x
        let dy = point.y - anchor.y
        let side = max(abs(dx), abs(dy))
        return CGPoint(x: anchor.x + (dx < 0 ? -side : side),
                       y: anchor.y + (dy < 0 ? -side : side))
    }

    /// 判定一个点在选区的手柄上 / 内部 / 外部。
    /// 手柄优先，四角优先于四边；带 `handleHitRadius` 的容差。
    /// 小 / 细长选区按短边缩小容差（短边 1/4），保证内部还留得出能拖动移动的区域
    /// （否则宽或高 ≤16pt 的选区内部每一点都落在手柄带里，永远拖不动）。
    static func hitTest(_ point: CGPoint, in rect: CGRect?) -> Hit {
        guard let r = rect, !r.isNull else { return .outside }
        let tolerance = min(handleHitRadius, min(r.width, r.height) / 4)

        let corners: [(Handle, CGPoint)] = [
            (.bottomLeft, CGPoint(x: r.minX, y: r.minY)),
            (.bottomRight, CGPoint(x: r.maxX, y: r.minY)),
            (.topLeft, CGPoint(x: r.minX, y: r.maxY)),
            (.topRight, CGPoint(x: r.maxX, y: r.maxY))
        ]
        for (handle, p) in corners
        where abs(point.x - p.x) <= tolerance && abs(point.y - p.y) <= tolerance {
            return .handle(handle)
        }

        if abs(point.y - r.minY) <= tolerance && point.x > r.minX && point.x < r.maxX { return .handle(.bottom) }
        if abs(point.y - r.maxY) <= tolerance && point.x > r.minX && point.x < r.maxX { return .handle(.top) }
        if abs(point.x - r.minX) <= tolerance && point.y > r.minY && point.y < r.maxY { return .handle(.left) }
        if abs(point.x - r.maxX) <= tolerance && point.y > r.minY && point.y < r.maxY { return .handle(.right) }

        return r.contains(point) ? .inside : .outside
    }

    /// 是否**严格**在矩形内部：`x > minX && x < maxX && y > minY && y < maxY`。
    /// 矩形边界线上算外侧（返回 false）；`.null` 和宽或高为 0 的退化矩形一律 false。
    ///
    /// 用途：选区手柄只从「外侧 / 边框线上」起手 —— 严格在选区内侧按下不拉伸选区
    /// （内侧按下的那 8pt 容差带该画标注就画标注、该移动就移动、该锁定就锁定）。
    /// 注意这里跟 `hitTest` 的 `handleHitRadius` 无关：`hitTest` 的 `.handle` 内外两侧都算手柄，
    /// 它的语义保持不变，是否算"外侧起手"由这个函数另外判定。
    static func isStrictlyInside(_ point: CGPoint, in rect: CGRect) -> Bool {
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return false }
        return point.x > rect.minX && point.x < rect.maxX
            && point.y > rect.minY && point.y < rect.maxY
    }

    /// 移动：选区原点跟着鼠标走，尺寸不变，夹在 bounds 内（不许移出屏幕）。
    /// 跨屏选区时选区可能比本屏还宽/还高：这时两个夹取边界会交叉（`maxX - width < minX`），
    /// 直接夹会算出离谱的坐标让选区"跳走"，所以比屏还大的方向改成居中（位置全由用户拖的屏幕决定）。
    static func moved(rect: CGRect, to point: CGPoint, grabOffset: CGPoint, bounds: CGRect) -> CGRect {
        var x = point.x - grabOffset.x
        var y = point.y - grabOffset.y
        x = rect.width >= bounds.width
            ? bounds.midX - rect.width / 2
            : min(max(x, bounds.minX), bounds.maxX - rect.width)
        y = rect.height >= bounds.height
            ? bounds.midY - rect.height / 2
            : min(max(y, bounds.minY), bounds.maxY - rect.height)
        return CGRect(x: x, y: y, width: rect.width, height: rect.height)
    }

    /// 拉伸：基于按下那一刻的 base 矩形，只改手柄对应的边；
    /// 拖过对边用 min/abs 归一化（自动翻转，不会出现负宽高）。
    ///
    /// `proportional`（按住 Shift）：锁住 base 的宽高比。
    /// - 四角手柄：对角锚点固定，按「主方向」缩放比例整体放大 / 缩小（拖过对角沿该轴翻转）；
    /// - 四边中点手柄：对边固定，另一维以中线为中心等比伸缩。
    /// `bounds` 非空时把等比 scale 夹到不越出 bounds 的最大值（四角锚点在对角、边手柄垂直方向居中）。
    static func resized(base: CGRect, handle: Handle, to point: CGPoint,
                        proportional: Bool = false, bounds: CGRect? = nil) -> CGRect {
        guard proportional, base.width > 0, base.height > 0 else {
            return resizedFree(base: base, handle: handle, to: point)
        }

        switch handle {
        case .bottomLeft, .bottomRight, .topLeft, .topRight:
            let anchor: CGPoint
            let outwardX: CGFloat
            let outwardY: CGFloat
            switch handle {
            case .topRight:
                anchor = CGPoint(x: base.minX, y: base.minY); outwardX = 1; outwardY = 1
            case .topLeft:
                anchor = CGPoint(x: base.maxX, y: base.minY); outwardX = -1; outwardY = 1
            case .bottomRight:
                anchor = CGPoint(x: base.minX, y: base.maxY); outwardX = 1; outwardY = -1
            default:
                anchor = CGPoint(x: base.maxX, y: base.maxY); outwardX = -1; outwardY = -1
            }
            let dx = point.x - anchor.x
            let dy = point.y - anchor.y
            let signX = dx == 0 ? outwardX : (dx > 0 ? 1 : -1)
            let signY = dy == 0 ? outwardY : (dy > 0 ? 1 : -1)
            var scale = max(abs(dx) / base.width, abs(dy) / base.height)
            if let bounds {
                let roomX = signX > 0 ? bounds.maxX - anchor.x : anchor.x - bounds.minX
                let roomY = signY > 0 ? bounds.maxY - anchor.y : anchor.y - bounds.minY
                scale = min(scale, max(0, roomX / base.width), max(0, roomY / base.height))
            }
            let width = base.width * scale
            let height = base.height * scale
            return CGRect(x: signX > 0 ? anchor.x : anchor.x - width,
                          y: signY > 0 ? anchor.y : anchor.y - height,
                          width: width, height: height)

        case .left, .right:
            let anchorX = handle == .right ? base.minX : base.maxX
            let outward: CGFloat = handle == .right ? 1 : -1
            let dx = point.x - anchorX
            let sign = dx == 0 ? outward : (dx > 0 ? 1 : -1)
            var scale = abs(dx) / base.width
            if let bounds {
                // 等比拉伸两个维度一起长：除了对称的垂直余量，被拖的那一维也要夹（否则选区会跑出本屏）
                let verticalRoom = min(base.midY - bounds.minY, bounds.maxY - base.midY)
                let horizontalRoom = sign > 0 ? bounds.maxX - anchorX : anchorX - bounds.minX
                scale = min(scale, max(0, 2 * verticalRoom / base.height), max(0, horizontalRoom / base.width))
            }
            let width = base.width * scale
            let height = base.height * scale
            return CGRect(x: sign > 0 ? anchorX : anchorX - width,
                          y: base.midY - height / 2,
                          width: width, height: height)

        case .top, .bottom:
            let anchorY = handle == .top ? base.minY : base.maxY
            let outward: CGFloat = handle == .top ? 1 : -1
            let dy = point.y - anchorY
            let sign = dy == 0 ? outward : (dy > 0 ? 1 : -1)
            var scale = abs(dy) / base.height
            if let bounds {
                // 同上：左右对称的余量之外，被拖的那一维（上下）也要夹在本屏内
                let horizontalRoom = min(base.midX - bounds.minX, bounds.maxX - base.midX)
                let verticalRoom = sign > 0 ? bounds.maxY - anchorY : anchorY - bounds.minY
                scale = min(scale, max(0, 2 * horizontalRoom / base.width), max(0, verticalRoom / base.height))
            }
            let width = base.width * scale
            let height = base.height * scale
            return CGRect(x: base.midX - width / 2,
                          y: sign > 0 ? anchorY : anchorY - height,
                          width: width, height: height)
        }
    }

    /// 自由拉伸（不锁比例）：只改被拖的边，拖过对边自动翻转。
    private static func resizedFree(base: CGRect, handle: Handle, to point: CGPoint) -> CGRect {
        var minX = base.minX
        var maxX = base.maxX
        var minY = base.minY
        var maxY = base.maxY

        switch handle {
        case .bottomLeft:  minX = point.x; minY = point.y
        case .bottom:      minY = point.y
        case .bottomRight: maxX = point.x; minY = point.y
        case .right:       maxX = point.x
        case .topRight:    maxX = point.x; maxY = point.y
        case .top:         maxY = point.y
        case .topLeft:     minX = point.x; maxY = point.y
        case .left:        minX = point.x
        }

        return CGRect(
            x: min(minX, maxX),
            y: min(minY, maxY),
            width: abs(maxX - minX),
            height: abs(maxY - minY)
        )
    }

    /// 选区是否有效（非空且宽高都 >= minSide）
    static func isValid(_ rect: CGRect) -> Bool {
        !rect.isNull && rect.width >= minSide && rect.height >= minSide
    }

    /// 选区八个手柄的中心点（顺序：四角 + 四边中点）
    static func handlePoints(for rect: CGRect) -> [CGPoint] {
        [
            CGPoint(x: rect.minX, y: rect.minY),   // 左下
            CGPoint(x: rect.maxX, y: rect.minY),   // 右下
            CGPoint(x: rect.minX, y: rect.maxY),   // 左上
            CGPoint(x: rect.maxX, y: rect.maxY),   // 右上
            CGPoint(x: rect.midX, y: rect.minY),   // 下
            CGPoint(x: rect.midX, y: rect.maxY),   // 上
            CGPoint(x: rect.minX, y: rect.midY),   // 左
            CGPoint(x: rect.maxX, y: rect.midY)    // 右
        ]
    }
}
