import Cocoa

/// 一张截图编辑中的「文档内容」：选区 + 标注。
/// 也是撤销/重做快照（`HistoryStack<AnnotationDocument>`）的记录单元——
/// 只含文档，不含工具栏 / 选中 / 色盘 / 工具样式等交互状态。
struct AnnotationDocument: Equatable {
    var selection: CGRect
    var annotations: [Annotation]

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
}
