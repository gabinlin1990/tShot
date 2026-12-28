import CoreGraphics
import Foundation

/// 一次截图的「可编辑文档」（暂存里与成品 PNG 并存）：
/// 未标注源图 + 选区裁切框 + 矢量标注 + 整图变换。
///
/// 坐标系与 `SelectionView` 视图一致：左下原点、点；画布尺寸 = 源图按点显示的尺寸
/// （`sourcePixelWidth / canvasWidth` 即像素比例，1x / 2x / 缩放屏统一走这条换算）。
/// 成品 PNG 由 `AnnotationRenderer.render` + `OutputTransform.apply` 从文档派生，
/// 历史重编辑只改文档、重新渲染，不拿烧录过的成品当底图。
///
/// 纯 Foundation / CoreGraphics，可单测。
struct CaptureDocument: Equatable, Codable, VersionedSnapshot {
    /// 当前快照格式版本
    static let currentVersion = 1

    var version: Int
    /// 未标注源图在暂存目录里的文件名（`{id}.source.png`，或源图就是成品时的 `{id}.png`）
    var sourceFileName: String
    var sourcePixelWidth: Int
    var sourcePixelHeight: Int
    /// 画布尺寸（点，文档坐标系的宽高）
    var canvasWidth: Double
    var canvasHeight: Double
    var selection: CGRect
    var annotations: [Annotation]
    var transform: OutputTransform
    /// 这张图的水印（按图独立保存；老文档没有该字段 → 解码为 nil）
    var watermark: Watermark?

    init(version: Int = CaptureDocument.currentVersion,
         sourceFileName: String,
         sourcePixelWidth: Int,
         sourcePixelHeight: Int,
         canvasSize: CGSize,
         selection: CGRect,
         annotations: [Annotation],
         transform: OutputTransform,
         watermark: Watermark? = nil) {
        self.version = version
        self.sourceFileName = sourceFileName
        self.sourcePixelWidth = sourcePixelWidth
        self.sourcePixelHeight = sourcePixelHeight
        self.canvasWidth = Double(canvasSize.width)
        self.canvasHeight = Double(canvasSize.height)
        self.selection = selection
        self.annotations = annotations
        self.transform = transform
        self.watermark = watermark
    }

    private enum CodingKeys: String, CodingKey {
        case version, sourceFileName, sourcePixelWidth, sourcePixelHeight
        case canvasWidth, canvasHeight, selection, annotations, transform, watermark
    }

    /// 宽容解码：`watermark` 是后加的可选字段，老文档缺字段 / 类型不对一律解码为 nil（不连累整份文档）
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        sourceFileName = try container.decode(String.self, forKey: .sourceFileName)
        sourcePixelWidth = try container.decode(Int.self, forKey: .sourcePixelWidth)
        sourcePixelHeight = try container.decode(Int.self, forKey: .sourcePixelHeight)
        canvasWidth = try container.decode(Double.self, forKey: .canvasWidth)
        canvasHeight = try container.decode(Double.self, forKey: .canvasHeight)
        selection = try container.decode(CGRect.self, forKey: .selection)
        annotations = try container.decode([Annotation].self, forKey: .annotations)
        transform = try container.decode(OutputTransform.self, forKey: .transform)
        watermark = try? container.decodeIfPresent(Watermark.self, forKey: .watermark)
    }

    var canvasSize: CGSize { CGSize(width: canvasWidth, height: canvasHeight) }
    var sourcePixelSize: CGSize { CGSize(width: sourcePixelWidth, height: sourcePixelHeight) }

    /// 画布全幅矩形（原点 0,0）
    var fullCanvasRect: CGRect { CGRect(origin: .zero, size: canvasSize) }

    /// 文档内容是否可信：源图文件名是纯文件名、尺寸为正、选区有限且与画布有交集。
    var isValid: Bool {
        guard version == Self.currentVersion,
              !sourceFileName.isEmpty,
              sourceFileName == (sourceFileName as NSString).lastPathComponent,
              sourcePixelWidth > 0, sourcePixelHeight > 0,
              canvasWidth.isFinite, canvasHeight.isFinite,
              canvasWidth >= 1, canvasHeight >= 1,
              !selection.isNull, selection.width.isFinite, selection.height.isFinite,
              selection.origin.x.isFinite, selection.origin.y.isFinite,
              selection.width >= 1, selection.height >= 1 else { return false }
        let canvas = CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight)
        return !selection.intersection(canvas).isNull
    }

    /// 用新的选区 / 标注 / 变换生成一份文档（源图引用与画布尺寸不变）
    func updating(selection: CGRect, annotations: [Annotation],
                  transform: OutputTransform) -> CaptureDocument {
        var copy = self
        copy.selection = selection
        copy.annotations = annotations
        copy.transform = transform
        return copy
    }

    // MARK: - 编解码（版本化信封 + 合法性校验）

    static func encode(_ document: CaptureDocument) -> Data? {
        guard document.isValid else { return nil }
        return VersionedSnapshotStore.encode(document)
    }

    /// 解码：非 JSON / 字段缺失 / 版本不认 / 非法几何 / 源图文件名带路径 → nil（调用方降级只读）
    static func decode(from data: Data?) -> CaptureDocument? {
        guard let document = VersionedSnapshotStore.decode(CaptureDocument.self, from: data),
              document.isValid else {
            return nil
        }
        return document
    }
}

