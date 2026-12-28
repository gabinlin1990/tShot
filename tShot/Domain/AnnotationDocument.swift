import Cocoa

/// 一张截图编辑中的「文档内容」：选区 + 标注 + 整图变换 + 水印（按图独立）。
/// 也是撤销/重做快照（`HistoryStack<AnnotationDocument>`）的记录单元——
/// 只含文档，不含工具栏 / 选中 / 色盘 / 工具样式等交互状态。
struct AnnotationDocument: Equatable {
    var selection: CGRect
    var annotations: [Annotation]
    /// 整图旋转 / 翻转（导出时作用在最终合成图上）；老调用点不传即恒等变换
    var outputTransform: OutputTransform = .identity
    /// 这张图的水印（默认 nil = 没有水印；新图不自动加水印）
    var watermark: Watermark? = nil

    /// 按稳定 id 找标注所在下标（不依赖数组顺序，增删/撤销都不会错位）
    func index(of id: Annotation.ID) -> Int? {
        annotations.firstIndex { $0.id == id }
    }

    func annotation(with id: Annotation.ID) -> Annotation? {
        index(of: id).map { annotations[$0] }
    }

    func contains(id: Annotation.ID) -> Bool {
        index(of: id) != nil
    }

    // MARK: - 图层顺序（上移 / 下移一层）

    /// 调整选中标注在数组里的顺序（数组末尾 = 最上层 = 最后画、命中优先）：
    /// - `.forward`：选中的标注各往上移一层（越过紧邻其上的未选中标注；连续多选作为一组整体越过）
    /// - `.backward`：选中的标注各往下移一层
    /// 未选中标注之间、选中标注之间的相对顺序保持不变。
    static func reordered(_ annotations: [Annotation],
                          selectedIDs: Set<Annotation.ID>,
                          move: AnnotationZOrderMove) -> [Annotation] {
        guard !selectedIDs.isEmpty, annotations.count > 1 else { return annotations }
        var result = annotations
        switch move {
        case .forward:
            guard result.count >= 2 else { return result }
            for index in stride(from: result.count - 2, through: 0, by: -1)
            where selectedIDs.contains(result[index].id) && !selectedIDs.contains(result[index + 1].id) {
                result.swapAt(index, index + 1)
            }
        case .backward:
            guard result.count >= 2 else { return result }
            for index in 1..<result.count
            where selectedIDs.contains(result[index].id) && !selectedIDs.contains(result[index - 1].id) {
                result.swapAt(index, index - 1)
            }
        }
        return result
    }
}

/// 图层顺序调整方向
enum AnnotationZOrderMove: Equatable {
    case forward    // 上移一层（更靠近顶层）
    case backward   // 下移一层（更靠近底层）
}
