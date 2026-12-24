import Carbon.HIToolbox
import Cocoa

/// 遮罩显示期间的「失焦 Esc」兜底：
/// 弹出系统权限提示（屏幕录制 / 辅助功能等）或切到别的 App 后，tShot 不再 active，遮罩窗口收不到 keyDown，
/// 按 Esc 退不出整屏遮罩。遮罩存续期间监听 App 激活状态：
/// - tShot 失去激活时临时注册一个全局 Esc 热键（Carbon `RegisterEventHotKey`，不需要辅助功能权限）；
/// - 重新激活时立刻注销，把 Esc 还给正常键盘分发（文本编辑 / 数值输入 / 速查浮层 / OCR 结果窗仍按各自逻辑处理）。
/// 同一时刻只有一个前台遮罩流程（截图 / 录屏选区 / 取色互斥），单例足够。
final class MaskEscapeMonitor {
    static let shared = MaskEscapeMonitor()

    private var onEscape: (() -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    /// 调试 / 自检：全局 Esc 兜底当前是否登记着
    private(set) var isFallbackRegistered = false

    private static let signature = OSType(0x74534573) // 'tSEs'
    private static let hotKeyID: UInt32 = 99

    private init() {}

    /// 遮罩上屏时调用：记录取消回调，并开始按「是否 active」决定是否挂全局 Esc 兜底
    func start(onEscape: @escaping () -> Void) {
        self.onEscape = onEscape
        if observers.isEmpty {
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification,
                                                object: nil, queue: .main) { [weak self] _ in
                self?.registerHotKey()
            })
            observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                object: nil, queue: .main) { [weak self] _ in
                self?.unregisterHotKey()
            })
        }
        syncRegistration()
    }

    /// 遮罩退场（或临时隐藏去弹保存面板）时调用：注销全局热键并恢复 Esc 正常分发
    func stop() {
        onEscape = nil
        unregisterHotKey()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        if let handler = handlerRef {
            RemoveEventHandler(handler)
            handlerRef = nil
        }
    }

    private func syncRegistration() {
        if NSApp.isActive {
            unregisterHotKey()
        } else {
            registerHotKey()
        }
    }

    private func registerHotKey() {
        guard onEscape != nil, hotKeyRef == nil else { return }
        if handlerRef == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                     eventKind: UInt32(kEventHotKeyPressed))
            var handler: EventHandlerRef?
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var pressed = EventHotKeyID()
                let err = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                            EventParamType(typeEventHotKeyID), nil,
                                            MemoryLayout<EventHotKeyID>.size, nil, &pressed)
                guard err == noErr, pressed.signature == MaskEscapeMonitor.signature,
                      pressed.id == MaskEscapeMonitor.hotKeyID else {
                    return OSStatus(eventNotHandledErr)
                }
                MaskEscapeMonitor.shared.onEscape?()
                return noErr
            }, 1, &spec, nil, &handler)
            guard status == noErr, let handler else { return }
            handlerRef = handler
        }
        let id = EventHotKeyID(signature: Self.signature, id: Self.hotKeyID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(kVK_Escape), 0, id, GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            hotKeyRef = ref
            isFallbackRegistered = true
        }
    }

    private func unregisterHotKey() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        isFallbackRegistered = false
    }
}
