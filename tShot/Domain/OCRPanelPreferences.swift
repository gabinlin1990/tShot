import CoreGraphics
import Foundation

/// OCR 结果面板的增强开关（纯数据，可单测）。
/// 默认值：智能合段 = 开；标点模式 = 不转换；窗口置顶 / 拷贝后关闭 / 连续识别 / 固定区域 = 关。
struct OCRPanelPreferences: Equatable, Sendable {
    /// 智能合段（默认开）：把被排版折断的行合成段落；关掉显示原始逐行
    var mergeParagraphs: Bool = true
    /// 标点快捷替换模式（默认不转换）：english = 中文全角 → 英文半角 + 空格；chinese = 英文半角 → 中文全角
    var punctuationMode: OCRPunctuationMode = .none
    /// 窗口置顶（默认关）：浮动层级 vs 现有行为
    var alwaysOnTop: Bool = false
    /// 拷贝后关闭（默认关）：复制后自动关面板（复制按钮文案变成「拷贝并关闭」）
    var closeAfterCopy: Bool = false
    /// 连续识别（默认关）：结果追加到同一份结果里；复制 / 关闭后回到选区继续选下一块；Esc 退出
    var continuousOCR: Bool = false
    /// 固定区域（默认关）：记住上次选区，按 OCR 快捷键直接重抓同一区域识别
    var fixedRegion: Bool = false

    static let `default` = OCRPanelPreferences()
}

/// 结果面板开关的持久化：版本化 JSON 快照（`VersionedSnapshotStore` 风格）。
/// - 缺失 / 损坏 / 版本不认 → 全部回退默认；
/// - 老快照缺某个字段 → 该字段回退默认，其余字段照读（向后兼容）。
enum OCRPanelPreferencesStore {
    static let persistenceKey = "tShot.ocr.panelPreferences.v1"
    static let currentSnapshotVersion = 1

    private struct Snapshot: Codable, VersionedSnapshot {
        static let currentVersion = OCRPanelPreferencesStore.currentSnapshotVersion
        var version: Int
        var mergeParagraphs: Bool?
        var punctuationMode: String?
        var alwaysOnTop: Bool?
        var closeAfterCopy: Bool?
        var continuousOCR: Bool?
        var fixedRegion: Bool?
    }

    /// 快照内容 → 开关（缺失字段回退各自默认）
    static func preferences(from snapshot: SnapshotValues) -> OCRPanelPreferences {
        var prefs = OCRPanelPreferences.default
        if let value = snapshot.mergeParagraphs { prefs.mergeParagraphs = value }
        if let raw = snapshot.punctuationMode, let mode = OCRPunctuationMode(rawValue: raw) {
            prefs.punctuationMode = mode
        }
        if let value = snapshot.alwaysOnTop { prefs.alwaysOnTop = value }
        if let value = snapshot.closeAfterCopy { prefs.closeAfterCopy = value }
        if let value = snapshot.continuousOCR { prefs.continuousOCR = value }
        if let value = snapshot.fixedRegion { prefs.fixedRegion = value }
        return prefs
    }

    /// 快照字段的纯数据视图（单测用，不暴露私有 Snapshot 类型）
    struct SnapshotValues: Equatable {
        var mergeParagraphs: Bool?
        var punctuationMode: String?
        var alwaysOnTop: Bool?
        var closeAfterCopy: Bool?
        var continuousOCR: Bool?
        var fixedRegion: Bool?

        init(mergeParagraphs: Bool? = nil, punctuationMode: String? = nil, alwaysOnTop: Bool? = nil,
             closeAfterCopy: Bool? = nil, continuousOCR: Bool? = nil, fixedRegion: Bool? = nil) {
            self.mergeParagraphs = mergeParagraphs
            self.punctuationMode = punctuationMode
            self.alwaysOnTop = alwaysOnTop
            self.closeAfterCopy = closeAfterCopy
            self.continuousOCR = continuousOCR
            self.fixedRegion = fixedRegion
        }
    }

    /// 读开关：缺失 / 损坏 / 版本不认 → 默认
    static func load(defaults: UserDefaults = .standard) -> OCRPanelPreferences {
        guard let snapshot = VersionedSnapshotStore.load(Snapshot.self, from: defaults, key: persistenceKey) else {
            return OCRPanelPreferences.default
        }
        return preferences(from: SnapshotValues(mergeParagraphs: snapshot.mergeParagraphs,
                                                punctuationMode: snapshot.punctuationMode,
                                                alwaysOnTop: snapshot.alwaysOnTop,
                                                closeAfterCopy: snapshot.closeAfterCopy,
                                                continuousOCR: snapshot.continuousOCR,
                                                fixedRegion: snapshot.fixedRegion))
    }

