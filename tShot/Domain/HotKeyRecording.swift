import Foundation

/// 可被「全局唯一录制者」规则取消的录制框（`HotKeyRecorderView` 实现）
protocol HotKeyRecordingCancellable: AnyObject {
    /// 取消录制并移除本地按键监听
    func cancelRecording()
}

/// 全局唯一「当前录制者」仲裁器（纯逻辑，可单测）：
/// 同一时刻只允许一个录制框在监听按键 —— 开始新录制前先把旧录制者取消掉
/// （旧录制者会在 `cancelRecording` 里移除自己的 local monitor）。
/// 被顶替的旧录制者随后再调 `end` 不会把新录制者清掉（stale end 忽略）。
final class HotKeyRecordingArbiter {
    static let shared = HotKeyRecordingArbiter()

    private weak var activeOwner: HotKeyRecordingCancellable?

    /// 当前正在录制的录制框（nil = 没有录制者）
    var active: HotKeyRecordingCancellable? { activeOwner }

    /// 新的录制者开始录制：登记为唯一当前录制者，并取消上一个录制者（若有）。
    /// 返回被取消的旧录制者（nil = 之前没有别的录制者在录）。
    @discardableResult
    func begin(_ owner: HotKeyRecordingCancellable) -> HotKeyRecordingCancellable? {
        let previous = activeOwner
        activeOwner = owner
        guard let previous, previous !== owner else { return nil }
        previous.cancelRecording()
        return previous
    }

    /// 录制者结束录制：只有它仍是当前录制者时才清空。
    /// 返回它是否真的是当前录制者（false = 已被新录制者顶替，或本来就没在录）。
    @discardableResult
    func end(_ owner: HotKeyRecordingCancellable) -> Bool {
        guard let activeOwner, activeOwner === owner else { return false }
        self.activeOwner = nil
        return true
    }
}
