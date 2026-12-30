import Carbon.HIToolbox
import Cocoa
import os

private let hotKeyLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "HotKey")

/// 全局热键：用 Carbon 的 RegisterEventHotKey 系统级注册。
/// 优点：不需要「辅助功能」权限，任何 App 在前台都能收到。
/// 支持运行时换键（update）、临时停用（suspend，录制新快捷键时用）。
final class HotKeyCenter {
    private(set) var config: HotKeyConfig

    /// 热键按下时被调用（主线程）
    var onPressed: (() -> Void)?

    /// 同进程可以建多个 HotKeyCenter（截图 id=1、录屏 id=2），各自注册自己的热键；
    /// 事件处理器按 id 认领，互不串台。
    private let hotKeyID: EventHotKeyID

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var handlerInstalled = false

    init(config: HotKeyConfig, id: UInt32 = 1) {
        self.config = config
        self.hotKeyID = EventHotKeyID(signature: OSType(HotKeyEventMatch.signature), id: id)   // 'tSht'
    }

    /// 按当前 config 注册全局热键（会先反注册旧的）；事件处理器只装一次。
    /// 返回注册结果：失败（被别的 App 占用 / 处理器装不上 / 配置不合规）不再静默，由调用方决定提示。
    @discardableResult
    func register() -> HotKeyRegistrationResult {
        register(config)
    }

    /// 换一组配置并重新注册（录制新快捷键 / 恢复默认都走这里）：
    /// 注册成功才采纳新配置；失败时按 `HotKeyApply` 的决策回滚到旧配置并重新注册旧快捷键
    /// （未落盘由调用方依据返回值处理）。返回完整 `Outcome`（含回滚注册的结果），
    /// 回滚也失败时记错误日志并把 `rollbackFailed` 交给调用方提示，不能静默。
    @discardableResult
    func update(_ newConfig: HotKeyConfig) -> HotKeyApply.Outcome {
        let outcome = HotKeyApply.apply(candidate: newConfig, current: config) { candidate in
            self.register(candidate)
        }
        config = outcome.config
        if outcome.rollbackFailed {
            hotKeyLogger.error("全局热键回滚失败：原快捷键也未能重新注册（\(self.config.displayString, privacy: .public)）")
        }
        return outcome
    }

    /// 按给定配置注册（不读 self.config，回滚时可临时注册旧配置）
    private func register(_ candidate: HotKeyConfig) -> HotKeyRegistrationResult {
        guard candidate.isValid else {
            hotKeyLogger.error("全局热键配置无效：\(candidate.displayString, privacy: .public)")
            return .invalidConfig
        }
        if !handlerInstalled {
            let installStatus = installHandler()
            if installStatus != noErr {
                unregisterHotKey()
                return .failed(installStatus)
            }
        }
        unregisterHotKey()

        let status = RegisterEventHotKey(
            candidate.keyCode,
            candidate.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if status != noErr {
            hotKeyRef = nil
            hotKeyLogger.error("全局热键注册失败（可能被别的 App 占用）：\(candidate.displayString, privacy: .public) status=\(status)")
            return .failed(status)
        }
        return .registered
    }

    /// 临时停用（录制新快捷键时，避免按到旧热键触发截图）
    func suspend() {
        unregisterHotKey()
    }

    private func unregisterHotKey() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }

    /// 装事件处理器并返回结果状态（失败时由 register 上报，不能静默）
    private func installHandler() -> OSStatus {
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { (_, event, userData) -> OSStatus in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }

                var pressedID = EventHotKeyID()
                let size = MemoryLayout<EventHotKeyID>.size
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    size,
                    nil,
                    &pressedID
                )
                let center = Unmanaged<HotKeyCenter>.fromOpaque(userData).takeUnretainedValue()
                // signature + id 都要和本 center 注册的一致才认领（防同 id 的其它热键事件串号）
                guard err == noErr,
                      HotKeyEventMatch.matches(signature: pressedID.signature, id: pressedID.id,
                                               expectedSignature: center.hotKeyID.signature,
                                               expectedID: center.hotKeyID.id) else {
                    return OSStatus(eventNotHandledErr)
                }
                center.onPressed?()
                return noErr
            },
            1,
            &spec,
            selfPointer,
            &handlerRef
        )
        handlerInstalled = (status == noErr)
        if status != noErr {
            hotKeyLogger.error("全局热键事件处理器安装失败：\(status)")
        }
        return status
    }

    deinit {
        unregisterHotKey()
        if let handlerRef {
            RemoveEventHandler(handlerRef)
        }
    }
}
