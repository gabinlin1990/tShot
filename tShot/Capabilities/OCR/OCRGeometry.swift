import CoreGraphics

/// OCR 坐标换算 / 行排序的纯函数（可单测）。
/// 约定：OCR 结果的 boundingBox 是「归一化、左下原点」——和 Vision 一致，
/// 也正好和选区视图坐标系（左下原点）同方向，所以映射到视图只要缩放 + 平移，不用翻 Y。
enum OCRGeometry {
    /// 归一化框 → 选区视图坐标（左下原点，点）。
    /// 用于在遮罩上给识别到的文字画高亮框。
    static func viewRect(forNormalizedBox box: CGRect, selection: CGRect) -> CGRect {
        CGRect(
            x: selection.minX + box.minX * selection.width,
            y: selection.minY + box.minY * selection.height,
            width: box.width * selection.width,
            height: box.height * selection.height
        )
    }

    /// 归一化框 → 图像像素矩形（左上原点，像素）。
    /// 用于在裁剪后的图（或冻结整屏图）上直接画高亮。
    static func pixelRect(forNormalizedBox box: CGRect, imageSize: CGSize) -> CGRect {
        CGRect(
            x: box.minX * imageSize.width,
            y: (1 - box.maxY) * imageSize.height,
            width: box.width * imageSize.width,
            height: box.height * imageSize.height
        )
    }

    /// 按阅读顺序排：先分成「行」（垂直中心差不超过较矮那行高度的一半 → 算同一行），
    /// 行与行从上到下，同一行内从左到右。返回顺序稳定、可预期。
    static func readingOrder(_ lines: [OCRTextLine]) -> [OCRTextLine] {
        guard lines.count > 1 else { return lines }

        // 先按上→下、同高再左→右排序，作为分组的起点
        let sorted = lines.sorted { lhs, rhs in
            let a = lhs.boundingBox
            let b = rhs.boundingBox
            if a.midY != b.midY { return a.midY > b.midY }
            return a.minX < b.minX
        }

        var rows: [[OCRTextLine]] = []
        for line in sorted {
            if let anchor = rows.last?.first, isSameRow(anchor, line) {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }

        return rows.flatMap { row in
            row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
        }
    }

    /// OCR 进度提示小浮窗的位置（全局屏幕坐标，点）：贴选区上方居中；
    /// 上方放不下翻到下方；水平和垂直都夹在屏幕内。
    static func progressHUDFrame(selectionScreen: CGRect, screen: CGRect, size: CGSize) -> CGRect {
        let gap: CGFloat = 12
        let edge: CGFloat = 8
        let maxX = max(screen.minX + edge, screen.maxX - size.width - edge)
        let x = min(max(selectionScreen.midX - size.width / 2, screen.minX + edge), maxX)

        var y = selectionScreen.maxY + gap
        if y + size.height > screen.maxY - edge {
            y = selectionScreen.minY - gap - size.height
        }
        let maxY = max(screen.minY + edge, screen.maxY - size.height - edge)
        y = min(max(y, screen.minY + edge), maxY)

        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// 两行是否算同一行：垂直中心差 ≤ 较矮那行高度的一半（零高度时用极小阈值兜底）
    private static func isSameRow(_ lhs: OCRTextLine, _ rhs: OCRTextLine) -> Bool {
        let a = lhs.boundingBox
        let b = rhs.boundingBox
        let threshold = max(min(a.height, b.height) * 0.5, 0.0001)
        return abs(a.midY - b.midY) <= threshold
    }
}