    /// 存开关（整份写）
    static func save(_ preferences: OCRPanelPreferences, defaults: UserDefaults = .standard) {
        VersionedSnapshotStore.save(Snapshot(version: currentSnapshotVersion,
                                             mergeParagraphs: preferences.mergeParagraphs,
                                             punctuationMode: preferences.punctuationMode.rawValue,
                                             alwaysOnTop: preferences.alwaysOnTop,
                                             closeAfterCopy: preferences.closeAfterCopy,
                                             continuousOCR: preferences.continuousOCR,
                                             fixedRegion: preferences.fixedRegion),
                                    to: defaults, key: persistenceKey)
    }

    /// 清掉持久化（回默认）
    static func clearPersistence(defaults: UserDefaults = .standard) {
        VersionedSnapshotStore.clear(in: defaults, key: persistenceKey)
    }

    /// 解析快照 Data（纯逻辑，单测直接喂坏数据）
    static func preferences(fromSnapshot data: Data?) -> OCRPanelPreferences {
        guard let snapshot = VersionedSnapshotStore.decode(Snapshot.self, from: data) else {
            return OCRPanelPreferences.default
        }
        return preferences(from: SnapshotValues(mergeParagraphs: snapshot.mergeParagraphs,
                                                punctuationMode: snapshot.punctuationMode,
                                                alwaysOnTop: snapshot.alwaysOnTop,
                                                closeAfterCopy: snapshot.closeAfterCopy,
                                                continuousOCR: snapshot.continuousOCR,
                                                fixedRegion: snapshot.fixedRegion))
    }

    /// 编码快照 Data（单测喂进 `preferences(fromSnapshot:)`）
    static func snapshotData(_ preferences: OCRPanelPreferences) -> Data? {
        VersionedSnapshotStore.encode(Snapshot(version: currentSnapshotVersion,
                                               mergeParagraphs: preferences.mergeParagraphs,
                                               punctuationMode: preferences.punctuationMode.rawValue,
                                               alwaysOnTop: preferences.alwaysOnTop,
                                               closeAfterCopy: preferences.closeAfterCopy,
                                               continuousOCR: preferences.continuousOCR,
                                               fixedRegion: preferences.fixedRegion))
    }
}

/// 结果面板窗口层级策略（纯数值，不依赖 AppKit）：
/// - 关（默认，保持现有行为）：比截图遮罩（screenSaver = 1000）高一档 = 1001，不会被遮罩盖住；
/// - 开（窗口置顶）：NSWindow.Level.floating = 3，保持浮动在普通窗口之上。
enum OCRPanelWindowPolicy {
    /// 现有行为：截图遮罩（screenSaver = 1000）之上再抬一档
    static let aboveMaskLevelRaw = 1001
    /// 窗口置顶：NSWindow.Level.floating
    static let floatingLevelRaw = 3

    static func levelRaw(alwaysOnTop: Bool) -> Int {
        alwaysOnTop ? floatingLevelRaw : aboveMaskLevelRaw
    }
}

/// 上一次 OCR 的固定区域（屏幕坐标 / 点；带所在屏 displayID）
struct OCRFixedRegion: Equatable, Codable, Sendable {
    var displayID: UInt32
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(displayID: UInt32, rect: CGRect) {
        self.displayID = displayID
        self.x = Double(rect.origin.x)
        self.y = Double(rect.origin.y)
        self.width = Double(rect.size.width)
        self.height = Double(rect.size.height)
    }

    var rect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

/// 屏幕几何（纯数据，固定区域有效性判定用）
struct OCRScreenGeometry: Equatable, Sendable {
    var displayID: UInt32
    var frame: CGRect
}

/// 固定区域有效性判定结果
enum OCRFixedRegionValidity: Equatable, Sendable {
    case valid
    case noRegion
    case displayDisconnected
    case outOfScreen
    case tooSmall
}

/// 固定区域有效期策略（纯逻辑）：屏还在不在、区域还在不在屏内、尺寸够不够
enum OCRFixedRegionPolicy {
    /// 选区最小边（点）：小于这个尺寸不当作有效固定区域
    static let minimumSide: CGFloat = 8
    /// 屏幕边界容差（点）：坐标系换算误差
    static let tolerance: CGFloat = 1

