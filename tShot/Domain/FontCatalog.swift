import Cocoa

/// 字体条目：内部家族名（存进标注 / 水印 / 偏好） + 按系统语言本地化的显示名。
struct FontCatalogEntry: Equatable {
    let family: String
    let display: String
}

/// 字体列表的「按需 + 精简」入口。
///
/// `NSFontManager.shared.availableFontFamilies` 会把系统里全部 300+ 字体的描述一次性拉进进程
/// （本机实测：枚举本身 +10MB，再逐个取本地化名 +3MB，塞进下拉 / 菜单每项再 +2MB），之后常驻。
/// 所以字体选择 UI 默认只列常用字体（约 20 个家族，实测 ≈1MB），完整列表放进「更多字体…」子菜单，
/// 只有用户真的展开时才枚举。
enum FontCatalog {
    /// 常用字体家族（中文 + 拉丁常用；不存在的家族在构建列表时按系统实际可用性过滤）
    static let commonFamilies: [String] = [
        "PingFang SC", "Hiragino Sans GB", "Songti SC", "Heiti SC", "STHeiti", "Kaiti SC", "Yuanti SC",
        "PingFang TC", "Songti TC", "Heiti TC",
        "Helvetica Neue", "Helvetica", "Arial", "Avenir Next", "Menlo",
        "Georgia", "Times New Roman", "Courier New", "Verdana", "Tahoma", "Trebuchet MS"
    ]

    /// 按「常用在前、当前项补齐」的顺序组家族名（纯逻辑，可单测）：
    /// `current` 不在常用列表且系统有 → 放在最前面（当前项一定可见、可勾选）。
    static func orderedCommonFamilies(including current: String?,
                                      available: (String) -> Bool) -> [String] {
        var families: [String] = []
        if let current, !current.isEmpty, !commonFamilies.contains(current), available(current) {
            families.append(current)
        }
        for family in commonFamilies where !families.contains(family) && available(family) {
            families.append(family)
        }
        return families
    }

    /// 单个家族是否已安装（只查一个家族，不会触发全量字体枚举）
    static func isAvailable(_ family: String) -> Bool {
        !family.isEmpty && NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: 12) != nil
    }

    /// 常用字体条目（带本地化显示名）；`current` 不在常用列表里且系统有 → 补在最前面
    static func commonEntries(including current: String? = nil) -> [FontCatalogEntry] {
        orderedCommonFamilies(including: current, available: isAvailable).map { family in
            FontCatalogEntry(family: family, display: TextBoxRenderer.localizedFamilyName(family))
        }
    }

    /// 完整字体条目（按本地化显示名排序）—— **只有用户展开「更多字体…」时才调用**
    static func fullEntries(excluding shown: Set<String> = []) -> [FontCatalogEntry] {
        NSFontManager.shared.availableFontFamilies
            .filter { !shown.contains($0) }
            .map { FontCatalogEntry(family: $0, display: TextBoxRenderer.localizedFamilyName($0)) }
            .sorted { $0.display.localizedCaseInsensitiveCompare($1.display) == .orderedAscending }
    }

    /// 往菜单里填「常用字体 + 更多字体…子菜单」的公共实现（选区工具栏字体菜单 / 水印面板字体下拉共用）：
    /// 常用项给 currentFamily 打勾；完整字体子菜单第一次展开时才枚举（见 `FontCatalogSubmenuDelegate`）。
    static func populateMenu(_ menu: NSMenu,
                             currentFamily: String,
                             target: AnyObject?,
                             action: Selector) {
        menu.autoenablesItems = false
        menu.removeAllItems()
        let entries = commonEntries(including: currentFamily)
        for entry in entries {
            let item = NSMenuItem(title: entry.display, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = entry.family
            item.state = (entry.family == currentFamily) ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let moreItem = NSMenuItem(title: L10n.t("更多字体…", "More Fonts…"), action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        let builder = FontCatalogSubmenuDelegate(excludedFamilies: Set(entries.map(\.family)),
                                                 currentFamily: currentFamily,
                                                 target: target,
                                                 action: action)
        submenu.delegate = builder
        moreItem.submenu = submenu
        // NSMenu.delegate 是弱引用：用 representedObject 把填充器挂在菜单项上保活
        moreItem.representedObject = builder
        menu.addItem(moreItem)
    }
}

/// 「更多字体…」子菜单的按需填充器：子菜单第一次展开时（`menuNeedsUpdate`）才枚举完整字体列表。
/// 实例由菜单项的 `representedObject` 持有（`NSMenu.delegate` 是弱引用，靠它保活）。
final class FontCatalogSubmenuDelegate: NSObject, NSMenuDelegate {
    private let excludedFamilies: Set<String>
    private let currentFamily: String
    private weak var target: AnyObject?
    private let action: Selector
    private var populated = false

    init(excludedFamilies: Set<String>, currentFamily: String, target: AnyObject?, action: Selector) {
        self.excludedFamilies = excludedFamilies
        self.currentFamily = currentFamily
        self.target = target
        self.action = action
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard !populated else { return }
        populated = true
        let entries = FontCatalog.fullEntries(excluding: excludedFamilies)
        menu.autoenablesItems = false
        menu.removeAllItems()
        for entry in entries {
            let item = NSMenuItem(title: entry.display, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = entry.family
            item.state = (entry.family == currentFamily) ? .on : .off
            menu.addItem(item)
        }
        if entries.isEmpty {
            let empty = NSMenuItem(title: "—", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
    }
}
