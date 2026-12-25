import CoreGraphics
import CoreText
import Foundation

/// 录制画面叠加层（实时标注 / 按键显示 / 摄像头画中画）的纯几何与排版。
/// 坐标约定：**输出像素坐标，左上原点、y 向下**（与视频帧像素内存一致）。
/// 合成器（RecordingCompositor）与单测共用这一份，画出来的位置不会打架。
enum RecordingOverlayLayout {
    // MARK: - 实时标注

    /// 标注（视图坐标：选区局部点、y 向上、左下原点）→ 输出像素（左上原点）
    /// 标注线宽 / 箭头随 CTM 的缩放一起放大，与屏幕预览保持同一比例。
    static func annotationTransform(regionSize: CGSize, pixelSize: RecordingPixelSize) -> CGAffineTransform {
        guard regionSize.width > 0, regionSize.height > 0 else { return .identity }
        let scaleX = CGFloat(pixelSize.width) / regionSize.width
        let scaleY = CGFloat(pixelSize.height) / regionSize.height
        return CGAffineTransform(a: scaleX, b: 0, c: 0, d: -scaleY,
                                 tx: 0, ty: CGFloat(pixelSize.height))
    }

    // MARK: - 摄像头画中画（右下角）

    /// 画中画宽度占画面宽度的比例
    static let cameraWidthFraction: CGFloat = 0.24
    /// 画中画离画面边缘的留白比例（按画面高度算）
    static let cameraMarginFraction: CGFloat = 0.025
    /// 画中画高度最多占画面高度的比例（竖构图摄像头不至于太大）
    static let cameraMaxHeightFraction: CGFloat = 0.4

    /// 右下角画中画矩形：按摄像头画面宽高比（width / height）等比缩放。
    static func cameraRect(pixelSize: RecordingPixelSize, videoAspect: CGFloat) -> CGRect {
        let width = CGFloat(pixelSize.width)
        let height = CGFloat(pixelSize.height)
        guard width > 0, height > 0 else { return .zero }
        let aspect = videoAspect > 0 ? videoAspect : (4.0 / 3.0)
        var pipWidth = width * cameraWidthFraction
        var pipHeight = pipWidth / aspect
        let maxHeight = height * cameraMaxHeightFraction
        if pipHeight > maxHeight {
            pipHeight = maxHeight
            pipWidth = pipHeight * aspect
        }
        let margin = height * cameraMarginFraction
        return CGRect(x: width - margin - pipWidth, y: height - margin - pipHeight,
                      width: pipWidth, height: pipHeight)
    }

    /// 画中画圆角（短边的 8%）
    static func cameraCornerRadius(for rect: CGRect) -> CGFloat {
        max(4, min(rect.width, rect.height) * 0.08)
    }

    // MARK: - 键盘按键显示（底部居中）

    /// 按键字号（像素）= 画面高度的 3.6%，夹在 14...64
    static func keystrokeFontSize(pixelSize: RecordingPixelSize) -> CGFloat {
        min(max(CGFloat(pixelSize.height) * 0.036, 14), 64)
    }

    /// 单个按键胶囊尺寸：文字宽度 + 左右内边距，高度 = 字号 × 1.9
    static func keystrokeBadgeSize(label: String, fontSize: CGFloat) -> CGSize {
        let textWidth = measureTextWidth(label, fontSize: fontSize)
        let horizontalPadding = fontSize * 0.55
        let verticalPadding = fontSize * 0.45
        return CGSize(width: ceil(textWidth + horizontalPadding * 2),
                      height: ceil(fontSize + verticalPadding * 2))
    }

    /// 一排按键胶囊的矩形（从左到右，整体水平居中，贴画面底部留白处）
    static func keystrokeRects(labels: [String], pixelSize: RecordingPixelSize) -> [CGRect] {
        guard !labels.isEmpty, pixelSize.width > 0, pixelSize.height > 0 else { return [] }
        let fontSize = keystrokeFontSize(pixelSize: pixelSize)
        let spacing = fontSize * 0.35
        let sizes = labels.map { keystrokeBadgeSize(label: $0, fontSize: fontSize) }
        let totalWidth = sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, sizes.count - 1))
        let bottomMargin = CGFloat(pixelSize.height) * 0.07
        let height = sizes.map(\.height).max() ?? 0
        var x = (CGFloat(pixelSize.width) - totalWidth) / 2
        let y = CGFloat(pixelSize.height) - bottomMargin - height
        return sizes.map { size in
            defer { x += size.width + spacing }
            return CGRect(x: x, y: y + (height - size.height) / 2, width: size.width, height: size.height)
        }
    }

    /// 用系统 UI 字体量文字宽度（CoreText，不依赖 AppKit 当前图形上下文，单测可用）
    static func measureTextWidth(_ text: String, fontSize: CGFloat) -> CGFloat {
        let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// 按键显示用的系统字体（合成器与测量共用）
    static func keystrokeFont(size: CGFloat) -> CTFont {
        CTFontCreateUIFontForLanguage(.system, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
    }
}

/// 录制时「音量表」的纯逻辑：把输入峰值（0...1 线性振幅）换成 dB 归一化电平、平滑与点亮段数。
enum AudioLevelMeter {
    /// 段数（前 8 段绿、2 段黄、2 段红）
    static let segmentCount = 12
    /// 底部刻度：-50 dB 以下算静音
    static let floorDecibels: Float = -50

    /// 线性振幅峰值 → 归一化电平（0...1）：按 dB 映射，-50dB → 0，0dB（满刻度）→ 1
    static func normalizedLevel(peakAmplitude: Float) -> Float {
        let amplitude = max(abs(peakAmplitude), 0)
        guard amplitude > 0 else { return 0 }
        let decibels = 20 * log10(amplitude)
        let level = (decibels - floorDecibels) / -floorDecibels
        return min(max(level, 0), 1)
    }

    /// 平滑：上升快（attack 0.05s）、回落慢（release 0.25s），听感上不抖
    static func smoothed(previous: Float, peakAmplitude: Float, elapsed: TimeInterval) -> Float {
        let target = normalizedLevel(peakAmplitude: peakAmplitude)
        let dt = Float(max(elapsed, 0))
        let tau: Float = target > previous ? 0.05 : 0.25
        let alpha = 1 - exp(-dt / tau)
        return previous + (target - previous) * alpha
    }

    /// 点亮段数（0...segmentCount）
    static func litSegments(level: Float) -> Int {
        let clamped = min(max(level, 0), 1)
        guard clamped > 0 else { return 0 }
        return max(1, Int((clamped * Float(segmentCount)).rounded(.up)))
    }

    /// 是否为警示段（黄色 / 红色）
    static func isWarningSegment(_ index: Int) -> Bool {
        index >= 8
    }
}
