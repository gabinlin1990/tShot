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
        self.hotKeyID = EventHotKeyID(signature: OSType(0x74536874), id: id)   // 'tSht'
    }

    /// 按当前 config 注册全局热键（会先反注册旧的）；事件处理器只装一次
    func register() {
        if !handlerInstalled {
            installHandler()
        }
        unregisterHotKey()

        guard config.isValid else {
            hotKeyLogger.error("全局热键配置无效：\(self.config.displayString, privacy: .public)")
            return
        }
        let status = RegisterEventHotKey(
            config.keyCode,
            config.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if status != noErr {
            hotKeyRef = nil
            hotKeyLogger.error("全局热键注册失败（可能被别的 App 占用）：\(self.config.displayString, privacy: .public) status=\(status)")
        }
    }

    /// 换一组配置并重新注册
    func update(_ newConfig: HotKeyConfig) {
        config = newConfig
        register()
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

    private func installHandler() {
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
                guard err == noErr, pressedID.id == center.hotKeyID.id else { return OSStatus(eventNotHandledErr) }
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
    }

    deinit {
        unregisterHotKey()
        if let handlerRef {
            RemoveEventHandler(handlerRef)
        }
    }
}
