import CoreGraphics
import Foundation

/// 贴图（钉图）悬浮胶囊条的缩放纯逻辑：50%–200% 弹层滑条 / 50·100·200 预设 / − + 步进、
/// 滚轮缩放（可超过 200%）、以窗口中心为锚精确设值、读数文案。不碰窗口，方便单测（`scripts/test.sh`）。
enum PinZoom {
    /// 滑条与快捷按钮的最小缩放
    static let minPercent: CGFloat = 0.5
    /// 滑条与快捷按钮的最大缩放（滚轮可以超过它；超过时读数显示实际值、滑条夹在 200%）
    static let maxPercent: CGFloat = 2.0
    /// 快捷按钮 / 滑条档位（50% / 100% / 200%），下标与弹层预设按钮顺序一致
    static let presets: [CGFloat] = [0.5, 1.0, 2.0]
    /// − / + 按钮与 VoiceOver 滑块每次步进的缩放量（10 个百分点）
    static let step: CGFloat = 0.1
    /// 滚轮 / 拖角缩放的窗口最小宽度（点，与旧 PinView.minSide 一致）
    static let minSide: CGFloat = 32
    /// 滚轮缩放最大到 100% 宽度的多少倍（与旧行为一致）
    static let maxWidthFactor: CGFloat = 8

    /// 夹到 50%–200%；NaN 回退 100%，±inf 夹到上下限
    static func clampedPercent(_ percent: CGFloat) -> CGFloat {
        if percent.isNaN { return 1 }
        return min(max(percent, minPercent), maxPercent)
    }

    /// 当前缩放（可以是滚轮放大后的 300%）→ 滑条位置 0...1（夹在 50%–200%）
    static func sliderFraction(forPercent percent: CGFloat) -> CGFloat {
        let p = clampedPercent(percent)
        return (p - minPercent) / (maxPercent - minPercent)
    }

    /// 滑条位置 0...1 → 缩放比（50%–200%）
    static func percent(forSliderFraction fraction: CGFloat) -> CGFloat {
        let f = fraction.isFinite ? min(max(fraction, 0), 1) : 1
        return minPercent + f * (maxPercent - minPercent)
    }

    /// 百分号读数：当前实际缩放（超过 200% 如实显示），四舍五入到整数
    static func percentText(forPercent percent: CGFloat) -> String {
        guard percent.isFinite else { return "100%" }
        return "\(Int((percent * 100).rounded()))%"
    }

    /// 当前窗口相对 100% 基准的缩放比（基准 / 窗口宽度无效 → 1）
    static func percent(frame: CGRect, baseSize: CGSize) -> CGFloat {
        guard baseSize.width > 0, frame.width > 0, frame.width.isFinite else { return 1 }
        return frame.width / baseSize.width
    }

    /// − / + 步进：当前缩放 ± steps × 10%，夹在 50%–200%（四舍五入到 1%）。
    /// 滚轮放大超过 200% 时按 − 直接回到 200%；缩到 50% 以下时按 + 直接回到 50%；再按继续走档
    static func steppedPercent(_ percent: CGFloat, by steps: Int) -> CGFloat {
        let base = clampedPercent(percent)
        if percent.isFinite {
            if percent > maxPercent && steps < 0 { return maxPercent }
            if percent < minPercent && steps > 0 { return minPercent }
        }
        let raw = base + CGFloat(steps) * step
        return clampedPercent((raw * 100).rounded() / 100)
    }

    /// 是否命中某个快捷档位（浮点容差内）
    static func matches(_ percent: CGFloat, preset: CGFloat) -> Bool {
        abs(clampedPercent(percent) - clampedPercent(preset)) < 0.005
    }

    /// 以 `center` 为不动点，把窗口设到指定缩放（夹在 50%–200%）
    static func frame(settingPercent percent: CGFloat, baseSize: CGSize, center: CGPoint) -> CGRect? {
        guard baseSize.width > 0, baseSize.height > 0,
              baseSize.width.isFinite, baseSize.height.isFinite,
              center.x.isFinite, center.y.isFinite else { return nil }
        let p = clampedPercent(percent)
        let size = CGSize(width: baseSize.width * p, height: baseSize.height * p)
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                      width: size.width, height: size.height)
    }

    /// 滚轮缩放（沿用旧行为）：以屏幕锚点为不动点，窗口宽度夹在 [minSide, base × 8]。
    /// 返回新 frame（参数无效 → nil）。
    static func frameByScrolling(frame: CGRect, baseSize: CGSize, factor: CGFloat,
                                 anchor: CGPoint, minSide: CGFloat = PinZoom.minSide) -> CGRect? {
        guard frame.width > 0, frame.height > 0,
              frame.width.isFinite, frame.height.isFinite,
              baseSize.width > 0, baseSize.height > 0,
              factor.isFinite, factor > 0,
              anchor.x.isFinite, anchor.y.isFinite else { return nil }
        let maxWidth = max(baseSize.width, minSide) * maxWidthFactor
        let newWidth = min(max(frame.width * factor, minSide), maxWidth)
        let ratio = newWidth / frame.width
        let newHeight = frame.height * ratio
        let relX = (anchor.x - frame.minX) / frame.width
        let relY = (anchor.y - frame.minY) / frame.height
        let origin = CGPoint(x: anchor.x - relX * newWidth, y: anchor.y - relY * newHeight)
        return CGRect(origin: origin, size: CGSize(width: newWidth, height: newHeight))
    }
}

