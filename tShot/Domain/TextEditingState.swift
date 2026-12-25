import Cocoa

/// 文本框原位编辑的**值状态**（有单测）。
///
/// 收拢原本散在 `SelectionView` 上的六个存储属性：编辑框矩形 / 正在重编辑的标注 id /
/// 固定左上角锚点 / 编辑字体家族 / 字号 / 颜色。
/// 注意 `NSTextView` 本体（`SelectionView.textEditor`）**不在这里** —— 那是 AppKit 视图，
/// 创建 / 配置 / 上屏 / 收屏都留在视图层；而且各处 `textEditor == nil` 的守卫继续以它为准
/// （唯一事实源，避免两份状态失步）。
///
/// 这里只放纯值计算：按内容算自动尺寸框、最终框夹回选区、结束编辑复位、进入编辑时的属性解析。
struct TextEditingState: Equatable {
    /// 编辑框当前矩形（视图坐标）；`.null` = 没在编辑（等价重构前的 `textEditorRect`）
    var rect: CGRect = .null
    /// 正在重新编辑的已有文本标注 id（双击进入）；nil = 正在新建文本框（等价 `editingTextAnnotationID`）
    var editingAnnotationID: Annotation.ID?
    /// 编辑框的固定左上角锚点（视图坐标）：文字变长向右扩、换行向下扩时锚点不动
    var topLeft: CGPoint = .zero
    /// 编辑所用字体家族内部名
    var fontFamily: String = ""
    /// 编辑所用字号（= 文本标注的 lineWidth）
    var fontSize: CGFloat = TextEditingState.defaultFontSize
    /// 编辑所用颜色（输入框文字 / 光标 / 细边框同色）
    var color: NSColor = .white
    /// 编辑所用不透明度（新建用文本工具当前值；重新编辑沿用原标注）
    var opacity: CGFloat = 1
    /// 编辑所用文本装饰（背景 / 边框 / 阴影）
    var textDecoration: TextDecoration = .none

    /// 默认字号（= 重构前 `SelectionView.textEditorFontSize` 的初值）
    static let defaultFontSize: CGFloat = 24

    /// 值相等：颜色单独用 `isEqual` 比（`NSColor` 不适合参与合成的 Equatable），其余逐字段比
    static func == (lhs: TextEditingState, rhs: TextEditingState) -> Bool {
        lhs.rect == rhs.rect
            && lhs.editingAnnotationID == rhs.editingAnnotationID
            && lhs.topLeft == rhs.topLeft
            && lhs.fontFamily == rhs.fontFamily
            && lhs.fontSize == rhs.fontSize
            && lhs.color.isEqual(rhs.color)
            && lhs.opacity == rhs.opacity
            && lhs.textDecoration == rhs.textDecoration
    }

    // MARK: - 纯规则

    /// 进入编辑时的纯值部分（对应 `beginTextEditing(in:initialText:existing:familyOverride:)` 里
    /// 「算属性 + 算框 + 记锚点」那一段）：
    /// - 已有标注用自己的字体 / 字号 / 颜色（`familyOverride` 优先，缺省回落到文本工具的当前字体）
    /// - 新建文本用文本工具的当前属性
    /// - 框按初始文字量出来（不自动换行），左上角锚点在 `rect` 的左上角
    ///
    /// `NSTextView` 的创建与配置不在这里，留在视图里。
    static func begin(rect: CGRect,
                      initialText: String,
                      existing: Annotation?,
                      familyOverride: String? = nil,
                      textFontFamily: String,
                      textToolStyle: ToolStyle) -> TextEditingState {
        let family: String
        let size: CGFloat
        let color: NSColor
        let opacity: CGFloat
        let decoration: TextDecoration
        if let existing {
            family = familyOverride ?? textFontFamily
            size = existing.lineWidth
            color = existing.color
            opacity = existing.opacity
            decoration = existing.textDecoration
        } else {
            family = textFontFamily
            size = textToolStyle.lineWidth
            color = textToolStyle.color
            opacity = textToolStyle.opacity
            decoration = textToolStyle.textDecoration
        }

        // 固定左上角锚点：文字变长向右扩、换行向下扩（不自动换行）
        let anchor = CGPoint(x: rect.minX, y: rect.maxY)
        let fitted = TextBoxRenderer.boundingRect(originTopLeft: anchor, text: initialText,
                                                  family: family, size: size)
        return TextEditingState(rect: fitted,
                                editingAnnotationID: existing?.id,
                                topLeft: anchor,
                                fontFamily: family,
                                fontSize: size,
                                color: color,
                                opacity: opacity,
                                textDecoration: decoration)
    }

    /// 按当前文字重算自动尺寸框并写回自己的 `rect`（对应 `textEditorDidChange`）：
    /// 从固定左上角锚点量起，文字多长就多宽、回车换行就向下长；返回新框（供视图设 NSTextView 的 frame）
    @discardableResult
    mutating func fitRect(toText text: String) -> CGRect {
        let fitted = TextBoxRenderer.boundingRect(originTopLeft: topLeft, text: text,
                                                  family: fontFamily, size: fontSize)
        rect = fitted
        return fitted
    }

    /// 文本量出来的框夹回选区内：右边 / 下边超出就往左 / 往上推（对应 `clampedTextRect(_:)`）。
    /// 选区为 `.null`（还没框选）时原样返回
    static func clamped(_ rect: CGRect, within selection: CGRect) -> CGRect {
        guard !selection.isNull else { return rect }
        var r = rect
        if r.maxX > selection.maxX { r.origin.x = max(selection.minX, selection.maxX - r.width) }
        if r.minY < selection.minY { r.origin.y = selection.minY }
        if r.maxY > selection.maxY { r.origin.y = selection.maxY - r.height }
        return r
    }

    /// 结束编辑时的复位（对应 `endTextEditing` 里的清理）：
    /// **只清 `rect` 与 `editingAnnotationID`** —— 锚点 / 字体 / 字号 / 颜色照旧留着，
    /// 与重构前的清理范围一致（别顺手多清）
    mutating func endEditing() {
        rect = .null
        editingAnnotationID = nil
    }
}
