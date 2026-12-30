import CoreGraphics
import Foundation

/// 贴图来源：决定「保存至暂存库」入口是否出现
/// - `capture` / `shelf`：截图确认或暂存/历史里贴出来的，已经在暂存库里（不重复入库）
/// - `clipboard` / `file`：剪贴板、外部文件（以及从文件替换过内容的贴图）不在暂存库
enum PinOrigin: Equatable {
    case capture
    case clipboard
    case file
    case shelf

    /// 是否已经在截图暂存（历史）里
    var isInShelf: Bool {
        self == .capture || self == .shelf
    }
}

/// 贴图阴影开关的持久化（最后一张的状态，新贴图沿用；默认开）
enum PinShadowStore {
    static let defaultsKey = "tShot.pin.shadow"

    static func load(from defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: defaultsKey) != nil else { return true }
        return defaults.bool(forKey: defaultsKey)
    }

    static func save(_ on: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: defaultsKey)
    }

    static func clear(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }
}

/// 贴图 1px 细边框开关的持久化（最后一张的状态，新贴图沿用；默认关）
enum PinBorderStore {
    static let defaultsKey = "tShot.pin.border"

    static func load(from defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: defaultsKey) != nil else { return false }
        return defaults.bool(forKey: defaultsKey)
    }

    static func save(_ on: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: defaultsKey)
    }

    static func clear(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }
}

/// 贴图 1px 细边框是否绘制：独立开关，默认关；只看「显示边框」，与阴影无关
/// （旧行为是「取消阴影」时顺手补一圈细描边兜底，现改为互不牵连）。
enum PinBorder {
    static func isVisible(shadowOn: Bool, borderOn: Bool) -> Bool {
        _ = shadowOn
        return borderOn
    }
}

/// 贴图「选字模式」开关的持久化：首次默认关，记住上一次的选择（全局设置）
enum PinTextSelectionStore {
    static let defaultsKey = "tShot.pin.textSelection"

    static func load(from defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: defaultsKey) != nil else { return false }
        return defaults.bool(forKey: defaultsKey)
    }

    static func save(_ on: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: defaultsKey)
    }

    static func clear(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }
}

/// 「隐藏全部贴图 / 显示全部贴图」的全局状态机（主进程镜像与 helper 共用语义）：
/// 重复的同一状态不算变化（`apply` 返回 false → 不再发事件 / 不再回命令，避免来回回环）。
struct PinVisibilityState: Equatable {
    private(set) var isAllHidden = false

    /// 应用目标状态；返回是否真的发生了变化
    @discardableResult
    mutating func apply(hidden: Bool) -> Bool {
        guard hidden != isAllHidden else { return false }
        isAllHidden = hidden
        return true
    }

    /// 翻转（右键菜单 / 快捷键 ⌃H）；返回变化后的状态
    @discardableResult
    mutating func toggle() -> Bool {
        isAllHidden.toggle()
        return isAllHidden
    }

    /// 贴图全关 / helper 退出后回到「未隐藏」
    mutating func reset() {
        isAllHidden = false
    }
}

/// 菜单项的修饰键（Domain 不依赖 AppKit 的 NSEvent.ModifierFlags）
struct PinMenuModifiers: OptionSet, Equatable {
    let rawValue: UInt
    static let command = PinMenuModifiers(rawValue: 1 << 0)
    static let shift = PinMenuModifiers(rawValue: 1 << 1)
    static let control = PinMenuModifiers(rawValue: 1 << 2)
    static let option = PinMenuModifiers(rawValue: 1 << 3)
}

/// 右键菜单 / 状态栏菜单里的动作（UI 层映射到现有方法，测试可检查菜单项状态）
enum PinMenuAction: Equatable {
    case copy
    case recognizeText
    case saveAs
    case openFile
    case annotate
    /// 旋转 / 翻转（右键「旋转 / 翻转 ▸」子菜单 + 胶囊条旋转按钮的右键 / ⌥ 点击菜单共用）
    case rotateLeft
    case rotateRight
    case flipHorizontal
    case flipVertical
    case saveToShelf
    case toggleShadow
    /// 贴图 1px 细边框开关（独立于阴影；默认关）
    case toggleBorder
    /// 不透明度子菜单档位（0.2–1.0）
    case opacity(CGFloat)
    case clickThrough
    case close
    case closeAll
    case toggleHideAll
}

/// 一条菜单项的纯数据模型（title / 快捷键 / 勾选 / 可用 / 子菜单）
struct PinMenuItem: Equatable {
    enum Kind: Equatable {
        case action(PinMenuAction)
        case separator
        case submenu
    }

    var kind: Kind
    var title: String = ""
    var keyEquivalent: String = ""
    var modifiers: PinMenuModifiers = []
    /// nil = 不打勾；true = 当前启用 / 选中；false = 未选中
    var checked: Bool? = nil
    var isEnabled: Bool = true
    var submenu: [PinMenuItem] = []
    /// 批量破坏性动作（如「全部关闭」）：菜单项用危险色标出；普通「关闭」不算危险
    var isDestructive: Bool = false

    static let separator = PinMenuItem(kind: .separator)
}

/// 右键菜单的当前上下文
struct PinMenuContext: Equatable {
    var shadowOn: Bool
    /// 是否显示 1px 细边框（独立开关，默认关）
    var borderOn: Bool = false
    var isClickThrough: Bool
    var opacity: CGFloat
    var textSelectionOn: Bool
    var inShelf: Bool
    /// 菜单弹出时是否按着 Option（决定「从文件打开…」还是「从文件新建贴图…」）
    var optionHeld: Bool
    var isAllHidden: Bool
}

