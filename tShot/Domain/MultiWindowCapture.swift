import CoreGraphics

/// 多窗口截图（iShot 式）的纯数据模型（不依赖 AppKit / 窗口，可单测）。
///
/// 语义与 iShot 对齐：
/// - 按住 Shift 点选多个窗口；也可以点桌面空白处把桌面壁纸当底板（`includesDesktop`）；
/// - 只保留选中的窗口（按桌面上的原位置、原前后顺序摆放），其它地方空白（透明）；
/// - 没选桌面时画布 = 所选窗口可见 frame 的并集；选了桌面时画布 = 整块屏。
///
/// 坐标统一用全局 Cocoa 屏幕坐标（左下原点、点），和 `SelectionView` 遮罩视图之间由控制器 /
/// 视图按各自窗口换算。
struct MultiWindowTarget: Equatable {
    /// `CGWindowList` / `SCWindow` 的窗口号
    let windowID: CGWindowID
    /// 完整窗口 frame（全局 Cocoa 点）：ScreenCaptureKit 按它抓完整窗口内容
    let fullFrame: CGRect
    /// 与所在屏相交后的可见 frame（全局 Cocoa 点）：遮罩选区 / 画布 / 摆放位置只用可见部分
    let frame: CGRect
}

/// 一次多窗口选择：选中窗口（前 → 后顺序）+ 是否选了桌面壁纸底板 + 所属屏。
struct MultiWindowSelection: Equatable {
    /// 选中窗口，按 `CGWindowList` **前 → 后**顺序（前面的窗口在画布上层）
    var windows: [MultiWindowTarget] = []
    /// 点了桌面空白处：壁纸当底板（画布 = 整块屏）
    var includesDesktop: Bool = false
    /// 所属屏的全局 frame（Cocoa 点）
    let screenFrame: CGRect

    init(screenFrame: CGRect, windows: [MultiWindowTarget] = [], includesDesktop: Bool = false) {
        self.screenFrame = screenFrame
        self.windows = windows
        self.includesDesktop = includesDesktop
    }

    var isEmpty: Bool { windows.isEmpty && !includesDesktop }

    /// 选区 / 画布矩形（全局 Cocoa 点）：
    /// - 选了桌面 → 整块屏；
    /// - 否则 → 所选窗口可见 frame 的并集（空选择 → nil）。
    var canvasRect: CGRect? {
        guard !isEmpty else { return nil }
        if includesDesktop { return screenFrame }
        var union = CGRect.null
        for window in windows {
            union = union.union(window.frame)
        }
        return union.isNull || union.isEmpty ? nil : union
    }

    /// 点选命中：按前 → 后顺序取第一个包含该点的窗口。
    static func topmostTarget(at point: CGPoint, in candidates: [MultiWindowTarget]) -> MultiWindowTarget? {
        candidates.first { $0.frame.contains(point) }
    }

    /// 切换一个窗口的选中状态；保持候选列表（前 → 后）的顺序。
    mutating func toggle(windowID: CGWindowID, candidates: [MultiWindowTarget]) {
        if windows.contains(where: { $0.windowID == windowID }) {
            windows.removeAll { $0.windowID == windowID }
            return
        }
        guard let target = candidates.first(where: { $0.windowID == windowID }) else { return }
        let wanted = Set(windows.map(\.windowID)).union([target.windowID])
        // 按候选顺序重建，新选中的窗口自然落到它该在的层级位置
        windows = candidates.filter { wanted.contains($0.windowID) }
    }

    /// 切换「桌面壁纸当底板」。
    mutating func toggleDesktop() {
        includesDesktop.toggle()
    }
}

/// 多窗口截图的出图方式（触发多窗口选区时顶部按钮切换，默认「独立截图」）：
/// - `independent`：每个选中窗口独立抓完整内容，按桌面原位置 / 原前后层级拼（未选中遮挡窗口被去掉；空缺透明或壁纸底板）；
/// - `masked`：按遮罩上实际看到的画面出图——只取选中窗口矩形内的冻结屏像素（其余透明；选了桌面底板 = 整屏所见）。
enum MultiWindowOutputMode: Equatable {
    case independent
    case masked

    var title: String {
        switch self {
        case .independent: return L10n.t("独立截图", "Independent")
        case .masked: return L10n.t("按实际遮罩出图", "As shown on mask")
        }
    }
}

/// 多窗口出图方式选择条（纯布局，可单测）：屏幕顶部居中的两段按钮 [独立截图] [按实际遮罩出图]。
struct MultiWindowModeControlLayout: Equatable {
    struct Button: Equatable {
        let mode: MultiWindowOutputMode
        let rect: CGRect
    }

    static let buttonWidth: CGFloat = 112
    static let buttonHeight: CGFloat = 24
    static let padding: CGFloat = 4
    static let gap: CGFloat = 2
    static let topMargin: CGFloat = 44
    static let sideMargin: CGFloat = 8

    let frame: CGRect
    let buttons: [Button]

    static func make(in bounds: CGRect) -> MultiWindowModeControlLayout {
        let width = padding * 2 + buttonWidth * 2 + gap
        let height = padding * 2 + buttonHeight
        let minX = bounds.minX + sideMargin
        let maxX = max(bounds.maxX - sideMargin - width, minX)
        let x = min(max(bounds.midX - width / 2, minX), maxX)
        let y = max(bounds.minY + sideMargin, bounds.maxY - topMargin - height)
        let frame = CGRect(x: x, y: y, width: width, height: height)
        let independent = CGRect(x: frame.minX + padding, y: frame.minY + padding,
                                 width: buttonWidth, height: buttonHeight)
        let masked = CGRect(x: independent.maxX + gap, y: independent.minY,
                            width: buttonWidth, height: buttonHeight)
        return MultiWindowModeControlLayout(frame: frame, buttons: [
            Button(mode: .independent, rect: independent),
            Button(mode: .masked, rect: masked)
        ])
    }

    /// 点击命中的模式（两段按钮之外 → nil）
    func hitTest(_ point: CGPoint) -> MultiWindowOutputMode? {
        buttons.first { $0.rect.contains(point) }?.mode
    }
}
