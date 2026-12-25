import Foundation

/// 截图完成后「缩略通知浮窗」上的文案（纯拼装，可单测）。
/// 两行：标题（做了什么）+ 细节（尺寸 / 文件名 / 自动保存到哪）。
struct OutputNotice: Equatable {
    var title: String
    var detail: String

    init(title: String, detail: String) {
        self.title = title
        self.detail = detail
    }

    /// 按确认动作 + 保存结果拼文案。
    /// - Parameters:
    ///   - action: 这次确认执行的动作（复制 / 保存 / 贴图）
    ///   - pixelWidth/pixelHeight: 最终图像素尺寸
    ///   - savedFileName: 手动保存在面板里选的文件名（可选）
    ///   - autoSavedFileName: 自动保存落盘的文件名（可选）
    static func make(action: ConfirmAction,
                     pixelWidth: Int,
                     pixelHeight: Int,
                     savedFileName: String? = nil,
                     autoSavedFileName: String? = nil) -> OutputNotice {
        let title: String
        switch action {
        case .copy: title = L10n.t("已复制", "Copied")
        case .save, .saveToDirectory: title = L10n.t("已保存", "Saved")
        case .pin: title = L10n.t("已贴图", "Pinned")
        }

        var parts: [String] = ["\(pixelWidth) × \(pixelHeight)"]
        if let savedFileName, !savedFileName.isEmpty {
            parts.append(L10n.t("已保存到 %@", "Saved to %@", String(describing: (savedFileName))))
        }
        if let autoSavedFileName, !autoSavedFileName.isEmpty {
            parts.append(L10n.t("已自动保存 %@", "Auto-saved %@", String(describing: (autoSavedFileName))))
        }
        return OutputNotice(title: title, detail: parts.joined(separator: "  ·  "))
    }
}
