import CoreGraphics

/// 一次鼠标手势（按下 → 拖动 → 松开）期间的临时交互状态（值类型，纯 Swift + CoreGraphics，有单测）。
///
/// 收拢原本散在 `SelectionView` 上一堆存储属性里的「手势期临时状态」：
/// 这些字段只在一次手势内有意义（按下时写入、拖动时读取）；
/// 注意松手时**只有 `mode` 被复位**，其余字段照旧保留到下次按下覆写（`resizeBaseRect` / `annotationDragBase` 等），
/// 所以这里也不提供「松手全清」的方法——保持与重构前的清理时机完全一致。
struct SelectionDragState {
    /// 当前手势模式（`none` = 没在拖动）
    enum Mode: Equatable {
        case none
        case creating                   // 从空白处/选区外按下：重新拉选区
        case moving                     // 按住选区内部：整体移动
        case resizing(SelectionGeometry.Handle)   // 按住选区边/角手柄：拉伸
        case drawingAnnotation          // 标注模式下：正在画新标注（方框 / 椭圆 / 箭头 / 直线 / …）
        case erasing                    // 橡皮擦工具：沿着拖动路径擦画笔 / 高亮笔笔迹
        case movingAnnotation           // 拖已选中的标注：整体平移
        case resizingAnnotation(AnnotationHandle) // 拖标注的手柄：改坐标（方框/椭圆四角 / 箭头、直线两端）
        case pickerWheel                // 色盘滚轮里拖
        case pickerValue                // 色盘明度条里拖
        case widthSlider                // 拖粗细滑块
    }

    var mode: Mode = .none

    var anchor: CGPoint = .zero            // 创建选区/标注时的起点
    var moveGrabOffset: CGPoint = .zero    // 移动选区时：鼠标相对选区左下角的偏移
    var resizeBaseRect: CGRect = .null     // 拉伸选区时：按下那一刻的选区

    // 标注
    var draftAnnotation: Annotation?       // 正在拖的新标注
    var annotationDragBase: Annotation?    // 调整单个标注时：按下前的状态
    /// 拖动标注前：所有被拖标注的快照（多选整组拖动用；单选时也有一项）
    var annotationDragBases: [Annotation] = []
    var annotationDragStart: CGPoint = .zero

    // 橡皮擦：按下前的标注快照 + 累计擦除路径（每次拖动从快照重算，松手整体提交一次历史）
    var eraseBaseAnnotations: [Annotation] = []
    var eraserPath: [CGPoint] = []

    /// 系统把 ⌃+左键 当右键事件送来时的按下起点（按住 ⌃ 拖动 = 从中心建选区）
    var controlDragAnchor: CGPoint?
    /// ⌃ 拖动是否已转入左键拖框流程（越过单击容差才算拖）
    var controlDragStarted = false

    /// 正在调整选区（拖框 / 移动 / 拉伸）：只有这时才显示十字线 / 放大镜取色 / 尺寸角标这些「测量态」装饰。
    var isAdjustingSelection: Bool {
        switch mode {
        case .creating, .moving, .resizing: return true
        default: return false
        }
    }
}
