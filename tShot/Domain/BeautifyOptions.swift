import CoreGraphics
import Foundation

/// 美化导出的背景风格：渐变蓝紫 / 渐变暖橙 / 纯深色。
/// 具体色标 / 绘制见 `ScreenshotBeautifier`（纯函数，可离屏单测）。
enum BeautifyBackgroundStyle: String, CaseIterable, Codable {
    case gradientBluePurple
    case gradientWarmOrange
    case solidDark

    /// 设置窗口下拉里的名字
    var displayName: String {
        switch self {
        case .gradientBluePurple: return L10n.t("渐变蓝紫", "Blue-Purple Gradient")
        case .gradientWarmOrange: return L10n.t("渐变暖橙", "Warm Orange Gradient")
        case .solidDark: return L10n.t("纯深色", "Solid Dark")
        }
    }
}

/// 美化导出选项：开关（默认关闭，关闭时输出与旧版逐字节一致）+ 背景风格。
/// 存 UserDefaults（版本化 JSON 快照），设置窗口「截图 → 美化导出」分区可改。
struct BeautifyOptions: Equatable {
    /// 是否对复制 / 保存的截图应用美化（默认关）
    var enabled: Bool = false
    /// 背景风格（默认渐变蓝紫）
    var backgroundStyle: BeautifyBackgroundStyle = .gradientBluePurple

    static let `default` = BeautifyOptions()
}

/// 美化选项持久化：**版本化 JSON 快照**（带 version 字段），
/// 缺失 / 损坏 / 版本不识别 / 未知背景风格一律回退默认值（不崩、不污染其它配置）。
/// 纯 Foundation，可单测。
enum BeautifyOptionsStore {
    /// 默认 UserDefaults 键（带版本号，后续格式变更可换新键）
    static let defaultPersistenceKey = "tShot.beautifyOptions.v1"
    /// 当前快照格式版本
    static let currentSnapshotVersion = 1

    /// 快照内容（version = 1）
    private struct Snapshot: Codable {
        var version: Int
        var enabled: Bool
        var backgroundStyle: String
    }

    // MARK: - 读 / 写

    /// 读出美化选项；缺失 / 损坏 / 未知版本 / 未知风格 → 默认值（关闭）
    static func load(defaults: UserDefaults = .standard,
                     key: String = BeautifyOptionsStore.defaultPersistenceKey) -> BeautifyOptions {
        options(from: defaults.data(forKey: key))
    }

    /// 写入美化选项（版本化 JSON）；失败静默（持久化不该影响截图）
    static func save(_ options: BeautifyOptions,
                     defaults: UserDefaults = .standard,
                     key: String = BeautifyOptionsStore.defaultPersistenceKey) {
        guard let data = snapshotData(options) else { return }
        defaults.set(data, forKey: key)
    }

    /// 清除持久化（回到默认：关闭）
    static func clearPersistence(defaults: UserDefaults = .standard,
                                 key: String = BeautifyOptionsStore.defaultPersistenceKey) {
        defaults.removeObject(forKey: key)
    }

    // MARK: - 纯编解码（可单测）

    static func snapshotData(_ options: BeautifyOptions) -> Data? {
        let snapshot = Snapshot(
            version: currentSnapshotVersion,
            enabled: options.enabled,
            backgroundStyle: options.backgroundStyle.rawValue
        )
        return try? JSONEncoder().encode(snapshot)
    }

    /// 从快照 Data 还原选项：非 JSON / 版本不对 / 背景风格未知 → 整体回退默认
    static func options(from data: Data?) -> BeautifyOptions {
        guard let data,
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              snapshot.version == currentSnapshotVersion,
              let style = BeautifyBackgroundStyle(rawValue: snapshot.backgroundStyle) else {
            return .default
        }
        var options = BeautifyOptions.default
        options.enabled = snapshot.enabled
        options.backgroundStyle = style
        return options
    }
}
