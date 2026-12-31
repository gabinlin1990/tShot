import Foundation

/// tShot 的分发变体（单仓、单 target，靠编译条件 `TSHOT_STORE` 区分）：
/// - `direct`：非沙盒直发（默认，无自定义编译条件）。保留 AppUpdater 自更新；打包用
///   `Config/tShot.direct.entitlements`（无 app-sandbox）；由 `scripts/make-release.sh --variant direct` 产出。
/// - `store`：App Store 沙盒变体（编译条件 `TSHOT_STORE`）。构建时去掉更新器入口（`UpdateSupport` /
///   `UpdateConfig` / `UpdateTexts` 不参与编译，菜单 / 设置 / helper 入口一并裁剪）与
///   `com.apple.security.network.client` 权限；由 `scripts/make-release.sh --variant store` 产出。
///
/// 两个变体共用同一个 bundle id（`io.github.gabinlin1990.tshot`），同机不建议同时安装。
enum AppVariant: String, CaseIterable {
    case direct
    case store

    /// 当前编译产物所属变体（`scripts/make-release.sh --variant store` 注入 `-D TSHOT_STORE`）
    static var current: AppVariant {
        #if TSHOT_STORE
        return .store
        #else
        return .direct
        #endif
    }

    static var isStore: Bool { current == .store }
    static var isDirect: Bool { current == .direct }

    /// 更新器是否启用：只有 direct 保留自更新；store 版编译期整体裁剪、不联网。
    static func updaterEnabled(for variant: AppVariant) -> Bool {
        variant == .direct
    }

    /// 当前编译产物是否启用更新器入口
    static var updaterEnabled: Bool { updaterEnabled(for: current) }

    /// store 变体注入的 Swift 编译条件名（与 make-release.sh / test.sh 一致）
    static let storeCompilationCondition = "TSHOT_STORE"
    /// 各变体的 entitlements 文件（相对仓库根）
    static let storeEntitlementsPath = "tShot.entitlements"
    static let directEntitlementsPath = "Config/tShot.direct.entitlements"

    /// 变体对应的 entitlements 文件（相对仓库根）
    var entitlementsPath: String {
        switch self {
        case .store: return Self.storeEntitlementsPath
        case .direct: return Self.directEntitlementsPath
        }
    }
}
