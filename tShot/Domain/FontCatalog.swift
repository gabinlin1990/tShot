import Cocoa
import CoreText

/// 字体条目：内部家族名（存进标注 / 水印 / 偏好） + 按系统语言本地化的显示名。
struct FontCatalogEntry: Equatable, Codable {
    let family: String
    let display: String
}

/// 字体列表的「按需 + 精简」入口。
///
/// `NSFontManager.shared.availableFontFamilies` 会把系统里全部 300+ 字体的描述一次性拉进进程
/// （本机实测：枚举本身 +10MB，再逐个取本地化名 +3MB，塞进下拉 / 菜单每项再 +2MB），之后常驻。
/// 所以字体选择 UI 默认只列常用字体（约 20 个家族，实测 ≈1MB），完整列表放进「更多字体…」子菜单，
/// 只有用户真的展开时才枚举。
///
/// 完整列表的耗时（本机 307 个家族）：首次冷枚举 `availableFontFamilies` ~150–240ms +
/// 逐项 `localizedName(forFamily:)` ~180ms。现在：
/// - 枚举结果按系统字体环境指纹（系统版本 + 语言 + 字体目录 mtime）缓存到磁盘
///   （`FontCatalogCache`），命中时读盘 + 解码 ~1ms，展开「更多字体…」≈2–3ms；
/// - 冷路径改用 CoreText 批量取家族列表 + 并发取本地化名（结果与旧路径逐项一致），
///   并把指纹/名称清洗逻辑收在 `FontCatalogCache`（可单测）；
/// - 打开字体下拉时后台预热（`prewarmFullList`），用户移到「更多字体…」时通常已经就绪；
///   预热只花 CPU，不提前把字体描述拉进进程 —— 直到真的打开字体菜单才发生。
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
        allEntries().filter { !shown.contains($0.family) }
    }

    // MARK: - 完整列表缓存（磁盘 + 进程内）

    /// 缓存文件位置（默认 Application Support/tShot/font-cache.json；测试可换成临时文件）
    static var cacheFileURL: URL = FontCatalogCache.defaultFileURL

    /// 进程内完整列表缓存状态（`NSCondition` 保护：主线程展开菜单与后台预热可能同时进来）
    private static let fullListCondition = NSCondition()
    private static var fullListEntries: [FontCatalogEntry]?
    private static var fullListFingerprint: String?
    private static var fullListEnumerating = false

    /// 已缓存（进程内或磁盘且指纹有效）的完整列表；没有 → nil，不阻塞枚举
    static func cachedAllEntries() -> [FontCatalogEntry]? {
        let fingerprint = FontCatalogCache.currentFingerprint()
        fullListCondition.lock()
        if let entries = fullListEntries, fullListFingerprint == fingerprint {
            fullListCondition.unlock()
            return entries
        }
        fullListCondition.unlock()
        guard let disk = FontCatalogCache.load(from: cacheFileURL, fingerprint: fingerprint) else {
            return nil
        }
        fullListCondition.lock()
        // 别的线程可能刚写进来；只在缺失或指纹不同时采用磁盘值
        if fullListEntries == nil || fullListFingerprint != fingerprint {
            fullListEntries = disk
            fullListFingerprint = fingerprint
        }
        fullListCondition.unlock()
        return disk
    }

    /// 完整列表（已按显示名排序）：缓存命中直接返回；未命中则枚举一次并落盘。
    /// 若后台预热正在枚举同一份列表 → 等它完成（避免重复枚举）。
    static func allEntries() -> [FontCatalogEntry] {
        var attempts = 0
        while attempts < 3 {
            attempts += 1
            if let cached = cachedAllEntries() { return cached }
            fullListCondition.lock()
            if fullListEnumerating {
                while fullListEnumerating { fullListCondition.wait() }
                fullListCondition.unlock()
                // 预热完成后重查（指纹若在期间变了会再走一轮枚举）
                continue
            }
            fullListEnumerating = true
            fullListCondition.unlock()
            let fingerprint = FontCatalogCache.currentFingerprint()
            let entries = enumerateFullEntries()
            FontCatalogCache.save(entries: entries, fingerprint: fingerprint, to: cacheFileURL)
            fullListCondition.lock()
            fullListEntries = entries
            fullListFingerprint = fingerprint
            fullListEnumerating = false
            fullListCondition.broadcast()
            fullListCondition.unlock()
            return entries
        }
        // 理论到不了的三次指纹都变；兜底同步枚举一次不落盘
        return enumerateFullEntries()
    }

    /// 后台预热完整列表：打开字体下拉时调用（面板打开 / 启动时不预热，用户真的在挑字体才付这份 CPU）。
    /// 已有缓存或正在枚举时立即返回。
    static func prewarmFullList() {
        if cachedAllEntries() != nil { return }
        fullListCondition.lock()
        if fullListEnumerating {
            fullListCondition.unlock()
            return
        }
        fullListEnumerating = true
        fullListCondition.unlock()
        DispatchQueue.global(qos: .utility).async {
            let fingerprint = FontCatalogCache.currentFingerprint()
            let entries = enumerateFullEntries()
            FontCatalogCache.save(entries: entries, fingerprint: fingerprint, to: cacheFileURL)
            fullListCondition.lock()
            fullListEntries = entries
            fullListFingerprint = fingerprint
            fullListEnumerating = false
            fullListCondition.broadcast()
            fullListCondition.unlock()
        }
    }

    /// 冷路径枚举：CoreText 列表（~20ms）+ 并发取本地化名（~40–95ms）+ 按显示名排序。
    /// 取本地化名用 `CTFontDescriptorCopyLocalizedAttribute`（与 `NSFontManager.localizedName` 逐项一致，
    /// 实测 307 家族逐语言对比 diff=0），可在后台线程安全调用；不逐个走 NSFontManager。
    static func enumerateFullEntries() -> [FontCatalogEntry] {
        let families = (CTFontManagerCopyAvailableFontFamilyNames() as? [String]) ?? []
        var localized = [String](repeating: "", count: families.count)
        let mergeLock = NSLock()
        DispatchQueue.concurrentPerform(iterations: families.count) { index in
            let descriptor = CTFontDescriptorCreateWithAttributes(
                [kCTFontFamilyNameAttribute: families[index]] as CFDictionary)
            let name = CTFontDescriptorCopyLocalizedAttribute(
                descriptor, kCTFontFamilyNameAttribute, nil) as? String ?? ""
            mergeLock.lock()
            localized[index] = name
            mergeLock.unlock()
        }
        return zip(families, localized).map { family, localizedName in
            FontCatalogEntry(family: family,
                             display: FontCatalogCache.displayName(localized: localizedName, family: family))
        }.sorted { $0.display.localizedCaseInsensitiveCompare($1.display) == .orderedAscending }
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