    static func validate(_ region: OCRFixedRegion?, screens: [OCRScreenGeometry]) -> OCRFixedRegionValidity {
        guard let region else { return .noRegion }
        let rect = region.rect
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.height.isFinite else { return .outOfScreen }
        guard screen(matching: region, screens: screens) != nil else { return .displayDisconnected }
        guard rect.size.width >= minimumSide, rect.size.height >= minimumSide else { return .tooSmall }
        let screenFrame = screen(matching: region, screens: screens)!.frame
        let allowed = screenFrame.insetBy(dx: -tolerance, dy: -tolerance)
        guard allowed.contains(rect) else { return .outOfScreen }
        return .valid
    }

    static func screen(matching region: OCRFixedRegion, screens: [OCRScreenGeometry]) -> OCRScreenGeometry? {
        screens.first { $0.displayID == region.displayID }
    }
}

/// 固定区域持久化（独立版本化快照，与开关分开存）
enum OCRFixedRegionStore {
    static let persistenceKey = "tShot.ocr.fixedRegion.v1"
    static let currentSnapshotVersion = 1

    private struct Snapshot: Codable, VersionedSnapshot {
        static let currentVersion = OCRFixedRegionStore.currentSnapshotVersion
        var version: Int
        var displayID: UInt32
        var x: Double
        var y: Double
        var width: Double
        var height: Double
    }

    static func load(defaults: UserDefaults = .standard) -> OCRFixedRegion? {
        guard let snapshot = VersionedSnapshotStore.load(Snapshot.self, from: defaults, key: persistenceKey) else {
            return nil
        }
        return region(from: snapshot)
    }

    static func save(_ region: OCRFixedRegion, defaults: UserDefaults = .standard) {
        VersionedSnapshotStore.save(Snapshot(version: currentSnapshotVersion,
                                             displayID: region.displayID,
                                             x: region.x, y: region.y,
                                             width: region.width, height: region.height),
                                    to: defaults, key: persistenceKey)
    }

    static func clearPersistence(defaults: UserDefaults = .standard) {
        VersionedSnapshotStore.clear(in: defaults, key: persistenceKey)
    }

    static func region(fromSnapshot data: Data?) -> OCRFixedRegion? {
        guard let snapshot = VersionedSnapshotStore.decode(Snapshot.self, from: data) else { return nil }
        return region(from: snapshot)
    }

    static func snapshotData(_ region: OCRFixedRegion) -> Data? {
        VersionedSnapshotStore.encode(Snapshot(version: currentSnapshotVersion,
                                               displayID: region.displayID,
                                               x: region.x, y: region.y,
                                               width: region.width, height: region.height))
    }

    private static func region(from snapshot: Snapshot) -> OCRFixedRegion? {
        let region = OCRFixedRegion(displayID: snapshot.displayID,
                                    rect: CGRect(x: snapshot.x, y: snapshot.y,
                                                 width: snapshot.width, height: snapshot.height))
        // 非有限值（NaN / inf）当损坏
        guard region.x.isFinite, region.y.isFinite, region.width.isFinite, region.height.isFinite else {
            return nil
        }
        return region
    }
}

/// 结果面板「确认当前结果」（复制 / 关闭按钮）之后的去向
enum OCRPanelContinuation: Equatable, Sendable {
    /// 关闭面板并退出（连续识别关）
    case exit
    /// 回到选区继续框选下一块
    case continueSelection
    /// 对固定区域重新抓屏 + OCR
    case recaptureFixedRegion
    /// 连续识别开着但固定区域已失效 → 提示重选
    case fixedRegionLost
}

/// 面板确认 / Esc 后的去向策略（纯逻辑，可单测）
enum OCRPanelFlowPolicy {
    /// 复制或点「关闭」后：
    /// - 连续识别关 → `.exit`（是否「拷贝后关闭」由面板自己判断，不关就不关）
    /// - 连续识别开 + 固定区域关 → `.continueSelection`
    /// - 连续识别开 + 固定区域开 + 区域有效 → `.recaptureFixedRegion`
    /// - 连续识别开 + 固定区域开 + 区域无效 → `.fixedRegionLost`（提示重选）
    static func afterConfirm(preferences: OCRPanelPreferences, fixedRegionValid: Bool) -> OCRPanelContinuation {
        guard preferences.continuousOCR else { return .exit }
        guard preferences.fixedRegion else { return .continueSelection }
        return fixedRegionValid ? .recaptureFixedRegion : .fixedRegionLost
    }

    /// Esc：结束连续识别、关闭面板退出
    static func afterEscape() -> OCRPanelContinuation { .exit }
}