/// 可编辑文档的尺寸保护阈值：源图太大时降级只读（仍可复制 / 贴图 / OCR），
/// 避免打开编辑器时把整张超大图拷进 `ScreenSnapshot`（mmap）造成内存峰值 / 卡顿。
enum CaptureEditorPolicy {
    /// 源图像素面积上限（约 6400 万像素：可覆盖 8K 屏整屏、普通长图；超大长图/多屏拼图降级只读）
    static let maxSourcePixels = 64_000_000
    /// 单边像素上限（防止极窄极长图撑爆图层 / 位图尺寸）
    static let maxSourceDimension = 32_768

    static func canEdit(width: Int, height: Int) -> Bool {
        guard width > 0, height > 0,
              width <= maxSourceDimension, height <= maxSourceDimension else { return false }
        return Double(width) * Double(height) <= Double(maxSourcePixels)
    }

    static func canEdit(pixelSize: CGSize) -> Bool {
        canEdit(width: Int(pixelSize.width), height: Int(pixelSize.height))
    }
}

/// 合成画布（跨屏拼接 / 多窗口网格平铺）的通用坐标换算：
/// 把某块源图在视图里的选区矩形映射到合成画布上它的 `placement`（像素、左上原点），再翻成
/// 画布左下原点的点坐标。跨屏拼成一张图与多窗口独立截图共用这一套。
enum ComposedCanvasGeometry {
    /// 画布点尺寸 = 画布像素尺寸 ÷ 统一后的像素比
    static func canvasPointSize(pixelSize: CGSize, scale: CGFloat) -> CGSize {
        guard scale > 0, pixelSize.width > 0, pixelSize.height > 0 else { return .zero }
        return CGSize(width: pixelSize.width / scale, height: pixelSize.height / scale)
    }

    /// 视图中的矩形（点，左下原点）→ 合成画布点坐标（左下原点）的仿射变换（纯平移 + 缩放）。
    /// - Parameters:
    ///   - viewRect: 该块源图在视图坐标里的选区（点）
    ///   - placement: 该块在合成画布里的像素矩形（左上原点）
    ///   - canvasPixelSize: 合成画布像素尺寸
    ///   - scale: 画布像素 ÷ 点
    /// 无效输入 / 未知块 → nil
    static func viewToCanvasTransform(viewRect: CGRect, placement: CGRect,
                                      canvasPixelSize: CGSize, scale: CGFloat) -> CGAffineTransform? {
        guard scale > 0, canvasPixelSize.width > 0, canvasPixelSize.height > 0,
              !viewRect.isNull, viewRect.width > 0, viewRect.height > 0,
              viewRect.minX.isFinite, viewRect.minY.isFinite,
              placement.width > 0, placement.height > 0 else { return nil }
        let sx = placement.width / (viewRect.width * scale)
        let sy = placement.height / (viewRect.height * scale)
        let canvasHeightPoints = canvasPixelSize.height / scale
        let tx = placement.minX / scale - viewRect.minX * sx
        let ty = canvasHeightPoints
            - (placement.minY + placement.height) / scale
            - viewRect.minY * sy
        guard sx.isFinite, sy.isFinite, tx.isFinite, ty.isFinite else { return nil }
        return CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: tx, ty: ty)
    }
}

