import Foundation
import CoreGraphics

// OCR 选区裁剪单测：视图坐标（左下原点、点）→ 整屏截图（左上原点、像素）的纯换算 + 实裁剪
private var cropFailures = 0
private var cropChecks = 0

private func cExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    cropChecks += 1
    if !condition {
        cropFailures += 1
        print("  ✗ OCRTests(Crop).swift:\(line)  \(message)")
    }
}

private func cExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    cExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private func cExpectRect(_ actual: CGRect?, _ expected: CGRect, _ message: String, line: Int = #line) {
    guard let actual else {
        cExpect(false, "\(message) 期望 \(expected)，实际 nil", line: line)
        return
    }
    cExpectEqual(actual, expected, message, line: line)
}

/// 造一张纯色（或带分块）的图，用来验裁剪的位置和尺寸
private func cMakeImage(width: Int, height: Int, fill: (CGContext) -> Void = { _ in }) -> CGImage {
    let ctx = CGContext(
        data: nil, width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    fill(ctx)
    return ctx.makeImage()!
}

/// 把图按 1:1 画进同位图大小的位图上下文再取字节（内存第一行 = 图像最上面那行）
private func cReadBytes(_ image: CGImage) -> [UInt8] {
    let width = image.width, height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let ctx = CGContext(
        data: &bytes, width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return bytes
}

/// 图像像素（左上原点）的 RGB
private func cPixel(_ image: CGImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
    let bytes = cReadBytes(image)
    let index = (y * image.width + x) * 4
    return (bytes[index], bytes[index + 1], bytes[index + 2])
}

/// 跑 OCR 裁剪单测，返回失败断言数（0 = 全过）
func runOCRCropTests() -> Int {
    cropFailures = 0
    cropChecks = 0

    // ============================================================
    // MARK: - 1) 2x 屏：视图点 × 2 = 图像像素
    // ============================================================

    let view2x = CGSize(width: 800, height: 600)
    let image2x = CGSize(width: 1600, height: 1200)
    let sel2x = CGRect(x: 100, y: 50, width: 400, height: 200)
    // x 100×2=200；y 翻转：(600 - (50+200))×2 = 700；400×2=800；200×2=400
    cExpectRect(OCRCrop.pixelRect(selection: sel2x, viewSize: view2x, imageSize: image2x),
                CGRect(x: 200, y: 700, width: 800, height: 400), "2x：视图选区 → 图像像素矩形")

    // ============================================================
    // MARK: - 2) 1x 屏：点数 = 像素数
    // ============================================================

    let view1x = CGSize(width: 800, height: 600)
    let image1x = CGSize(width: 800, height: 600)
    cExpectRect(OCRCrop.pixelRect(selection: sel2x, viewSize: view1x, imageSize: image1x),
                CGRect(x: 100, y: 350, width: 400, height: 200), "1x：视图选区 → 图像像素矩形")

    // 整块屏幕全选 → 正好等于整张图
    cExpectRect(OCRCrop.pixelRect(selection: CGRect(origin: .zero, size: view1x),
                                  viewSize: view1x, imageSize: image1x),
                CGRect(origin: .zero, size: image1x), "1x：全选 → 整张图")
    cExpectRect(OCRCrop.pixelRect(selection: CGRect(origin: .zero, size: view2x),
                                  viewSize: view2x, imageSize: image2x),
                CGRect(origin: .zero, size: image2x), "2x：全选 → 整张图")

    // ============================================================
    // MARK: - 3) 非零原点的选区（2x，还带小数比例：1366×768 → 2732×1536）
    // ============================================================

    let viewBig = CGSize(width: 1366, height: 768)
    let imageBig = CGSize(width: 2732, height: 1536)
    let selBig = CGRect(x: 683, y: 384, width: 200, height: 100)
    // x 683×2=1366；y (768 - 484)×2 = 568；200×2=400；100×2=200
    cExpectRect(OCRCrop.pixelRect(selection: selBig, viewSize: viewBig, imageSize: imageBig),
                CGRect(x: 1366, y: 568, width: 400, height: 200), "2x 非零原点选区")

    // ============================================================
    // MARK: - 4) Y 翻转：视图的「底部」= 图像的「最下面那几行」
    // ============================================================

    let bottomSel = CGRect(x: 0, y: 0, width: 100, height: 100)
    cExpectRect(OCRCrop.pixelRect(selection: bottomSel, viewSize: view1x, imageSize: image1x),
                CGRect(x: 0, y: 500, width: 100, height: 100), "视图底边选区 → 图像最下面 100 行")
    let topSel = CGRect(x: 0, y: 500, width: 100, height: 100)
    cExpectRect(OCRCrop.pixelRect(selection: topSel, viewSize: view1x, imageSize: image1x),
                CGRect(x: 0, y: 0, width: 100, height: 100), "视图顶边选区 → 图像最上面 100 行")

    // ============================================================
    // MARK: - 5) 越界夹取：选区伸出视图外 → 夹进图像内
    // ============================================================

    // 左/下都伸出去 50/30，右边到 150、上边到 120（600 - 120 = 480）
    let overflow = CGRect(x: -50, y: -30, width: 200, height: 150)
    cExpectRect(OCRCrop.pixelRect(selection: overflow, viewSize: view1x, imageSize: image1x),
                CGRect(x: 0, y: 480, width: 150, height: 120), "越界选区夹进图像")

    // 右/上都伸出去：视图 x 700..900、y 500..700 → 图像 x 700..800、y 0..100
    let overflowTopRight = CGRect(x: 700, y: 500, width: 200, height: 200)
    cExpectRect(OCRCrop.pixelRect(selection: overflowTopRight, viewSize: view1x, imageSize: image1x),
                CGRect(x: 700, y: 0, width: 100, height: 100), "右上越界夹进图像")

    // 完全在视图外 → 没有像素可裁
    cExpect(OCRCrop.pixelRect(selection: CGRect(x: 900, y: 100, width: 50, height: 50),
                              viewSize: view1x, imageSize: image1x) == nil,
            "完全在图外的选区 → nil")
    cExpect(OCRCrop.pixelRect(selection: CGRect(x: 0, y: -200, width: 50, height: 50),
                              viewSize: view1x, imageSize: image1x) == nil,
            "下方图外的选区 → nil")

    // ============================================================
    // MARK: - 6) 非整数像素 → 取包含它的整数矩形（integral）
    // ============================================================

    let half = CGSize(width: 100, height: 100)
    let halfImage = CGSize(width: 150, height: 150)     // 1.5x
    // x 1×1.5=1.5、y (100-10)×1.5=135、w 9×1.5=13.5、h 13.5 → 取整 (1, 135, 14, 14)
    cExpectRect(OCRCrop.pixelRect(selection: CGRect(x: 1, y: 1, width: 9, height: 9),
                                  viewSize: half, imageSize: halfImage),
                CGRect(x: 1, y: 135, width: 14, height: 14), "1.5x 小数像素 → 整数矩形")

    // ============================================================
    // MARK: - 7) 过小 / 非法输入 → nil
    // ============================================================

    cExpect(OCRCrop.pixelRect(selection: CGRect(x: 10, y: 10, width: 0.4, height: 30),
                              viewSize: view1x, imageSize: image1x) == nil,
            "宽不足 1 像素 → nil")
    cExpect(OCRCrop.pixelRect(selection: CGRect(x: 10, y: 10, width: 30, height: 0.5),
                              viewSize: view1x, imageSize: image1x) == nil,
            "高不足 1 像素 → nil")
    cExpect(OCRCrop.pixelRect(selection: CGRect(x: 10, y: 10, width: 0, height: 0),
                              viewSize: view1x, imageSize: image1x) == nil, "零宽零高 → nil")
    cExpect(OCRCrop.pixelRect(selection: CGRect.null, viewSize: view1x, imageSize: image1x) == nil,
            "空选区 → nil")
    cExpect(OCRCrop.pixelRect(selection: sel2x, viewSize: .zero, imageSize: image1x) == nil,
            "视图尺寸为 0 → nil")
    cExpect(OCRCrop.pixelRect(selection: sel2x, viewSize: view1x, imageSize: .zero) == nil,
            "图像尺寸为 0 → nil")

    // ============================================================
    // MARK: - 8) crop：真裁一块出来（尺寸 + 位置都对）
    // ============================================================

    let solid8 = cMakeImage(width: 8, height: 8)
    let cropped1x = OCRCrop.crop(from: solid8, viewSize: CGSize(width: 8, height: 8),
                                 selection: CGRect(x: 0, y: 0, width: 8, height: 8))
    cExpectEqual(cropped1x?.width, 8, "1x 全选裁剪宽度")
    cExpectEqual(cropped1x?.height, 8, "1x 全选裁剪高度")

    let cropped2x = OCRCrop.crop(from: solid8, viewSize: CGSize(width: 4, height: 4),
                                 selection: CGRect(x: 1, y: 1, width: 2, height: 2))
    // 2x：像素 (2, 2, 4, 4)
    cExpectEqual(cropped2x?.width, 4, "2x 选区裁剪宽度")
    cExpectEqual(cropped2x?.height, 4, "2x 选区裁剪高度")

    cExpect(OCRCrop.crop(from: solid8, viewSize: CGSize(width: 8, height: 8),
                         selection: CGRect(x: 0, y: 0, width: 0, height: 0)) == nil,
            "零面积选区 → 裁不出图")
    cExpect(OCRCrop.crop(from: solid8, viewSize: CGSize(width: 8, height: 8),
                         selection: CGRect(x: 100, y: 100, width: 4, height: 4)) == nil,
            "图外选区 → 裁不出图")

    // ============================================================
    // MARK: - 9) crop 的位置（Y 翻转没搞反）：右下角涂绿的 4×4 图
    // ============================================================

    // CG 坐标 y 向上：x 2..4、y 0..2 = 图像像素的右下半（行 2..3、列 2..3）
    let quadrant = cMakeImage(width: 4, height: 4) { ctx in
        ctx.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 2, y: 0, width: 2, height: 2))
    }
    let view4 = CGSize(width: 4, height: 4)

    // 视图右下角（与图像右下角同侧）
    let bottomRight = OCRCrop.crop(from: quadrant, viewSize: view4,
                                   selection: CGRect(x: 2, y: 0, width: 2, height: 2))
    cExpectEqual(bottomRight?.width, 2, "右下角裁剪宽度")
    cExpectEqual(bottomRight?.height, 2, "右下角裁剪高度")
    if let bottomRight {
        let center = cPixel(bottomRight, x: 1, y: 1)
        cExpect(center.g > 200 && center.r < 60, "视图右下角 → 图里的右下半（绿），实际 \(center)")
    }

    // 视图左上角 → 图里左上角（红）
    let topLeft = OCRCrop.crop(from: quadrant, viewSize: view4,
                               selection: CGRect(x: 0, y: 2, width: 2, height: 2))
    if let topLeft {
        let center = cPixel(topLeft, x: 1, y: 1)
        cExpect(center.r > 200 && center.g < 60, "视图左上角 → 图里的左上角（红），实际 \(center)")
    } else {
        cExpect(false, "左上角应该能裁出图")
    }

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if cropFailures == 0 {
        print("✅ OCR 裁剪 \(cropChecks) 项断言全部通过")
    } else {
        print("❌ OCR 裁剪 \(cropFailures)/\(cropChecks) 项断言失败")
    }
    return cropFailures
}
