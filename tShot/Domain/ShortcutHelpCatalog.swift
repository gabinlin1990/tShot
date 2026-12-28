import Foundation

/// 快捷键速查浮层的一条：做什么 + 键位显示串（一个键位 / 组合键 / 一组按键，画成一枚键帽）
struct ShortcutHelpEntry: Equatable {
    let title: String
    let keys: String
}

/// 速查浮层的一张卡片 = 一个「页面 / 场景」分组（标题前配 SF Symbol 图标，卡片内两列键帽条目）
struct ShortcutHelpCard: Equatable {
    let id: String
    /// SF Symbol 名（卡片标题前的图标）
    let symbol: String
    let title: String
    let entries: [ShortcutHelpEntry]
}

/// 快捷键速查浮层的内容目录（按页面分组，覆盖所有能按快捷键的界面）：
/// - 选区遮罩的「选区工具 / 选区操作」实时取 `SelectionShortcuts` 当前绑定（用户改键后跟着变）；
/// - 其余页面是各窗口 / 面板里写死的按键：遮罩微调、数值输入、文字编辑、贴图窗口、历史截图窗口、
///   录制控制条、录屏预览与裁剪、OCR 结果 / 译文浮窗、取色。
enum ShortcutHelpCatalog {
    static func cards() -> [ShortcutHelpCard] {
        let toolEntries = SelectionShortcuts.toolCommands.map { command in
            ShortcutHelpEntry(title: SelectionShortcuts.title(for: command),
                              keys: SelectionShortcuts.displayString(for: command))
        }
        let actionEntries = SelectionShortcuts.actionCommands.map { command in
            ShortcutHelpEntry(title: SelectionShortcuts.title(for: command),
                              keys: SelectionShortcuts.displayString(for: command))
        }
        return [
            ShortcutHelpCard(id: "tools", symbol: "square.grid.2x2",
                             title: L10n.t("选区工具", "Selection tools"), entries: toolEntries),
            ShortcutHelpCard(id: "actions", symbol: "bolt",
                             title: L10n.t("选区操作", "Selection actions"), entries: actionEntries),
            ShortcutHelpCard(id: "mask", symbol: "arrow.up.and.down.and.arrow.left.and.right",
                             title: L10n.t("遮罩微调", "Nudge & edit"), entries: [
                ShortcutHelpEntry(title: L10n.t("移动选区或标注", "Move selection or annotation"), keys: "↑ ↓ ← →"),
                ShortcutHelpEntry(title: L10n.t("大步移动（10 点）", "Move by 10 pt"), keys: "⇧ + ↑ ↓ ← →"),
                ShortcutHelpEntry(title: L10n.t("复制选中标注", "Duplicate selected annotation"), keys: "⌘ D"),
                ShortcutHelpEntry(title: L10n.t("删除选中标注", "Delete selected annotation"), keys: "Delete"),
                ShortcutHelpEntry(title: L10n.t("数值输入选区", "Edit selection numerically"), keys: "Tab"),
            ]),
            ShortcutHelpCard(id: "numeric", symbol: "character.textbox",
                             title: L10n.t("数值输入", "Numeric input"), entries: [
                ShortcutHelpEntry(title: L10n.t("切换字段", "Switch field"), keys: "Tab / ⇧ Tab"),
                ShortcutHelpEntry(title: L10n.t("应用", "Apply"), keys: "Return"),
                ShortcutHelpEntry(title: L10n.t("取消", "Cancel"), keys: "Esc"),
            ]),
            ShortcutHelpCard(id: "text", symbol: "text.cursor",
                             title: L10n.t("文字编辑", "Text editing"), entries: [
                ShortcutHelpEntry(title: L10n.t("结束编辑并保留文字", "Finish editing and keep text"), keys: "Esc"),
                ShortcutHelpEntry(title: L10n.t("换行", "New line"), keys: "Return"),
            ]),
            ShortcutHelpCard(id: "pin", symbol: "pin",
                             title: L10n.t("贴图窗口", "Pinned image"), entries: [
                ShortcutHelpEntry(title: L10n.t("复制到剪贴板", "Copy to Clipboard"), keys: "⌘ C"),
                ShortcutHelpEntry(title: L10n.t("保存为文件", "Save to File"), keys: "⌘ S"),
                ShortcutHelpEntry(title: L10n.t("不透明度 ±10%", "Opacity ±10%"), keys: "] / ["),
                ShortcutHelpEntry(title: L10n.t("移动 1 点", "Move 1 pt"), keys: "↑ ↓ ← →"),
                ShortcutHelpEntry(title: L10n.t("移动 10 点", "Move 10 pt"), keys: "⇧ + ↑ ↓ ← →"),
                ShortcutHelpEntry(title: L10n.t("关闭贴图", "Close pinned image"), keys: "Esc"),
            ]),
            ShortcutHelpCard(id: "history", symbol: "clock.arrow.circlepath",
                             title: L10n.t("历史截图窗口", "History window"), entries: [
                ShortcutHelpEntry(title: L10n.t("移动选择", "Move selection"), keys: "↑ ↓ ← →"),
                ShortcutHelpEntry(title: L10n.t("跳到开头 / 结尾", "Jump to first / last"), keys: "Home / End"),
                ShortcutHelpEntry(title: L10n.t("翻页", "Page up / down"), keys: "PgUp / PgDn"),
                ShortcutHelpEntry(title: L10n.t("预览原图", "Quick Look preview"), keys: "Space"),
                ShortcutHelpEntry(title: L10n.t("编辑截图", "Edit screenshot"), keys: "E"),
                ShortcutHelpEntry(title: L10n.t("识别文字", "Recognize text"), keys: "O"),
                ShortcutHelpEntry(title: L10n.t("删除选中", "Delete selected"), keys: "Delete"),
                ShortcutHelpEntry(title: L10n.t("切换焦点", "Move focus"), keys: "Tab / ⇧ Tab"),
            ]),
            ShortcutHelpCard(id: "record", symbol: "record.circle",
                             title: L10n.t("录制控制条", "Recording controls"), entries: [
                ShortcutHelpEntry(title: L10n.t("切换控件", "Switch control"), keys: "Tab / ← →"),
                ShortcutHelpEntry(title: L10n.t("按下当前控件", "Activate current control"), keys: "Space / Return"),
                ShortcutHelpEntry(title: L10n.t("取消录制选区", "Cancel recording selection"), keys: "Esc"),
            ]),
            ShortcutHelpCard(id: "preview", symbol: "film",
                             title: L10n.t("录屏预览与裁剪", "Recording preview & trim"), entries: [
                ShortcutHelpEntry(title: L10n.t("播放 / 暂停", "Play / pause"), keys: "Space"),
                ShortcutHelpEntry(title: L10n.t("切换把手或控件", "Switch handle or control"), keys: "Tab / ⇧ Tab"),
                ShortcutHelpEntry(title: L10n.t("切换裁剪把手", "Switch trim handle"), keys: "↑ / ↓"),
                ShortcutHelpEntry(title: L10n.t("微调裁剪边界", "Nudge trim boundary"), keys: "← / →"),
                ShortcutHelpEntry(title: L10n.t("粗调裁剪边界", "Coarse nudge trim boundary"), keys: "⇧ + ← →"),
                ShortcutHelpEntry(title: L10n.t("保存", "Save"), keys: "Return"),
                ShortcutHelpEntry(title: L10n.t("丢弃录屏", "Discard recording"), keys: "Esc"),
            ]),
            ShortcutHelpCard(id: "ocr", symbol: "text.viewfinder",
                             title: L10n.t("OCR 结果与译文", "OCR & translation"), entries: [
                ShortcutHelpEntry(title: L10n.t("复制全部", "Copy all"), keys: "Return"),
                ShortcutHelpEntry(title: L10n.t("切换控件", "Switch control"), keys: "Tab / ⇧ Tab"),
                ShortcutHelpEntry(title: L10n.t("关闭浮窗", "Close panel"), keys: "Esc"),
            ]),
            ShortcutHelpCard(id: "color", symbol: "eyedropper",
                             title: L10n.t("取色", "Color picker"), entries: [
                ShortcutHelpEntry(title: L10n.t("取消取色", "Cancel color picking"), keys: "Esc"),
            ]),
        ]
    }
}
