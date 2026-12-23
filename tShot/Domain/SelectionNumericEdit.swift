import CoreGraphics
import Foundation

/// 选区数值精确输入（纯逻辑，可单测）：像素 ↔ 点换算、字段解析、夹取与应用。
///
/// 坐标系约定：
/// - 选区 / bounds 是视图坐标（左下原点、单位点）；
/// - 输入框里的 W / H / X / Y 都是**屏幕像素**（X 向右、Y 向下，原点 = 屏幕左上角），
///   与 `ScreenSnapshot` / 尺寸角标 / 放大镜的像素口径一致；
/// - 换算比例 = 屏幕 backingScale（1x 屏 1、Retina 2）。
enum SelectionNumericEdit {
    /// 四个可编辑字段（顺序即 Tab 顺序：宽 → 高 → X → Y）
    enum Field: Int, CaseIterable {
        case width, height, x, y

        /// 字段标签（中 / 英）
        var label: String {
            switch self {
            case .width: return L10n.t("宽", "W")
            case .height: return L10n.t("高", "H")
            case .x: return L10n.t("X", "X")
            case .y: return L10n.t("Y", "Y")
            }
        }
    }

    /// 四个字段的像素值
    struct Values: Equatable {
        var width: Int
        var height: Int
        var x: Int
        var y: Int

        /// 按 Tab 顺序取出文本（输入框初值 / 测试用）
        var texts: [String] {
            [String(width), String(height), String(x), String(y)]
        }

        subscript(field: Field) -> Int {
            switch field {
            case .width: return width
            case .height: return height
            case .x: return x
            case .y: return y
            }
        }
    }

    /// 应用结果：全部字段合法 → 应用后的选区；有字段非法 → 指出第一个非法字段（调用方还原）
    enum ApplyResult: Equatable {
        case applied(CGRect)
        case invalid(field: Field)
    }

    // MARK: - 最小尺寸

    /// 最小边长（像素）：至少 4px，同时不低于选区有效下限（`SelectionGeometry.minSide` 点）换算出的像素，
    /// 免得输入 4px 后选区被判成「太小」直接清空。
    static func minPixels(scale: CGFloat) -> Int {
        let s = max(scale, 1)
        return max(4, Int(ceil(SelectionGeometry.minSide * s)))
    }

    // MARK: - 选区 → 字段值

    /// 选区 → 四个像素字段：宽 / 高按最近像素取整；X / Y 是选区左上角相对屏幕左上角的像素坐标
    /// （视图 y 向上 → 屏幕 y 从顶往下）
    static func values(for selection: CGRect, in bounds: CGRect, scale: CGFloat) -> Values {
        let s = max(scale, 1)
        return Values(
            width: Int((selection.width * s).rounded()),
            height: Int((selection.height * s).rounded()),
            x: Int(((selection.minX - bounds.minX) * s).rounded()),
            y: Int(((bounds.maxY - selection.maxY) * s).rounded())
        )
    }

    // MARK: - 解析

    /// 解析单个字段文本：只接受非负整数（可带首尾空白 / 全角数字），其余一律 nil（非法 → 还原）。
    /// 超过 `maxPixels` 视为非法（手滑输入天文数字不进入几何计算）。
    static let maxPixels = 99_999

    static func parse(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? trimmed
        guard normalized.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(normalized) else { return nil }
        guard value >= 0, value <= maxPixels else { return nil }
        return value
    }

    // MARK: - 字段值 → 选区

    /// 四个像素字段 → 选区（视图坐标、点）：宽 / 高夹在 [最小像素, 屏幕像素]；
    /// 位置夹在屏幕内（选区整体不越界）。比例按 `scale` 精确换算成点。
    static func rect(from values: Values, in bounds: CGRect, scale: CGFloat) -> CGRect {
        let s = max(scale, 1)
        let minPx = minPixels(scale: s)
        let maxWidthPx = max(Int((bounds.width * s).rounded(.down)), minPx)
        let maxHeightPx = max(Int((bounds.height * s).rounded(.down)), minPx)
        let widthPx = min(max(values.width, minPx), maxWidthPx)
        let heightPx = min(max(values.height, minPx), maxHeightPx)
        let width = CGFloat(widthPx) / s
        let height = CGFloat(heightPx) / s

        var x = bounds.minX + CGFloat(values.x) / s
        x = min(max(x, bounds.minX), max(bounds.maxX - width, bounds.minX))
        // Y 是「顶边到屏幕顶」的像素：视图 y 向上 → 底边 = bounds.maxY - Y - 高
        var y = bounds.maxY - CGFloat(values.y) / s - height
        y = min(max(y, bounds.minY), max(bounds.maxY - height, bounds.minY))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    // MARK: - 文本 → 选区（编辑器回车应用）

    /// 四个字段文本 → 选区：任一字段解析失败都返回 `.invalid(field:)`（调用方还原成原选区）。
    static func apply(texts: [String], in bounds: CGRect, scale: CGFloat) -> ApplyResult {
        guard texts.count == Field.allCases.count else { return .invalid(field: .width) }
        var parsed: [Int] = []
        for (index, text) in texts.enumerated() {
            guard let value = parse(text) else {
                return .invalid(field: Field.allCases[index])
            }
            parsed.append(value)
        }
        let values = Values(width: parsed[0], height: parsed[1], x: parsed[2], y: parsed[3])
        return .applied(rect(from: values, in: bounds, scale: scale))
    }

    /// 使用说明 / 无障碍提示文案（Tab 打开、回车应用、Esc 取消）
    static var hint: String {
        L10n.t("像素值 · 回车应用 · Esc 取消", "Pixels · ↩ apply · Esc cancel")
    }

    /// Tab 键是否用来打开数值编辑（纯逻辑，可单测）：不带 ⌘ / ⌥ / ⌃ / ⇧ 修饰的 Tab（`\t`）
    static func isOpenEditorKey(charactersIgnoringModifiers: String?, hasModifiers: Bool) -> Bool {
        !hasModifiers && charactersIgnoringModifiers == "\t"
    }

    /// 面板内的编辑键（纯逻辑，可单测）：Esc 取消 / 回车（含小键盘回车）应用
    enum EditKey: Equatable {
        case cancel
        case apply
    }

    static func editKey(charactersIgnoringModifiers: String?) -> EditKey? {
        switch charactersIgnoringModifiers {
        case "\u{1b}": return .cancel        // Esc
        case "\r", "\u{3}": return .apply    // 回车 / 小键盘回车
        default: return nil
        }
    }
}
