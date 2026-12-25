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

    init(version: Int = CaptureDocument.currentVersion,
         sourceFileName: String,
         sourcePixelWidth: Int,
         sourcePixelHeight: Int,
         canvasSize: CGSize,
         selection: CGRect,
         annotations: [Annotation],
         transform: OutputTransform) {
        self.version = version
        self.sourceFileName = sourceFileName
        self.sourcePixelWidth = sourcePixelWidth
        self.sourcePixelHeight = sourcePixelHeight
        self.canvasWidth = Double(canvasSize.width)
        self.canvasHeight = Double(canvasSize.height)
        self.selection = selection
        self.annotations = annotations
        self.transform = transform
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
    /// - Returns: 最终图与 100% 点尺寸；选区无效 / 裁不出像素 / 源图与文档尺寸不符 → nil
    static func render(document: CaptureDocument,
                       source: CGImage,
                       selection: CGRect,
                       annotations: [Annotation],
                       transform: OutputTransform) -> Rendered? {
        guard SelectionGeometry.isValid(selection),
              source.width == document.sourcePixelWidth,
              source.height == document.sourcePixelHeight,
              document.canvasSize.width > 0, document.canvasSize.height > 0 else { return nil }
        let canvasFrame = CGRect(origin: .zero, size: document.canvasSize)
        let imageSize = CGSize(width: source.width, height: source.height)
        guard let pixelRect = CaptureGeometry.pixelRect(for: selection, screenFrame: canvasFrame,
                                                        imageSize: imageSize),
              let cropped = source.cropping(to: pixelRect) else { return nil }
        let rendered = AnnotationRenderer.render(on: cropped, selection: selection, annotations: annotations)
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

    /// 全画布选区 + 无标注 + 无变换（源图可直接引用成品图）
    var isPristineFullCanvas: Bool {
        annotations.isEmpty
            && transform.isIdentity
            && selection.insetBy(dx: -0.5, dy: -0.5).contains(CGRect(origin: .zero, size: canvasSize))
    }
}