/// 贴图移动（方向键 / 移动弹层八向盘）的组合方向（可同时按住左右上下形成斜向）
struct PinMoveDirection: OptionSet, Equatable, Hashable {
    let rawValue: UInt8

    static let left = PinMoveDirection(rawValue: 1 << 0)
    static let right = PinMoveDirection(rawValue: 1 << 1)
    static let down = PinMoveDirection(rawValue: 1 << 2)
    static let up = PinMoveDirection(rawValue: 1 << 3)

    /// 同时按了相反方向（左+右）：该轴抵消
    var resolved: PinMoveDirection {
        var out: PinMoveDirection = []
        if contains(.left) != contains(.right) { out.insert(contains(.left) ? .left : .right) }
        if contains(.down) != contains(.up) { out.insert(contains(.down) ? .down : .up) }
        return out
    }
}

/// 移动弹层八向盘上的 8 个方向（含对角）
enum PinPadDirection: Int, CaseIterable, Equatable, Hashable {
    case up = 0
    case upRight
    case right
    case downRight
    case down
    case downLeft
    case left
    case upLeft

    /// 对应的坐标轴方向组合
    var directions: PinMoveDirection {
        switch self {
        case .up: return [.up]
        case .upRight: return [.up, .right]
        case .right: return [.right]
        case .downRight: return [.down, .right]
        case .down: return [.down]
        case .downLeft: return [.down, .left]
        case .left: return [.left]
        case .upLeft: return [.up, .left]
        }
    }

    /// 方向键码（macOS keyCode：123 左 / 124 右 / 125 下 / 126 上）→ 方向（非方向键 → nil）
    static func fromArrowKeyCode(_ keyCode: UInt16) -> PinMoveDirection? {
        switch keyCode {
        case 123: return .left
        case 124: return .right
        case 125: return .down
        case 126: return .up
        default: return nil
        }
    }
}

/// 方向移动的几何：点按移动 1 屏幕像素（Retina 2x = 0.5pt），斜向两轴各走 1 像素。
enum PinMovement {
    /// 一次移动的位移（点，Cocoa 左下原点 y 向上为正）
    static func translation(for directions: PinMoveDirection, screenScale: CGFloat) -> CGPoint {
        let scale = (screenScale.isFinite && screenScale > 0) ? screenScale : 1
        let resolved = directions.resolved
        let dx: CGFloat = resolved.contains(.right) ? 1 : (resolved.contains(.left) ? -1 : 0)
        let dy: CGFloat = resolved.contains(.up) ? 1 : (resolved.contains(.down) ? -1 : 0)
        guard dx != 0 || dy != 0 else { return .zero }
        let step = 1 / scale
        return CGPoint(x: dx * step, y: dy * step)
    }
}

/// 贴图微调的点数累加器：把「1 屏幕像素 = 1 / scale 点」这种不足 1 点的步长攒成整点再改窗口。
///
/// 为什么必须攒：AppKit 的窗口 frame 原点是**整数点**（`NSWindow.setFrameOrigin` 对小数向下取整，
/// 实测 2x 屏：`setFrameOrigin(x, y + 0.5)` 回读还是 `(x, y)`，`y - 0.5` 回读 `y - 1`）。
/// 直接把 0.5pt 交给窗口的话，↑ / → 永远原地不动、↓ / ← 每次却跳 1pt（= 2 屏幕像素）——
/// 用户看到的就是「方向键只能往下和往左」。所以这里按轴留余量，凑够整点才移窗口。
struct PinMoveAccumulator: Equatable {
    /// 还没凑成整点的余量（点；x / y 各轴独立，正负都可）
    private(set) var remainder: CGPoint = .zero

    /// 吃进一次位移，返回本次真正能加到窗口原点上的**整数点**位移（还没凑够整点 → `.zero`）。
    /// 非有限输入（NaN / inf）忽略，不污染余量。
    mutating func take(_ delta: CGPoint) -> CGPoint {
        guard delta.x.isFinite, delta.y.isFinite else { return .zero }
        remainder.x += delta.x
        remainder.y += delta.y
        let dx = Self.wholePoints(remainder.x)
        let dy = Self.wholePoints(remainder.y)
        remainder.x -= dx
        remainder.y -= dy
        return CGPoint(x: dx, y: dy)
    }

