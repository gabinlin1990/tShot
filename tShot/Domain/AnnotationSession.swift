import Foundation

/// 标注工具
enum AnnotationTool: Hashable {
    case rectangle      // 方框
    case ellipse        // 椭圆（外接矩形内描边）
    case arrow          // 箭头
    case line           // 直线段（两端可拖）
    case brush          // 画笔
    case highlighter    // 高亮笔（半透明粗笔）
    case text           // 文本框
    case step           // 序号（点击放置递增数字）
    case mosaic         // 马赛克（模糊）
}

/// 标注交互状态机（纯 Swift，不依赖 AppKit，单测覆盖）。
/// 管：当前绘制工具、选中的已画标注、色盘开关，以及它们之间的联动规则：
/// - 属性区（颜色/粗细/色盘）只在「正在画新标注」或「选中了某个标注」时显示
/// - 点工具：同键取消；换键清选中并收色盘
/// - 画完一个标注：焦点留在它上面（选中），退出绘制工具，收色盘
/// - 色盘开着时点面板外：先收起；点「＋」只收起不重开（消耗这次点击）
///
/// 选中用标注的稳定 id（`Annotation.ID`）而不是数组下标：
/// 增删/撤销/重做都不会让选中错位到别的标注上。
struct AnnotationSession: Equatable {
    private(set) var activeTool: AnnotationTool?
    private(set) var selectedAnnotationID: Annotation.ID?
    private(set) var isPickerOpen = false
    /// 点过工具按钮后属性区就保持展开 —— 这是工具栏自己的状态：
    /// 撤销/重做/取消工具/取消选中都不会把它收起，只有重新框选 resetAll 才清。
    private(set) var attributesRevealed = false

    /// 属性区是否显示：工具激活 / 有选中标注 / 已点过工具（粘性）
    var showsAttributes: Bool {
        activeTool != nil || selectedAnnotationID != nil || attributesRevealed
    }

    // MARK: - 工具

    /// 点工具栏工具按钮：同一个再点一次取消；切工具会清掉已选标注并收色盘
    mutating func clickTool(_ tool: AnnotationTool) {
        attributesRevealed = true
        if activeTool == tool {
            activeTool = nil
        } else {
            activeTool = tool
            selectedAnnotationID = nil
            isPickerOpen = false
        }
    }

    // MARK: - 标注选中（按稳定 id）

    /// 画完一个标注：它的 id 成为选中项。
    /// 工具保持选中——工具是工具栏自己的状态，不会因为去选区绘图而退出（再点工具按钮才取消）
    mutating func didAddAnnotation(id: Annotation.ID) {
        selectedAnnotationID = id
        isPickerOpen = false
    }

    /// 点中某个已有标注：重新选中它（工具状态不变）
    mutating func selectAnnotation(id: Annotation.ID) {
        selectedAnnotationID = id
    }

    /// 点空白处：取消选中标注（工具状态不变）
    mutating func deselectAnnotation() {
        selectedAnnotationID = nil
    }

    /// 直接恢复「选中的标注 id」（撤销/重做恢复快照时用）
    mutating func setSelectedAnnotation(_ id: Annotation.ID?) {
        selectedAnnotationID = id
    }

    /// 清空全部状态（重新框选 / 选区被改动时调用）
    mutating func resetAll() {
        activeTool = nil
        selectedAnnotationID = nil
        isPickerOpen = false
        attributesRevealed = false
    }

    // MARK: - 色盘

    /// 点「＋」：开 ↔ 关
    mutating func togglePicker() {
        isPickerOpen.toggle()
    }

    /// 直接设置色盘开关
    mutating func setPickerOpen(_ open: Bool) {
        isPickerOpen = open
    }

    /// 选了预设颜色 / 粗细后：色盘收起
    mutating func didPickPreset() {
        isPickerOpen = false
    }

    /// 色盘开着时，这次点击落在面板外：
    /// - 落在「＋」按钮上 → 只收起（消耗掉这次点击，返回 true，避免再触发 toggle 重新打开）
    /// - 落在别处 → 收起，返回 false，让点击继续按正常流程处理
    mutating func consumeOutsideClickWhilePickerOpen(onCustomColorButton: Bool) -> Bool {
        guard isPickerOpen else { return false }
        isPickerOpen = false
        return onCustomColorButton
    }
}
