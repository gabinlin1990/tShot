import Cocoa

// 放大镜取色单测：像素坐标换算 / hex 换算 / 取样窗口 / 面板位置（翻转与夹取）/ 显示时机 / 真实取色
private var magFailures = 0
private var magChecks = 0

private func mExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    magChecks += 1
    if !condition {
        magFailures += 1
        print("  ✗ ColorMagnifierTests.swift:\(line)  \(message)")
    }
}

private func mExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    mExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

/// 造一张纯数据的小图（row 0 = 图像顶行），用来验证真实像素取样
private func makeTestImage(pixels: [UInt8], width: Int, height: Int) -> CGImage? {
    var bytes = pixels
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width * 4, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    return context?.makeImage()
}

func runColorMagnifierTests() -> Int {
    magFailures = 0
    magChecks = 0

    // MARK: 1) hex 换算

    let red = ColorMagnifier.Sample(red: 255, green: 0, blue: 0)
    mExpectEqual(red.hex, "#FF0000", "纯红 → #FF0000")
    mExpectEqual(ColorMagnifier.hexString(red: 10, green: 11, blue: 12), "#0A0B0C", "补零 → #0A0B0C")
    mExpectEqual(ColorMagnifier.hexString(ColorMagnifier.Sample(red: 163, green: 79, blue: 28)), "#A34F1C", "大写十六进制")

    // MARK: 2) 视图坐标 → 图像像素坐标（2x Retina：图像是视图的两倍）

    let viewSize = CGSize(width: 1440, height: 900)
    let imageSize = CGSize(width: 2880, height: 1800)
    let mid = ColorMagnifier.pixelCoordinate(viewPoint: CGPoint(x: 100, y: 100), viewSize: viewSize, imageSize: imageSize)
    mExpectEqual(mid.x, 200, "x 按缩放比放大")
    mExpectEqual(mid.y, 1600, "视图 y 向上、图像 y 向下 → 要翻过来")
    let topLeft = ColorMagnifier.pixelCoordinate(viewPoint: CGPoint(x: 0, y: 900), viewSize: viewSize, imageSize: imageSize)
    mExpectEqual(topLeft.x, 0, "视图左上角 → 图像 x 0")
    mExpectEqual(topLeft.y, 0, "视图左上角 → 图像 y 0（第一行）")
    let bottomRight = ColorMagnifier.pixelCoordinate(viewPoint: CGPoint(x: 1440, y: 0),
                                                     viewSize: viewSize, imageSize: imageSize)
    mExpectEqual(bottomRight.x, 2879, "视图最右 → 夹在图像最后一列")
    mExpectEqual(bottomRight.y, 1799, "视图最下 → 夹在图像最后一行")
    let oneToOne = ColorMagnifier.pixelCoordinate(viewPoint: CGPoint(x: 12, y: 34),
                                                  viewSize: CGSize(width: 100, height: 100),
                                                  imageSize: CGSize(width: 100, height: 100))
    mExpectEqual(oneToOne.x, 12, "1x 屏：x 直接对应像素")
    mExpectEqual(oneToOne.y, 66, "1x 屏：y 翻转（100 - 34）")
    let degenerate = ColorMagnifier.pixelCoordinate(viewPoint: CGPoint(x: 5, y: 5), viewSize: .zero, imageSize: imageSize)
    mExpect(degenerate.x == 0 && degenerate.y == 0, "视图尺寸为 0 → 退回 (0, 0)")

    // MARK: 3) 放大镜取样窗口（11×11 像素，靠边贴边不越界）

    let centered = ColorMagnifier.zoomRegion(imageSize: CGSize(width: 200, height: 200), center: (x: 100, y: 100))
    mExpectEqual(centered, CGRect(x: 95, y: 95, width: 11, height: 11), "中心像素在正中 → 左右各 5 格")
    let nearLeftTop = ColorMagnifier.zoomRegion(imageSize: CGSize(width: 200, height: 200), center: (x: 3, y: 2))
    mExpectEqual(nearLeftTop, CGRect(x: 0, y: 0, width: 11, height: 11), "贴左上角 → 窗口停在 (0,0)")
    let nearRightBottom = ColorMagnifier.zoomRegion(imageSize: CGSize(width: 200, height: 200), center: (x: 199, y: 198))
    mExpectEqual(nearRightBottom, CGRect(x: 189, y: 189, width: 11, height: 11), "贴右下角 → 窗口回退到图像内")
    let tiny = ColorMagnifier.zoomRegion(imageSize: CGSize(width: 4, height: 3), center: (x: 2, y: 1))
    mExpectEqual(tiny, CGRect(x: 0, y: 0, width: 4, height: 3), "图像比窗口小时 → 就是整张图")

    // MARK: 4) 面板尺寸 / 内部布局

    let panelSize = ColorMagnifier.panelSize(infoWidth: 40)
    mExpectEqual(panelSize.width, ColorMagnifier.lensSide + ColorMagnifier.padding * 2, "信息行窄 → 宽度由镜片决定")
    mExpectEqual(panelSize.height,
                 ColorMagnifier.padding + ColorMagnifier.lensSide + ColorMagnifier.infoGap
                    + ColorMagnifier.infoHeight + ColorMagnifier.padding, "高度 = 内边距 + 镜片 + 间距 + 信息行 + 内边距")
    let widePanel = ColorMagnifier.panelSize(infoWidth: 260)
    mExpectEqual(widePanel.width, 260 + ColorMagnifier.padding * 2, "信息行更宽 → 面板跟着变宽")
    let panel = CGRect(origin: .zero, size: panelSize)
    mExpectEqual(ColorMagnifier.lensRect(in: panel),
                 CGRect(x: panel.midX - ColorMagnifier.lensSide / 2,
                        y: panel.maxY - ColorMagnifier.padding - ColorMagnifier.lensSide,
                        width: ColorMagnifier.lensSide, height: ColorMagnifier.lensSide),
                 "镜片在面板上方、水平居中")
    mExpectEqual(ColorMagnifier.infoRect(in: panel),
                 CGRect(x: ColorMagnifier.padding, y: ColorMagnifier.padding,
                        width: panel.width - ColorMagnifier.padding * 2, height: ColorMagnifier.infoHeight),
                 "信息行在镜片下方")

    // MARK: 5) 面板位置（默认右下 → 靠边翻转 → 夹在屏幕内）

    let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let defaultFrame = ColorMagnifier.panelFrame(cursor: CGPoint(x: 400, y: 500), panelSize: panelSize, bounds: bounds)
    mExpectEqual(defaultFrame.minX, 400 + ColorMagnifier.cursorGap, "默认放光标右侧")
    mExpect( !defaultFrame.contains(CGPoint(x: 400, y: 500)), "面板不盖住光标（十字线的中心点要看得见）")
    let flipped = ColorMagnifier.panelFrame(cursor: CGPoint(x: 1430, y: 500), panelSize: panelSize, bounds: bounds)
    mExpectEqual(flipped.maxX, 1430 - ColorMagnifier.cursorGap, "靠右边缘 → 翻到光标左侧")
    mExpect(flipped.maxX <= bounds.maxX, "翻过去后不越出右边界")
    let bottomFlip = ColorMagnifier.panelFrame(cursor: CGPoint(x: 400, y: 20), panelSize: panelSize, bounds: bounds)
    mExpectEqual(bottomFlip.minY, 20 + ColorMagnifier.cursorGap, "贴近下边缘 → 翻到光标上方")
    mExpect(bottomFlip.minY >= bounds.minY, "翻上去后不越出下边界")
    let tinyBounds = CGRect(x: 0, y: 0, width: 200, height: 160)
    let squeezed = ColorMagnifier.panelFrame(cursor: CGPoint(x: 5, y: 5), panelSize: panelSize, bounds: tinyBounds)
    mExpect(squeezed.minX >= tinyBounds.minX && squeezed.maxX <= tinyBounds.maxX, "屏幕太小也夹在 bounds 内（x）")
    mExpect(squeezed.minY >= tinyBounds.minY && squeezed.maxY <= tinyBounds.maxY, "屏幕太小也夹在 bounds 内（y）")

    // MARK: 6) 显示时机

    mExpect(ColorMagnifier.shouldShow(.idle), "什么都没在干 → 显示放大镜")
    mExpect(!ColorMagnifier.shouldShow(ColorMagnifier.Visibility(isDragging: true)), "正在拖框/移动/拉伸 → 不显示")
    mExpect(!ColorMagnifier.shouldShow(ColorMagnifier.Visibility(isTextEditing: true)), "正在输入文字 → 不显示")
    mExpect(!ColorMagnifier.shouldShow(ColorMagnifier.Visibility(isPickerOpen: true)), "色盘打开 → 不显示")
    mExpect(!ColorMagnifier.shouldShow(ColorMagnifier.Visibility(isOverToolbar: true)), "悬停工具栏 → 不显示")
    mExpect(!ColorMagnifier.shouldShow(ColorMagnifier.Visibility(isOverPicker: true)), "悬停在色盘上 → 不显示")
    mExpect(!ColorMagnifier.shouldShow(ColorMagnifier.Visibility(isCursorInside: false)), "光标不在遮罩上 → 不显示")
    mExpect(!ColorMagnifier.shouldShow(ColorMagnifier.Visibility(isSelectionSettled: true)), "选区已定下来 → 不再采样颜色 / 显示坐标")

    // MARK: 7) 真实像素取样（2×2 小图：row 0 = 顶行）

    // row 0: 红 / 绿；row 1: 蓝 / 白
    let pixels: [UInt8] = [
        255, 0, 0, 255,  0, 255, 0, 255,
        0, 0, 255, 255,  255, 255, 255, 255
    ]
    if let image = makeTestImage(pixels: pixels, width: 2, height: 2) {
        mExpectEqual(ColorMagnifier.sample(from: image, pixel: (x: 0, y: 0)), ColorMagnifier.Sample(red: 255, green: 0, blue: 0),
                    "左上像素 → 红")
        mExpectEqual(ColorMagnifier.sample(from: image, pixel: (x: 1, y: 0)), ColorMagnifier.Sample(red: 0, green: 255, blue: 0),
                    "右上像素 → 绿")
        mExpectEqual(ColorMagnifier.sample(from: image, pixel: (x: 0, y: 1)), ColorMagnifier.Sample(red: 0, green: 0, blue: 255),
                    "左下像素 → 蓝")
        mExpectEqual(ColorMagnifier.sample(from: image, pixel: (x: 1, y: 1)),
                    ColorMagnifier.Sample(red: 255, green: 255, blue: 255), "右下像素 → 白")
        mExpect(ColorMagnifier.sample(from: image, pixel: (x: 2, y: 0)) == nil, "越界取样 → nil（不崩）")
    } else {
        mExpect(false, "构造测试图失败（CGContext 创建失败）")
    }

    if magFailures == 0 {
        print("✅ ColorMagnifier \(magChecks) 项断言全部通过")
    } else {
        print("❌ ColorMagnifier \(magFailures)/\(magChecks) 项断言失败")
    }
    return magFailures
}
