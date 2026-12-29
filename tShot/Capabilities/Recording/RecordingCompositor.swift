import AppKit
import CoreGraphics
import CoreMedia
import CoreText
import CoreVideo
import Foundation

/// 录制帧合成器：把实时标注 / 键盘按键 / 摄像头画中画「烧」进抓到的屏幕帧里。
/// 只在有叠加内容时才复制一帧并绘制（没有内容直接返回 nil，调用方原样写原帧、零开销）。
/// 纯 CoreGraphics / CoreText 绘制；坐标统一为输出像素、左上原点（y 向下）。
final class RecordingCompositor {
    /// 录制选区尺寸（点）——标注坐标是选区局部点、y 向上，靠它换算到像素
    private let regionSize: CGSize
    /// 叠加内容状态柜（主线程写、合成线程读）
    private let overlay: RecordingOverlayState
    /// 输出像素缓冲池（按尺寸缓存）：避免每帧 CVPixelBufferCreate 分配 IOSurface。
    /// 只由调用 composite 的帧写入队列（ScreenRecorder.frameQueue）串行访问。
    private var pixelBufferPool: CVPixelBufferPool?
    private var poolPixelSize: RecordingPixelSize?

    init(regionSize: CGSize, overlay: RecordingOverlayState) {
        self.regionSize = regionSize
        self.overlay = overlay
    }

    /// 合成一帧：有内容返回新的 CMSampleBuffer（同尺寸 / 同 PTS），没有内容 / 格式不支持返回 nil。
    func composite(_ sampleBuffer: CMSampleBuffer, now: Date = Date()) -> CMSampleBuffer? {
        let snapshot = overlay.snapshot(now: now)
        guard snapshot.hasContent else { return nil }
        guard let sourceBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) else { return nil }
        // 目前只处理 ScreenCaptureKit 默认的 32BGRA（其它格式宁可不叠加也不花屏）
        guard CVPixelBufferGetPixelFormatType(sourceBuffer) == kCVPixelFormatType_32BGRA else { return nil }

        let width = CVPixelBufferGetWidth(sourceBuffer)
        let height = CVPixelBufferGetHeight(sourceBuffer)
        guard width > 0, height > 0,
              let destination = makePixelBuffer(width: width, height: height) else { return nil }

