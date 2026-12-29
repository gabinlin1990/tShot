import Foundation

/// 设置 → 录屏 → 「麦克风设备」下拉的异步加载状态机（纯逻辑，不碰 AVFoundation / AppKit）。
///
/// 为什么要异步：首次 `AVCaptureDevice.DiscoverySession` 枚举音频设备（AVFoundation 冷初始化 + XPC 媒体服务）
/// 要 ~100–140ms，同步跑在 `buildPage` 里会把切到「录屏」页拖到 150ms+。
///
/// 用法：
/// 1. 页面构建时 `reset(selectedID:devices:)`：先用「系统默认 + 当前已选」立即出条目
///    （`devices` 传进程内上次枚举成功的列表；还没有就传 nil，已选设备先出占位项）；
/// 2. 页面建完 `beginLoad()` 拿 token，后台枚举完把结果带 token 回主线程 `apply(devices:token:)`；
/// 3. 页面切走 / 重建 / 关窗前 `invalidate()`：代次 +1，所有在途结果回来都是 `.stale` 被丢弃；
/// 4. 加载期间用户改选（`select(id:)`）只记新选择，结果回填后仍按最新选择保持，不覆盖用户选择。
struct MicrophoneDevicePickerState: Equatable {
    /// 下拉里的一项
    struct Entry: Equatable {
        /// 设备唯一 ID；nil = 「系统默认」
        let id: String?
        let title: String
        /// 设备列表还没枚举完时的占位项（真实结果回来后会被替换）
        let isPlaceholder: Bool
    }

    /// 一轮后台枚举结果的处理结论
    enum ApplyResult: Equatable {
        /// 过期结果（页面已切走 / 重建 / 关窗）：丢弃，状态不变
        case stale
        /// 已采纳；`changed` = 下拉条目有变化（标题 / 数量 / 顺序），界面需要重填 popup
        case applied(changed: Bool)
    }

    /// 当前已选设备 ID（nil = 系统默认）
    private(set) var selectedID: String?
    /// 已知设备列表：nil = 还没枚举成功过（只有上次进程内缓存算已知）
    private(set) var devices: [MicrophoneDevice]?
    /// 代次：每次 `reset` / `invalidate` / `beginLoad` 都 +1；异步结果必须带当前代次回来
    private(set) var generation: Int = 0

    init(selectedID: String? = nil, devices: [MicrophoneDevice]? = nil) {
        self.selectedID = selectedID
        self.devices = devices
    }

    /// 重建页面（切到录屏页 / 换语言重建）：带入当前已选与已知设备列表（进程内缓存），并让之前的在途结果过期
    mutating func reset(selectedID: String?, devices: [MicrophoneDevice]?) {
        self.selectedID = selectedID
        self.devices = devices
        generation += 1
    }

    /// 页面切走 / 关窗：让所有在途结果过期
    mutating func invalidate() {
        generation += 1
    }

    /// 发起一轮后台枚举：代次 +1（上一轮在途的随之过期），返回本次结果的 token
    mutating func beginLoad() -> Int {
        generation += 1
        return generation
    }

    /// 后台枚举结果回填（主线程）：token 不是当前代次 → `.stale` 丢弃，状态不变
    @discardableResult
    mutating func apply(devices: [MicrophoneDevice], token: Int) -> ApplyResult {
        guard token == generation else { return .stale }
        let before = entries
        self.devices = devices
        return .applied(changed: entries != before)
    }

    /// 用户在下拉里改选：记下新选择（后续结果回填按它保持，不覆盖）
    mutating func select(id: String?) {
        selectedID = id
    }

    /// 下拉条目（自上而下）：系统默认 → 已枚举设备（系统顺序）→ 已选但不在列表里的设备（占位或「已断开的麦克风」）
    var entries: [Entry] {
        var items: [Entry] = [Entry(id: nil, title: L10n.t("系统默认", "System Default"), isPlaceholder: false)]
        if let devices {
            for device in devices {
                items.append(Entry(id: device.id, title: device.name, isPlaceholder: false))
            }
            if let selectedID, !devices.contains(where: { $0.id == selectedID }) {
                items.append(Entry(id: selectedID,
                                   title: L10n.t("已断开的麦克风", "Disconnected microphone"),
                                   isPlaceholder: false))
            }
        } else if let selectedID {
            // 设备列表还没枚举完：先给已选设备占一个位，避免下拉在这 ~100ms 里先跳回「系统默认」
            items.append(Entry(id: selectedID,
                               title: L10n.t("正在读取麦克风…", "Reading microphones…"),
                               isPlaceholder: true))
        }
        return items
    }

    /// 当前选中项下标（「系统默认」兜底，不会越界；与 `entries` 同步算，避免缓存两份状态）
    var selectedIndex: Int {
        entries.firstIndex(where: { $0.id == selectedID }) ?? 0
    }
}
