import CoreGraphics
import Foundation

/// 上一次截图选区的记录（纯数据）：用来「重复上次选区」一键按原位置再截一次。
struct LastCaptureSelection: Equatable, Sendable {
    /// 所在屏幕的 CGDirectDisplayID
    var displayID: UInt32
    /// 选区（全局屏幕坐标，点，左下原点）
    var rect: CGRect
}

/// 上次截图选区持久化：版本化 JSON 快照，缺失 / 损坏 / 未知版本 / 非法值一律当没有记录。
enum LastCaptureSelectionStore {
    static let persistenceKey = "tShot.lastCaptureSelection.v1"
    static let currentSnapshotVersion = 1

    private struct Snapshot: Codable {
        var version: Int
        var displayID: UInt32
        var x: Double
        var y: Double
        var width: Double
        var height: Double
    }

    static func load(defaults: UserDefaults = .standard) -> LastCaptureSelection? {
        guard let data = defaults.data(forKey: persistenceKey),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              snapshot.version == currentSnapshotVersion,
              snapshot.width.isFinite, snapshot.height.isFinite,
              snapshot.x.isFinite, snapshot.y.isFinite,
              snapshot.width >= 4, snapshot.height >= 4 else {
            return nil
        }
        return LastCaptureSelection(
            displayID: snapshot.displayID,
            rect: CGRect(x: snapshot.x, y: snapshot.y, width: snapshot.width, height: snapshot.height)
        )
    }

    static func save(displayID: UInt32, rect: CGRect, defaults: UserDefaults = .standard) {
        guard rect.width.isFinite, rect.height.isFinite,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width >= 4, rect.height >= 4 else { return }
        let snapshot = Snapshot(version: currentSnapshotVersion, displayID: displayID,
                                x: Double(rect.origin.x), y: Double(rect.origin.y),
                                width: Double(rect.size.width), height: Double(rect.size.height))
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: persistenceKey)
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: persistenceKey)
    }
}