        // 1. 原帧逐行拷到新缓冲（不直接改抓屏流持有的缓冲）
        // 加锁失败（缓冲区被占用 / 无效）直接放弃这一帧；只在锁成功时才配对 unlock
        guard CVPixelBufferLockBaseAddress(sourceBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        guard CVPixelBufferLockBaseAddress(destination, []) == kCVReturnSuccess else {
            CVPixelBufferUnlockBaseAddress(sourceBuffer, .readOnly)
            return nil
        }
        defer {
            CVPixelBufferUnlockBaseAddress(destination, [])
            CVPixelBufferUnlockBaseAddress(sourceBuffer, .readOnly)
        }
        guard let sourceBase = CVPixelBufferGetBaseAddress(sourceBuffer),
              let destinationBase = CVPixelBufferGetBaseAddress(destination) else { return nil }
        let sourceStride = CVPixelBufferGetBytesPerRow(sourceBuffer)
        let destinationStride = CVPixelBufferGetBytesPerRow(destination)
        let rowBytes = min(width * 4, min(sourceStride, destinationStride))
        for row in 0..<height {
            memcpy(destinationBase.advanced(by: row * destinationStride),
                   sourceBase.advanced(by: row * sourceStride),
                   rowBytes)
        }

        // 2. 在目标缓冲上建 CGContext，并翻成「左上原点、y 向下」的像素坐标。
        //    色彩空间跟随原帧（帧自带 RGB 色域时，叠加的标注 / 按键颜色转换到这个色域；
        //    第 1 步已把原帧像素原样拷进目标缓冲，这里不做画面转换）；帧没带色域 → DeviceRGB（旧行为）
        guard let context = CGContext(
            data: destinationBase,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: destinationStride,
            space: PixelColorSpace.output(for: sourceBuffer),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)

        let pixelSize = RecordingPixelSize(width: width, height: height)
        // 3. 实时标注（复用截图那套 AnnotationPainter，所见即所得）
        if !snapshot.annotations.isEmpty {
            drawAnnotations(snapshot.annotations, in: context, pixelSize: pixelSize)
        }
        // 4. 摄像头画中画（右下角）
        if let cameraImage = snapshot.cameraFrame {
            drawCamera(cameraImage, in: context, pixelSize: pixelSize)
        }
        // 5. 键盘按键显示（底部居中）
        if !snapshot.keystrokes.isEmpty {
            drawKeystrokes(snapshot.keystrokes, in: context, pixelSize: pixelSize, now: now)
        }

        // 6. 封成带原时间戳的新 sample buffer
        var timing = CMSampleTimingInfo(
            duration: CMSampleBufferGetDuration(sampleBuffer),
            presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
            decodeTimeStamp: .invalid
        )
        var output: CMSampleBuffer?
        let status = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: destination,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &output
        )
        return status == noErr ? output : nil
    }

    /// 从按尺寸缓存的 CVPixelBufferPool 取一块输出缓冲（池里没有空闲块时会自动再分配，不覆盖仍在写盘的帧）
    private func makePixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        let size = RecordingPixelSize(width: width, height: height)
        if pixelBufferPool == nil || poolPixelSize != size {
            pixelBufferPool = Self.makePool(width: width, height: height)
            poolPixelSize = size
        }
        if let pixelBufferPool {
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pixelBufferPool, &buffer)
            if status == kCVReturnSuccess, let buffer { return buffer }
        }
        // 池创建 / 取块失败（极少）：退回一次性创建，保证这一帧照常叠加
        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                         kCVPixelFormatType_32BGRA,
                                         attributes as CFDictionary, &buffer)
        return status == kCVReturnSuccess ? buffer : nil
    }

    private static func makePool(width: Int, height: Int) -> CVPixelBufferPool? {
        let poolAttributes: [String: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey as String: 3
        ]
        let bufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(kCFAllocatorDefault,
                                             poolAttributes as CFDictionary,
                                             bufferAttributes as CFDictionary,
                                             &pool)
        return status == kCVReturnSuccess ? pool : nil
    }

    // MARK: - 实时标注

    private func drawAnnotations(_ annotations: [Annotation], in context: CGContext, pixelSize: RecordingPixelSize) {
        context.saveGState()
        defer { context.restoreGState() }
        // 标注视图坐标（选区局部点，y 向上）→ 输出像素（左上原点）
        context.concatenate(RecordingOverlayLayout.annotationTransform(regionSize: regionSize, pixelSize: pixelSize))
        // AnnotationPainter 走 AppKit 颜色 / 路径，需要当前 NSGraphicsContext 指向这个 CGContext
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        AnnotationPainter.draw(annotations, mosaic: nil, in: context)
        NSGraphicsContext.current = previous
    }

    // MARK: - 摄像头画中画

    private func drawCamera(_ image: CGImage, in context: CGContext, pixelSize: RecordingPixelSize) {
        guard image.height > 0 else { return }
        let rect = RecordingOverlayLayout.cameraRect(pixelSize: pixelSize,
                                                    videoAspect: CGFloat(image.width) / CGFloat(image.height))
        guard rect.width > 0, rect.height > 0 else { return }
        let corner = RecordingOverlayLayout.cameraCornerRadius(for: rect)

        context.saveGState()
        let clipPath = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
        context.addPath(clipPath)
        context.clip()
        // 当前是 y 向下的像素坐标：局部再翻一次让 CGImage 正向显示
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        context.restoreGState()

        // 浅色描边，深浅背景都分得清
        context.saveGState()
        context.addPath(clipPath)
        context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85))
        context.setLineWidth(max(2, rect.width * 0.012))
        context.strokePath()
        context.restoreGState()
    }

    // MARK: - 键盘按键

    private func drawKeystrokes(_ entries: [KeystrokeEntry], in context: CGContext,
                                pixelSize: RecordingPixelSize, now: Date) {
        let rects = RecordingOverlayLayout.keystrokeRects(labels: entries.map(\.label), pixelSize: pixelSize)
        let fontSize = RecordingOverlayLayout.keystrokeFontSize(pixelSize: pixelSize)
        let font = RecordingOverlayLayout.keystrokeFont(size: fontSize)
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        for (entry, rect) in zip(entries, rects) {
            let opacity = KeystrokeFormatter.opacity(age: now.timeIntervalSince(entry.timestamp))
            guard opacity > 0 else { continue }

            // 胶囊底
            let radius = rect.height / 2
            let capsule = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.saveGState()
            context.addPath(capsule)
            context.setFillColor(CGColor(srgbRed: 0.06, green: 0.07, blue: 0.09, alpha: 0.74 * opacity))
            context.fillPath()
            context.addPath(capsule)
            context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.28 * opacity))
            context.setLineWidth(max(1.5, fontSize * 0.05))
            context.strokePath()
            context.restoreGState()

            // 文字：局部翻成 y 向上，基线垂直居中
            let color = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.96 * opacity)
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: entry.label, attributes: attributes))
            let lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let textX = rect.minX + (rect.width - lineWidth) / 2
            let baselineY = (rect.height - (ascent + descent)) / 2 + descent

            context.saveGState()
            context.translateBy(x: 0, y: rect.maxY)
            context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: textX, y: baselineY)
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }
}
