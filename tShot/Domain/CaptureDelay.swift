import Foundation

/// 截图延时设置（纯逻辑）：关闭 / 3 秒 / 5 秒 / 10 秒，版本化 JSON 快照存 UserDefaults。
/// 用于截 hover 菜单、下拉框等需要先把界面摆好的场景；倒计时期间再次按截图热键可取消。
enum CaptureDelay: Int, CaseIterable, Sendable {
    case off = 0
    case three = 3
    case five = 5
    case ten = 10

    /// 版本化快照 key
    static let persistenceKey = "tShot.captureDelay.v1"
    static let currentSnapshotVersion = 1

    private struct Snapshot: Codable {
        var version: Int
        var seconds: Int
    }

    var seconds: Int { rawValue }
    var isOn: Bool { rawValue > 0 }

    var menuTitle: String {
        switch self {
        case .off: return L10n.t("关闭（立即截图）", "Off (immediate)")
        default: return L10n.t("\(rawValue) 秒", "\(rawValue)s")
        }
    }

    /// 读出延时秒数；缺失 / 损坏 / 未知版本 / 非法值 → 关闭
    static func load(defaults: UserDefaults = .standard) -> CaptureDelay {
        guard let data = defaults.data(forKey: persistenceKey),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              snapshot.version == currentSnapshotVersion,
              let delay = CaptureDelay(rawValue: snapshot.seconds) else {
            return .off
        }
        return delay
    }

    static func save(_ delay: CaptureDelay, defaults: UserDefaults = .standard) {
        let snapshot = Snapshot(version: currentSnapshotVersion, seconds: delay.rawValue)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: persistenceKey)
    }

    static func clearPersistence(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: persistenceKey)
    }
}
