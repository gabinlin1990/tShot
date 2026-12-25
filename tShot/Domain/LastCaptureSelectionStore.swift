import CoreGraphics
import Foundation

/// 上一次截图选区的记录（纯数据）：用来「重复上次选区」一键按原位置再截一次。
/// 跨屏截图（两块屏各一个选区）时记录两块；`secondary*` 为 nil = 单屏选区。
struct LastCaptureSelection: Equatable, Sendable {
    /// 所在屏幕的 CGDirectDisplayID
    var displayID: UInt32
    /// 选区（全局屏幕坐标，点，左下原点）
    var rect: CGRect
    /// 跨屏第二块选区的屏与矩形（nil = 单屏）
    var secondaryDisplayID: UInt32?
    var secondaryRect: CGRect?
}

/// 上次截图选区持久化：版本化 JSON 快照，缺失 / 损坏 / 未知版本 / 非法值一律当没有记录。
enum LastCaptureSelectionStore {
    static let persistenceKey = "tShot.lastCaptureSelection.v1"
    static let currentSnapshotVersion = 1

    private struct Snapshot: Codable, VersionedSnapshot {
        static let currentVersion = LastCaptureSelectionStore.currentSnapshotVersion
        var version: Int
        var displayID: UInt32
        var x: Double
        var y: Double
        var width: Double
        var height: Double
        /// 跨屏第二块选区（老快照没有 → 单屏）
        var secondaryDisplayID: UInt32?
        var secondaryX: Double?
        var secondaryY: Double?
        var secondaryWidth: Double?
        var secondaryHeight: Double?
    }

    static func load(defaults: UserDefaults = .standard) -> LastCaptureSelection? {
        guard let snapshot = VersionedSnapshotStore.load(Snapshot.self, from: defaults, key: persistenceKey),
              snapshot.width.isFinite, snapshot.height.isFinite,
              snapshot.x.isFinite, snapshot.y.isFinite,
              snapshot.width >= 4, snapshot.height >= 4 else {
            return nil
        }
        var secondaryDisplayID: UInt32?
        var secondaryRect: CGRect?
        if let id = snapshot.secondaryDisplayID,
           let x = snapshot.secondaryX, let y = snapshot.secondaryY,
           let width = snapshot.secondaryWidth, let height = snapshot.secondaryHeight,
           x.isFinite, y.isFinite, width.isFinite, height.isFinite,
           width >= 4, height >= 4 {
            secondaryDisplayID = id
            secondaryRect = CGRect(x: x, y: y, width: width, height: height)
        }
        return LastCaptureSelection(
            displayID: snapshot.displayID,
            rect: CGRect(x: snapshot.x, y: snapshot.y, width: snapshot.width, height: snapshot.height),
            secondaryDisplayID: secondaryDisplayID,
            secondaryRect: secondaryRect
        )
    }

    static func save(displayID: UInt32, rect: CGRect,
                     secondaryDisplayID: UInt32? = nil, secondaryRect: CGRect? = nil,
                     defaults: UserDefaults = .standard) {
        guard rect.width.isFinite, rect.height.isFinite,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width >= 4, rect.height >= 4 else { return }
        // 第二块无效（太小 / 非有限数）就只记第一块，不因第二块把整条记录弄坏
        var validSecondary = false
        if secondaryDisplayID != nil, let second = secondaryRect,
           second.width.isFinite, second.height.isFinite,
           second.origin.x.isFinite, second.origin.y.isFinite,
           second.width >= 4, second.height >= 4 {
            validSecondary = true
        }
        let snapshot = Snapshot(
            version: currentSnapshotVersion,
            displayID: displayID,
            x: Double(rect.origin.x), y: Double(rect.origin.y),
            width: Double(rect.size.width), height: Double(rect.size.height),
            secondaryDisplayID: validSecondary ? secondaryDisplayID : nil,
            secondaryX: validSecondary ? Double(secondaryRect!.origin.x) : nil,
            secondaryY: validSecondary ? Double(secondaryRect!.origin.y) : nil,
            secondaryWidth: validSecondary ? Double(secondaryRect!.size.width) : nil,
            secondaryHeight: validSecondary ? Double(secondaryRect!.size.height) : nil
        )
        VersionedSnapshotStore.save(snapshot, to: defaults, key: persistenceKey)
    }

    static func clear(defaults: UserDefaults = .standard) {
        VersionedSnapshotStore.clear(in: defaults, key: persistenceKey)
    }
}
