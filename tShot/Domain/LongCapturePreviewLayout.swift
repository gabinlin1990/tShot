import CoreGraphics

/// 长截图悬浮遮罩（选区压暗 + 选区边框）的几何（纯几何，可单测）。
/// 选区边框和压暗都画在**选区之外**：即使系统把自家 overlay 采进画面，选区内部像素也不会被碰。
enum LongCaptureOverlayGeometry {
    /// 边框线宽（点）
    static let borderLineWidth: CGFloat = 2
    /// 边框内沿到选区边界的间隙（点）：留出 1 点，抗锯齿也渗不进选区
    static let borderGap: CGFloat = 1
    /// 边框路径中心线相对选区的外扩距离（点）= 间隙 + 线宽一半
    static var borderCenterInset: CGFloat { borderGap + borderLineWidth / 2 }
    /// 压暗镂空相对选区的外扩距离（点）：与边框内沿对齐，压暗不覆盖选区内
    static var dimHoleInset: CGFloat { borderGap }

    /// 边框描边路径矩形（中心线）
    static func borderPathRect(for selection: CGRect) -> CGRect {
        selection.insetBy(dx: -borderCenterInset, dy: -borderCenterInset)
    }

    /// 边框描边实际覆盖范围（含线宽）
    static func borderStrokeBounds(for selection: CGRect) -> CGRect {
        borderPathRect(for: selection).insetBy(dx: -borderLineWidth / 2, dy: -borderLineWidth / 2)
    }

    /// 压暗层的镂空矩形（选区 + 1 点间隙）
    static func dimHoleRect(for selection: CGRect) -> CGRect {
        selection.insetBy(dx: -dimHoleInset, dy: -dimHoleInset)
    }
}

/// 长截图左侧预览面板的布局（纯几何，不依赖 AppKit，可单测）。
/// 坐标约定：屏幕/选区用全局屏幕坐标（点，y 向上）；视图内用视图坐标（左下原点）。
enum LongCapturePreviewLayout {
    /// 面板尺寸：宽 264（按钮行要放下 完成 / 贴图 / 保存 / 取消 四个按钮），高 426（按钮行上方
    /// 多一行「自动滚动」开关；预览视口仍是 240 高）
    static let panelSize = CGSize(width: 264, height: 426)
    /// 自动滚动整行占高：按钮高 28 + 上方间距 6（隐藏时面板整体矮一截，预览视口仍 240 高）
    static let autoScrollRowHeight: CGFloat = 34

    /// 按是否显示自动滚动开关返回面板尺寸（默认隐藏时高 392）
    static func panelSize(showsAutoScroll: Bool) -> CGSize {
        showsAutoScroll ? panelSize
            : CGSize(width: panelSize.width, height: panelSize.height - autoScrollRowHeight)
    }
    /// 面板与屏幕边缘的最小距离
    static let edge: CGFloat = 10
    /// 面板与选区之间的间隔
    static let gap: CGFloat = 12

    /// 预览面板位置：优先放选区左侧；左边放不下放右侧；再不行夹在屏幕内；垂直方向居中对齐选区
    static func panelFrame(selectionScreen: CGRect, screen: CGRect, showsAutoScroll: Bool = true) -> CGRect {
        let size = panelSize(showsAutoScroll: showsAutoScroll)
        var x = selectionScreen.minX - gap - size.width
        if x < screen.minX + edge {
            x = selectionScreen.maxX + gap
        }
        let maxX = max(screen.minX + edge, screen.maxX - size.width - edge)
        x = min(max(x, screen.minX + edge), maxX)

        let desiredY = selectionScreen.midY - size.height / 2
        let maxY = max(screen.minY + edge, screen.maxY - size.height - edge)
        let y = min(max(desiredY, screen.minY + edge), maxY)

        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// 预览图在视口里的绘制矩形（视图坐标，左下原点）：
    /// 宽度铺满视口、等比缩放；图比视口矮时贴顶，比视口高时贴底（露出最新拼上的部分）。
    static func previewDrawRect(canvasSize: CGSize, viewport: CGRect) -> CGRect {
        guard canvasSize.width > 0, canvasSize.height > 0,
              viewport.width > 0, viewport.height > 0 else { return .zero }
        let scale = viewport.width / canvasSize.width
        let height = canvasSize.height * scale
        let y = height <= viewport.height ? viewport.maxY - height : viewport.minY
        return CGRect(x: viewport.minX, y: y, width: viewport.width, height: height)
    }

    /// 面板内部各区域（相对面板 bounds，左下原点；bounds 一般是 264 × 426）
    struct Rects: Equatable {
        let title: CGRect
        let direction: CGRect
        let preview: CGRect
        let status: CGRect
        let warning: CGRect
        /// 「自动滚动 / 停止滚动」开关（按钮行上方整行）
        let autoScrollButton: CGRect
        let finishButton: CGRect
        let pinButton: CGRect
        let saveButton: CGRect
        let cancelButton: CGRect
    }

    static func rects(in bounds: CGRect, showsAutoScroll: Bool = true) -> Rects {
        let pad: CGFloat = 12
        let buttonHeight: CGFloat = 28
        let buttonGap: CGFloat = 6

        // 按钮行（从左到右）：完成（占满剩余宽度）→ 贴图 48 → 保存 60 → 取消 52
        let cancelButton = CGRect(x: bounds.maxX - pad - 52, y: pad, width: 52, height: buttonHeight)
        let saveButton = CGRect(x: cancelButton.minX - buttonGap - 60, y: pad, width: 60, height: buttonHeight)
        let pinButton = CGRect(x: saveButton.minX - buttonGap - 48, y: pad, width: 48, height: buttonHeight)
        let finishButton = CGRect(x: pad, y: pad, width: pinButton.minX - buttonGap - pad, height: buttonHeight)

        // 自动滚动开关：按钮行上方整行（「停止滚动」比其它按钮宽，给它整行最宽裕）；隐藏时为零矩形
        let autoScrollButton = showsAutoScroll
            ? CGRect(x: pad, y: finishButton.maxY + buttonGap, width: bounds.width - pad * 2, height: buttonHeight)
            : .zero

        let statusY = showsAutoScroll ? autoScrollButton.maxY + 8 : finishButton.maxY + 8
        let status = CGRect(x: pad, y: statusY, width: bounds.width - pad * 2, height: 18)
        let warning = CGRect(x: pad, y: status.maxY + 2, width: bounds.width - pad * 2, height: 16)

        let title = CGRect(x: pad, y: bounds.maxY - pad - 22, width: bounds.width - pad * 2, height: 22)
        let direction = CGRect(x: pad, y: title.minY - 2 - 16, width: bounds.width - pad * 2, height: 16)

        let previewTop = direction.minY - 8
        let previewBottom = warning.maxY + 8
        let preview = CGRect(x: pad, y: previewBottom,
                             width: bounds.width - pad * 2,
                             height: max(0, previewTop - previewBottom))

        return Rects(
            title: title,
            direction: direction,
            preview: preview,
            status: status,
            warning: warning,
            autoScrollButton: autoScrollButton,
            finishButton: finishButton,
            pinButton: pinButton,
            saveButton: saveButton,
            cancelButton: cancelButton
        )
    }
}
