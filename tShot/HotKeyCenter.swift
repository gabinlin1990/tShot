import Carbon.HIToolbox
import Cocoa

/// 全局热键：用 Carbon 的 RegisterEventHotKey 系统级注册。
/// 优点：不需要「辅助功能」权限，任何 App 在前台都能收到。
final class HotKeyCenter {
    // 想换组合改这两行：keyCode 是按键（kVK_ANSI_A 等），modifiers 是修饰键
    // 默认 ⌥⌘A
    private let keyCode: UInt32 = UInt32(kVK_ANSI_A)
    private let modifiers: UInt32 = UInt32(optionKey | cmdKey)

    private let hotKeyID = EventHotKeyID(signature: OSType(0x74536874), id: 1)   // 'tSht'

    /// 热键按下时被调用（主线程）
    var onPressed: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    func register() {
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if status != noErr {
            print("全局热键注册失败（可能是组合键被别的 App 占用）：\(status)")
        }

        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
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
                guard err == noErr, pressedID.id == 1 else { return OSStatus(eventNotHandledErr) }

                let center = Unmanaged<HotKeyCenter>.fromOpaque(userData).takeUnretainedValue()
                center.onPressed?()
                return noErr
            },
            1,
            &spec,
            selfPointer,
            &handlerRef
        )
    }

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
        }
    }
}