/// 可编辑文档 → 最终输出图（历史重编辑与截图出图共用同一套口径）：
/// 从未标注源图按选区裁块 → `AnnotationRenderer` 画矢量标注 → 应用整图变换。
enum CaptureDocumentRenderer {
    struct Rendered: Equatable {
        let image: CGImage
        let pointSize: CGSize
    }

    /// - Parameters:
    ///   - document: 文档（只要源图尺寸 / 画布尺寸匹配）
    ///   - source: 未标注源图（像素尺寸必须与文档记录一致）
    ///   - selection: 当前导出裁剪框（文档坐标，点）
    ///   - annotations: 当前矢量标注（文档坐标，点）
    ///   - transform: 整图旋转 / 翻转
    ///   - watermark: 当前水印（nil = 不加；画在每个标注之上）
    /// - Returns: 最终图与 100% 点尺寸；选区无效 / 裁不出像素 / 源图与文档尺寸不符 → nil
    static func render(document: CaptureDocument,
                       source: CGImage,
                       selection: CGRect,
                       annotations: [Annotation],
                       transform: OutputTransform,
                       watermark: Watermark? = nil,
                       watermarkImages: WatermarkPainter.ImageLoader = AnnotationRenderer.defaultWatermarkImages) -> Rendered? {
        guard SelectionGeometry.isValid(selection),
              source.width == document.sourcePixelWidth,
              source.height == document.sourcePixelHeight,
              document.canvasSize.width > 0, document.canvasSize.height > 0 else { return nil }
        let canvasFrame = CGRect(origin: .zero, size: document.canvasSize)
        let imageSize = CGSize(width: source.width, height: source.height)
        guard let pixelRect = CaptureGeometry.pixelRect(for: selection, screenFrame: canvasFrame,
                                                        imageSize: imageSize),
              let cropped = source.cropping(to: pixelRect) else { return nil }
        let rendered = AnnotationRenderer.render(on: cropped, selection: selection, annotations: annotations,
                                                 watermark: watermark, watermarkImages: watermarkImages)
        let finalImage = transform.apply(to: rendered) ?? rendered
        return Rendered(image: finalImage, pointSize: transform.transformedSize(selection.size))
    }
}

/// 确认截图时交给暂存层的文档草稿（还没分配暂存 id / 源图文件名）。
/// 纯值类型：源图由流程层另行编码写入。
struct CaptureDocumentDraft: Equatable {
    var canvasSize: CGSize
    var selection: CGRect
    var annotations: [Annotation]
    var transform: OutputTransform
    /// 这张图的水印（nil = 没有水印）
    var watermark: Watermark? = nil

    /// 从一张整屏（未标注）源图里裁一块的文档草稿：源图 = 整屏抓图，画布 = 屏幕点尺寸，
    /// 选区用该屏视图坐标（原点 = 屏幕左下角），无标注 / 无变换（重复上次选区、跨屏分别两张用）
    static func fullScreenRegion(canvasSize: CGSize, selection: CGRect) -> CaptureDocumentDraft {
        CaptureDocumentDraft(canvasSize: canvasSize, selection: selection,
                             annotations: [], transform: .identity)
    }

    /// 全局屏幕坐标里的选区（左下原点，点）→ 某块屏视图坐标里的选区（原点 = 该屏左下角）
    static func screenLocalSelection(globalRect: CGRect, screenFrame: CGRect) -> CGRect {
        let rect = globalRect.standardized
        return CGRect(x: rect.minX - screenFrame.minX,
                      y: rect.minY - screenFrame.minY,
                      width: rect.width, height: rect.height)
    }

    /// 全画布选区 + 无标注 + 无变换 + 无水印（源图可直接引用成品图）
    var isPristineFullCanvas: Bool {
        annotations.isEmpty
            && watermark == nil
            && transform.isIdentity
            && selection.insetBy(dx: -0.5, dy: -0.5).contains(CGRect(origin: .zero, size: canvasSize))
    }
}
