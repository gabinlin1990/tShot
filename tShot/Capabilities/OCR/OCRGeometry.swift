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

    /// 按阅读顺序排：多栏文章先按栏读（左栏从上到下，再右栏），其余按行读（上→下，同行左→右）。
    static func readingOrder(_ lines: [OCRTextLine]) -> [OCRTextLine] {
        guard lines.count > 1 else { return lines }
        if let split = columnSplit(lines) {
            return readingOrder(split.left) + readingOrder(split.right)
        }
        return rowOrder(lines)
    }

    /// 单栏 / 行内排序：先分成「行」（垂直中心差不超过较矮那行高度的一半 → 算同一行），
    /// 行与行从上到下，同一行内从左到右。返回顺序稳定、可预期。
    private static func rowOrder(_ lines: [OCRTextLine]) -> [OCRTextLine] {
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

    // MARK: - 多栏分栏

    /// 每栏至少几行才尝试分栏（小片段 / 2×2 这样的小表格仍按行读）
    private static let columnMinLines = 4
    /// 栏间空白至少占选区宽度的比例
    private static let columnGutterMin: CGFloat = 0.025
    /// 一栏里行宽至少差这么多才算「文章栏」（等宽单元格更像表格 → 保持按行读）
    private static let columnRaggedMin: CGFloat = 0.02

    /// 两栏检测：找一条所有行都不跨过的竖向空白带，且左右两栏各 ≥`columnMinLines` 行、
    /// 两边的行宽都参差不齐（正文段落）才拆栏；否则 nil（按行读）。
    /// 取舍：栏式正文避免了「左一行右一行」交错；表格（每栏行宽整齐）仍按行读。
    private static func columnSplit(_ lines: [OCRTextLine]) -> (left: [OCRTextLine], right: [OCRTextLine])? {
        let minCount = columnMinLines
        guard lines.count >= minCount * 2 else { return nil }
        let sorted = lines.sorted { lhs, rhs in
            let a = lhs.boundingBox
            let b = rhs.boundingBox
            if a.minX != b.minX { return a.minX < b.minX }
            return a.maxX < b.maxX
        }
        var bestGap: CGFloat = 0
        var bestSplit: Int?
        for split in minCount...(sorted.count - minCount) {
            let left = Array(sorted[..<split])
            let right = Array(sorted[split...])
            guard let leftMaxX = left.map({ $0.boundingBox.maxX }).max(),
                  let rightMinX = right.map({ $0.boundingBox.minX }).min() else { continue }
            let gap = rightMinX - leftMaxX
            guard gap >= columnGutterMin, gap > bestGap else { continue }
            guard hasRaggedWidths(left), hasRaggedWidths(right) else { continue }
            bestGap = gap
            bestSplit = split
        }
        guard let split = bestSplit else { return nil }
        return (Array(sorted[..<split]), Array(sorted[split...]))
    }

    private static func hasRaggedWidths(_ lines: [OCRTextLine]) -> Bool {
        let widths = lines.map { $0.boundingBox.width }
        guard let lo = widths.min(), let hi = widths.max() else { return false }
        return hi - lo >= columnRaggedMin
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