    /// 清掉余量（例如外部把窗口整点重设位置后不再沿用旧的半格）
    mutating func reset() {
        remainder = .zero
    }

    /// 向零取整拿到整点数；贴近下一个整点的浮点误差（1/3 这类步长连加 3 次 = 0.9999999）按整点算
    private static func wholePoints(_ value: CGFloat) -> CGFloat {
        let truncated = value.rounded(.towardZero)
        let offset = value - truncated
        if offset > 1 - 1e-9 { return truncated + 1 }
        if offset < -(1 - 1e-9) { return truncated - 1 }
        return truncated
    }
}

/// 贴图图像的旋转 / 翻转操作（图像与窗口一起变，保持中心）
enum PinImageOperation: Equatable, CaseIterable {
    case rotateLeft
    case rotateRight
    case flipHorizontal
    case flipVertical

    /// 是否让宽高互换（旋转 90°）
    var swapsDimensions: Bool {
        self == .rotateLeft || self == .rotateRight
    }
}

/// 旋转 / 翻转的纯几何 + 像素变换
enum PinImageGeometry {
    /// 操作后的尺寸（旋转宽高互换，翻转不变）
    static func transformedSize(_ size: CGSize, by operation: PinImageOperation) -> CGSize {
        operation.swapsDimensions ? CGSize(width: size.height, height: size.width) : size
    }

    /// 操作后的窗口 frame：保持中心不动；旋转宽高互换
    static func frameKeepingCenter(_ frame: CGRect, after operation: PinImageOperation) -> CGRect {
        guard operation.swapsDimensions else { return frame }
        return CGRect(x: frame.midX - frame.height / 2, y: frame.midY - frame.width / 2,
                      width: frame.height, height: frame.width)
    }

    /// 把旋转 / 翻转真正应用到像素上（返回新图；创建上下文失败 → nil）
    static func apply(_ operation: PinImageOperation, to image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let newSize = transformedSize(CGSize(width: width, height: height), by: operation)
        let newWidth = Int(newSize.width)
        let newHeight = Int(newSize.height)
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: newWidth, height: newHeight,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        context.interpolationQuality = .none
        context.clear(CGRect(x: 0, y: 0, width: newWidth, height: newHeight))
        switch operation {
        case .flipHorizontal:
            context.translateBy(x: CGFloat(newWidth), y: 0)
            context.scaleBy(x: -1, y: 1)
        case .flipVertical:
            context.translateBy(x: 0, y: CGFloat(newHeight))
            context.scaleBy(x: 1, y: -1)
        case .rotateRight:
            // 顺时针 90°：原图左上 → 新图右上（newWidth = 旧高，newHeight = 旧宽）
            context.translateBy(x: 0, y: CGFloat(newHeight))
            context.rotate(by: -.pi / 2)
        case .rotateLeft:
            // 逆时针 90°：原图左上 → 新图左下
            context.translateBy(x: CGFloat(newWidth), y: 0)
            context.rotate(by: .pi / 2)
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

/// 替换贴图内容（从文件打开 / 标注回写）后的 100% 基准尺寸与窗口 frame：
/// 保持窗口中心与「当前缩放比」不变，只按新内容比例更新大小。
enum PinContentReplacement {
    /// 新内容 100% 基准点尺寸：像素 ÷ 屏幕倍率（倍率非法按 2x 兜底）
    static func baseSize(pixelSize: CGSize, screenScale: CGFloat) -> CGSize {
        guard pixelSize.width > 0, pixelSize.height > 0,
              pixelSize.width.isFinite, pixelSize.height.isFinite else { return .zero }
        let scale = (screenScale.isFinite && screenScale > 0) ? screenScale : 2
        return CGSize(width: pixelSize.width / scale, height: pixelSize.height / scale)
    }

    /// 替换后的窗口 frame：中心不变，缩放比沿用旧窗口相对旧基准的比例
    static func frame(oldFrame: CGRect, oldBaseSize: CGSize, newBaseSize: CGSize) -> CGRect {
        guard oldBaseSize.width > 0, oldBaseSize.height > 0,
              newBaseSize.width > 0, newBaseSize.height > 0,
              oldFrame.width > 0, oldFrame.height > 0 else { return oldFrame }
        let zoom = oldFrame.width / oldBaseSize.width
        let size = CGSize(width: newBaseSize.width * zoom, height: newBaseSize.height * zoom)
        return CGRect(x: oldFrame.midX - size.width / 2, y: oldFrame.midY - size.height / 2,
                      width: size.width, height: size.height)
    }
}
