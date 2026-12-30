import CoreGraphics
import Foundation

/// 选字 helper 面板的纯几何（可单测）：面板窗口 / 图像区域 / 提示浮窗位置。
enum LiveTextPanelLayout {
    /// 面板外圈边框宽度（点）：画在选区内侧之外，不盖住选区里的像素
    static let border: CGFloat = 3
    /// 提示浮窗高 / 宽内边距
    static let hintPadding = CGSize(width: 14, height: 8)
    /// 提示文字字体大小
    static let hintFontSize: CGFloat = 13

    /// 面板窗口 frame：选区矩形外扩一圈边框（选区非法 → nil）
    static func windowFrame(selectionScreen: CGRect, border: CGFloat = LiveTextPanelLayout.border) -> CGRect? {
        guard selectionScreen.origin.x.isFinite, selectionScreen.origin.y.isFinite,
              selectionScreen.width.isFinite, selectionScreen.height.isFinite,
              selectionScreen.width > 0, selectionScreen.height > 0,
              border.isFinite, border >= 0 else { return nil }
        return selectionScreen.insetBy(dx: -border, dy: -border)
    }

    /// 图像 / Live Text 覆盖层在面板窗口里的 frame（窗口 bounds 内缩一圈边框）
    static func imageFrame(windowSize: CGSize, border: CGFloat = LiveTextPanelLayout.border) -> CGRect {
        CGRect(origin: .zero, size: windowSize).insetBy(dx: border, dy: border)
    }

    /// 提示浮窗位置：贴选区上方居中，上方放不下翻到下方，水平 / 垂直夹在屏幕内
    /// （与 OCR 进度提示 HUD 同一套规则，不另造口径）
    static func hintFrame(selectionScreen: CGRect, screenFrame: CGRect, hintSize: CGSize) -> CGRect {
        OCRGeometry.progressHUDFrame(selectionScreen: selectionScreen, screen: screenFrame, size: hintSize)
    }
}

/// 选字面板右键菜单裁剪（#85 实测：`shouldShowMenuForEvent` 不生效，只能在 `updatedMenuFor` 里
/// 返回一个**新建**的 NSMenu，并且菜单项也要新建对象——复用原菜单项会导致菜单不弹）。
/// 这里只做纯文案筛选：只留复制相关项，去掉 Look Up / Translate / 分享等。
enum LiveTextMenuFilter {
    /// 各种界面语言下的「复制」关键字（小写比较）
    static let copyKeywords = ["copy", "复制", "拷贝", "複製", "拷貝", "コピー", "복사",
                               "copier", "kopieren", "copiar", "copia", "копир"]
    /// 「图像」关键字：用来把「复制图像」与「复制文字」区分开
    static let imageKeywords = ["image", "图像", "图片", "圖片", "画像", "이미지",
                                "bild", "imagen", "immagine", "изображен"]

    static func isCopyItem(title: String) -> Bool {
        let lower = title.lowercased()
        return copyKeywords.contains { lower.contains($0) }
    }

    /// 是不是「复制文字」项：复制类且不是「复制图像」
    static func isTextCopyItem(title: String) -> Bool {
        let lower = title.lowercased()
        guard isCopyItem(title: title) else { return false }
        return !imageKeywords.contains { lower.contains($0) }
    }

    /// 保留下来的菜单项文案（保持原顺序）；一个都没有 → nil（调用方保留系统原菜单，免得空菜单不弹）
    static func keptTitles(_ titles: [String]) -> [String]? {
        let kept = titles.filter { isCopyItem(title: $0) }
        return kept.isEmpty ? nil : kept
    }
}
