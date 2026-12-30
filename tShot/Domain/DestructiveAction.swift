import Foundation

/// 破坏性操作确认框里按钮的角色（纯配置；UI 侧按此建 NSAlert）。
enum DestructiveAlertButtonRole: Equatable {
    /// 安全项：默认按钮（回车 / Esc 都落在它上面，不执行破坏性动作）。
    case cancel
    /// 危险项：`hasDestructiveAction = true`（系统红色按钮，只在用户明确点击时执行）。
    case destructive
}

/// 确认框按钮（标题 + 角色）。
struct DestructiveAlertButton: Equatable {
    let title: String
    let role: DestructiveAlertButtonRole
}

/// 破坏性操作确认框的纯数据：统一「取消在前（默认 / 回车 / Esc），危险动作在后（红色 destructive）」。
/// 文案固定点名对象数量 / 不可逆后果；测试直接断言按钮角色、顺序与文案。
struct DestructiveConfirmation: Equatable {
    let title: String
    let message: String
    let cancelTitle: String
    let confirmTitle: String

    var buttons: [DestructiveAlertButton] {
        [DestructiveAlertButton(title: cancelTitle, role: .cancel),
         DestructiveAlertButton(title: confirmTitle, role: .destructive)]
    }

    /// 默认按钮（回车 / Esc）固定是取消：索引 0。
    var defaultButtonIndex: Int { 0 }
    /// 危险按钮固定在第 2 个：索引 1，必须走系统 destructive 角色（红色）。
    var destructiveButtonIndex: Int { 1 }

    /// UI 侧把 `buttons[destructiveButtonIndex]` 的 `hasDestructiveAction` 设为 true。
    var confirmsWithDestructiveRole: Bool { true }
}

/// 各破坏性操作的确认框配置（文案唯一事实源，UI 与单测共用）。
enum DestructiveConfirmations {
    /// 清空暂存（批量删除暂存里的全部截图 + 编辑文档，不可恢复）
    static func clearShelf(count: Int) -> DestructiveConfirmation {
        DestructiveConfirmation(
            title: L10n.t("清空全部暂存截图？", "Clear all shelved screenshots?"),
            message: L10n.t("将永久删除暂存里的 %@ 张截图及其编辑文档，且无法撤销。",
                            "This permanently deletes %@ shelved screenshots and their edit documents, and can't be undone.",
                            String(describing: count)),
            cancelTitle: L10n.t("取消", "Cancel"),
            confirmTitle: L10n.t("清空全部", "Clear All")
        )
    }

    /// 清空录屏实时标注（清掉这次录屏里已画的全部标注，不可恢复）
    static func clearRecordingAnnotations() -> DestructiveConfirmation {
        DestructiveConfirmation(
            title: L10n.t("清空全部标注？", "Clear all annotations?"),
            message: L10n.t("这次录屏里已画的标注会全部删除，且无法撤销。",
                            "All annotations drawn in this recording will be removed, and can't be undone."),
            cancelTitle: L10n.t("取消", "Cancel"),
            confirmTitle: L10n.t("清空", "Clear")
        )
    }

    /// 恢复默认工具样式（清掉每个工具记住的颜色 / 大小 / 打码样式等，不可恢复）
    static func resetToolStyles() -> DestructiveConfirmation {
        DestructiveConfirmation(
            title: L10n.t("恢复默认工具样式？", "Reset tool styles?"),
            message: L10n.t("每种工具记住的颜色、大小、打码样式等自定义设置都会被清除，且无法撤销。",
                            "Custom colors, sizes, redaction styles and other per-tool settings will be cleared, and can't be undone."),
            cancelTitle: L10n.t("取消", "Cancel"),
            confirmTitle: L10n.t("重置", "Reset")
        )
    }

    /// 工具区选区快捷键全部恢复默认（清掉全部自定义绑定，不可恢复）
    static func resetAllSelectionShortcuts() -> DestructiveConfirmation {
        DestructiveConfirmation(
            title: L10n.t("全部恢复默认快捷键？", "Reset all tool-area shortcuts?"),
            message: L10n.t("工具区的全部自定义快捷键都会被清除并恢复为默认，且无法撤销。",
                            "All custom tool-area shortcuts will be cleared and restored to defaults, and can't be undone."),
            cancelTitle: L10n.t("取消", "Cancel"),
            confirmTitle: L10n.t("全部恢复默认", "Reset All")
        )
    }

    /// 删除水印库条目（水印库里删掉一条，已应用到图片上的不受影响）
    static func deleteWatermark(name: String) -> DestructiveConfirmation {
        DestructiveConfirmation(
            title: L10n.t("删除水印库条目？", "Delete this watermark?"),
            message: L10n.t("会从水印库里删除「%@」。已经应用到图片上的水印不受影响。",
                            "“%@” will be removed from the library. Watermarks already applied to images stay as they are.",
                            name),
            cancelTitle: L10n.t("取消", "Cancel"),
            confirmTitle: L10n.t("删除", "Delete")
        )
    }

    /// 删除用户快捷键方案（方案删除后不可恢复，当前会切回轻快两键）
    static func deleteHotKeyScheme(name: String) -> DestructiveConfirmation {
        DestructiveConfirmation(
            title: L10n.t("删除「%@」？", "Delete “%@”?", name),
            message: L10n.t("方案删除后不可恢复；当前会切回「轻快两键」。",
                            "This can't be undone. The active scheme switches back to Quick Two-Key."),
            cancelTitle: L10n.t("取消", "Cancel"),
            confirmTitle: L10n.t("删除", "Delete")
        )
    }
}