/// 贴图右键菜单 / 状态栏「贴图」子菜单的纯模型
enum PinMenuModel {
    /// 「隐藏全部贴图 / 显示全部贴图」的标题（右键子菜单 + 状态栏菜单共用）
    static func hideAllTitle(isAllHidden: Bool) -> String {
        isAllHidden ? L10n.t("显示全部贴图", "Show All Pinned Images")
                    : L10n.t("隐藏全部贴图", "Hide All Pinned Images")
    }

    /// 右键菜单的标题：「取消阴影（H）」→「恢复阴影（H）」（滑块勾选当前是否有阴影）
    static func shadowTitle(shadowOn: Bool) -> String {
        shadowOn ? L10n.t("取消阴影（H）", "Hide Shadow (H)")
                 : L10n.t("恢复阴影（H）", "Show Shadow (H)")
    }

    /// 右键菜单的标题：「显示边框」→「隐藏边框」（滑块勾选当前是否画边框）
    static func borderTitle(borderOn: Bool) -> String {
        borderOn ? L10n.t("隐藏边框", "Hide Border")
                : L10n.t("显示边框", "Show Border")
    }

    /// 从文件打开项标题：按住 Option → 作为新钉图打开
    static func openFileTitle(optionHeld: Bool) -> String {
        optionHeld ? L10n.t("从文件新建贴图…", "New Pin from File…")
                   : L10n.t("从文件打开…", "Open from File…")
    }

    /// 「旋转 / 翻转 ▸」子菜单项（右键菜单 + 胶囊条旋转按钮的右键 / ⌥ 点击小菜单共用）
    static func rotateFlipMenuItems() -> [PinMenuItem] {
        [
            PinMenuItem(kind: .action(.rotateLeft), title: L10n.t("向左旋转 90°", "Rotate Left 90°")),
            PinMenuItem(kind: .action(.rotateRight), title: L10n.t("向右旋转 90°", "Rotate Right 90°")),
            PinMenuItem(kind: .action(.flipHorizontal), title: L10n.t("水平翻转", "Flip Horizontally")),
            PinMenuItem(kind: .action(.flipVertical), title: L10n.t("垂直翻转", "Flip Vertically"))
        ]
    }

    /// 贴图窗口的右键菜单（只放低频动作；缩放滑条 / 预设 / 旋转 / 选字 / 关闭在悬浮胶囊条上）
    static func rightClickMenu(context c: PinMenuContext) -> [PinMenuItem] {
        var items: [PinMenuItem] = []

        items.append(PinMenuItem(kind: .action(.copy), title: L10n.t("复制", "Copy"),
                                 keyEquivalent: "c", modifiers: .command))

        items.append(PinMenuItem(kind: .action(.recognizeText),
                                 title: L10n.t("识别文字", "Recognize Text")))

        items.append(PinMenuItem(kind: .action(.saveAs), title: L10n.t("另存为…", "Save As…"),
                                 keyEquivalent: "s", modifiers: .command))

        items.append(PinMenuItem(kind: .action(.openFile), title: openFileTitle(optionHeld: c.optionHeld)))

        items.append(PinMenuItem(kind: .action(.annotate), title: L10n.t("标注（空格）", "Annotate (Space)")))

        items.append(PinMenuItem(kind: .submenu, title: L10n.t("旋转 / 翻转", "Rotate / Flip"),
                                 submenu: rotateFlipMenuItems()))

        if !c.inShelf {
            items.append(PinMenuItem(kind: .action(.saveToShelf),
                                     title: L10n.t("保存至暂存库", "Save to Shelf")))
        }

        items.append(.separator)

        items.append(PinMenuItem(kind: .action(.toggleShadow), title: shadowTitle(shadowOn: c.shadowOn),
                                 checked: c.shadowOn))

        items.append(PinMenuItem(kind: .action(.toggleBorder), title: borderTitle(borderOn: c.borderOn),
                                 checked: c.borderOn))

        var opacityItems: [PinMenuItem] = []
        for preset in PinOpacity.presets {
            opacityItems.append(PinMenuItem(kind: .action(.opacity(preset)),
                                            title: PinOpacity.title(for: preset),
                                            checked: PinOpacity.matches(c.opacity, preset: preset)))
        }
        items.append(PinMenuItem(kind: .submenu,
                                 title: L10n.t("不透明度（[ / ] 微调）", "Opacity ([ / ] to adjust)"),
                                 submenu: opacityItems))

        items.append(PinMenuItem(kind: .action(.clickThrough),
                                 title: L10n.t("鼠标穿透（点不到）", "Click-through (unclickable)"),
                                 checked: c.isClickThrough))

        items.append(.separator)

        items.append(PinMenuItem(kind: .action(.close), title: L10n.t("关闭（⌘W）", "Close (⌘W)")))

        let allSubmenu: [PinMenuItem] = [
            PinMenuItem(kind: .action(.closeAll), title: L10n.t("全部关闭（⇧⌘W）", "Close All (⇧⌘W)"),
                        isDestructive: true),
            PinMenuItem(kind: .action(.toggleHideAll),
                        title: c.isAllHidden
                            ? L10n.t("显示全部贴图（⌃H）", "Show All Pinned Images (⌃H)")
                            : L10n.t("隐藏全部贴图（⌃H）", "Hide All Pinned Images (⌃H)"))
        ]
        items.append(PinMenuItem(kind: .submenu, title: L10n.t("全部贴图", "All Pinned Images"),
                                 submenu: allSubmenu))
        return items
    }
}
