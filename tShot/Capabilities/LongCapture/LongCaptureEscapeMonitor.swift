import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// 长截图会话期间的 Esc 取消监听（只在会话存活期间注册；`finish()` / 保存面板暂停时立刻移除）。
///
/// 为什么不能只靠窗口 `keyDown`：进入长截图后遮罩退场、焦点还给原 App（用户才能用滚轮 / 键盘翻页原页面），
/// 长截图的浮窗（选区边框遮罩 / 左侧预览面板）都不是 key window，本地键盘事件到不了 tShot。
/// 所以按可用性分三层，同一时刻只走最合适的一层：
/// 1. 本地 `keyDown` 监听（始终挂）：tShot 自己的窗口是 key 时（例如刚点过预览面板 / 还没来得及把焦点还给原 App）
///    收到 Esc；命中就消费掉这个事件（返回 nil），不再往视图分发。
/// 2. 全局「旁听」`keyDown` 监听（输入监控或辅助功能已授权时挂）：**只旁听不拦截**——
///    Esc 照常传给原 App（不吞键），tShot 听到就取消长截图。
/// 3. 全局 Esc 热键兜底（没有输入监控授权、挂不上全局监听时）：用 Carbon `RegisterEventHotKey` 临时注册 Esc，
///    只在长截图会话存活期间有效；会话结束 / 取消 / 保存面板打开期间立刻注销（不吞保存面板自己的 Esc）。
///    这是「Esc 必须能退出长截图」的最后保障（无权限要求）；1 层始终同时挂着，热键注册失败也还能在
///    tShot 窗口为 key 时用 Esc。
///
/// 是否真的取消由 `shouldHandle` 决定（控制器按 `LongCaptureEscapePolicy.stage` 判定：保存面板 / 已收尾不取消）。
/// 线程：回调 / `start` / `stop` 都在主线程；`onEscape` 一律投递到主线程执行。
final class LongCaptureEscapeMonitor {
    /// 监听后端（生产 = `NSEvent` / Carbon；单测注入假实现，检查注册 / 移除生命周期）
    struct Hooks {
        /// 本地 keyDown 监听：入参 keyCode，返回 true = 消费该事件（拦截不再分发）
        var addLocalKeyDown: (@escaping (UInt16) -> Bool) -> Any?
        /// 全局 keyDown 监听（只旁听，不消费）
        var addGlobalKeyDown: (@escaping (UInt16) -> Void) -> Any?
        var removeEventMonitor: (Any) -> Void
        /// 输入监控 / 辅助功能是否已授权（能挂全局旁听）
        var canObserveGlobalKeys: () -> Bool
        /// 注册会话级全局 Esc 热键；返回是否注册成功
        var registerHotKey: (@escaping () -> Void) -> Bool
        var unregisterHotKey: () -> Void
    }

    /// 当前用哪条路收 Esc（诊断 / 单测）
    enum Route: Equatable {
        case inactive
        /// 只有本地监听（本地监听装上了，但全局监听不可用 / 热键注册失败）
        case localOnly
        /// 只有全局旁听（本地监听装不上）
        case globalPassiveOnly
        /// 本地 + 全局旁听（不吞键）
        case localAndGlobalPassive
        /// 只有会话级全局 Esc 热键兜底
        case hotKeyOnly
        /// 本地 + 会话级全局 Esc 热键兜底（未授权输入监控）
        case localAndGlobalHotKey
    }

    private let hooks: Hooks
    /// 这一次 Esc 是否该取消会话（主线程读控制器状态）
    private let shouldHandle: () -> Bool
    /// 取消会话（主线程回调；控制器里走 `cancel()` → `finish()`）
    private let onEscape: () -> Void

    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var hotKeyRegistered = false
    private(set) var isRunning = false
    private(set) var route: Route = .inactive

    init(hooks: Hooks = .live,
         shouldHandle: @escaping () -> Bool,
         onEscape: @escaping () -> Void) {
        self.hooks = hooks
        self.shouldHandle = shouldHandle
        self.onEscape = onEscape
    }

    deinit {
        stop()
    }

    /// 会话开始（或从保存面板恢复）时调用：幂等；重复调用不会重复挂监听
    func start() {
        guard !isRunning else { return }
        isRunning = true
        if localMonitor == nil {
            localMonitor = hooks.addLocalKeyDown { [weak self] keyCode in
                self?.localKeyDown(keyCode: keyCode) ?? false
            }
        }
        if hooks.canObserveGlobalKeys() {
            if globalMonitor == nil {
                globalMonitor = hooks.addGlobalKeyDown { [weak self] keyCode in
                    self?.globalKeyDown(keyCode: keyCode)
                }
            }
            if globalMonitor != nil {
                route = localMonitor != nil ? .localAndGlobalPassive : .globalPassiveOnly
                return
            }
        }
        // 没有输入监控授权（或全局监听装不上）→ 会话级 Esc 热键兜底
        if hotKeyRegistered || hooks.registerHotKey({ [weak self] in self?.hotKeyFired() }) {
            hotKeyRegistered = true
            route = localMonitor != nil ? .localAndGlobalHotKey : .hotKeyOnly
        } else {
            route = localMonitor == nil ? .inactive : .localOnly
        }
    }

    /// 会话结束 / 取消 / 进入保存面板（模态）时调用：立刻移除全部监听与热键；幂等
    func stop() {
        guard isRunning || localMonitor != nil || globalMonitor != nil || hotKeyRegistered else { return }
        isRunning = false
        if let localMonitor {
            hooks.removeEventMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            hooks.removeEventMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if hotKeyRegistered {
            hooks.unregisterHotKey()
            hotKeyRegistered = false
        }
        route = .inactive
    }

    // MARK: - 事件入口

    /// 本地监听：只有 Esc 才消费；其余按键原样放行
    private func localKeyDown(keyCode: UInt16) -> Bool {
        guard LongCaptureEscapePolicy.isEscapeKey(keyCode: keyCode) else { return false }
        return fireIfHandled()
    }

    /// 全局旁听：旁听到 Esc 只通知，不拦（事件仍会传给原 App）
    private func globalKeyDown(keyCode: UInt16) {
        guard LongCaptureEscapePolicy.isEscapeKey(keyCode: keyCode) else { return }
        _ = fireIfHandled()
    }

    /// 会话级 Esc 热键触发（事件已被系统热键消费，只在 `shouldHandle` 为真时取消）
    private func hotKeyFired() {
        _ = fireIfHandled()
    }

    /// 统一出口：只在运行中且策略允许时回调；返回是否「已消费 / 已处理」
    @discardableResult
    private func fireIfHandled() -> Bool {
        guard isRunning, shouldHandle() else { return false }
        if Thread.isMainThread {
            onEscape()
        } else {
            DispatchQueue.main.async { [weak self] in self?.onEscape() }
        }
        return true
    }
}

// MARK: - 生产后端（NSEvent / Carbon）

extension LongCaptureEscapeMonitor.Hooks {
    /// 生产实现：本地监听 + 已授权时的全局旁听 + 未授权时的会话级 Esc 热键兜底
    static let live = LongCaptureEscapeMonitor.Hooks(
        addLocalKeyDown: { handler in
            NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
                handler(event.keyCode) ? nil : event
            }
        },
        addGlobalKeyDown: { handler in
            NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { event in
                handler(event.keyCode)
            }
        },
        removeEventMonitor: { monitor in
            NSEvent.removeMonitor(monitor)
        },
        canObserveGlobalKeys: {
            // 键盘类全局监听要「输入监控」（CGPreflightListenEventAccess）或「辅助功能」授权；
            // 未授权时 addGlobalMonitorForEvents 仍可能返回非 nil token 但永不回调，必须先预检（同 RecordingKeystrokeMonitor）
            CGPreflightListenEventAccess() || AXIsProcessTrusted()
        },
        registerHotKey: { action in
            LongCaptureEscapeHotKey.register(action)
        },
        unregisterHotKey: {
            LongCaptureEscapeHotKey.unregister()
        }
    )
}

/// 会话级全局 Esc 热键（Carbon `RegisterEventHotKey`，不需要辅助功能 / 输入监控权限）。
/// 只在长截图会话且没有输入监控授权时注册，`unregister()` 立刻注销并移除事件处理器。
/// Carbon 的 C 回调拿不到上下文，用静态闭包转回当前会话（同一时刻只有一个长截图会话）。
private enum LongCaptureEscapeHotKey {
    private static let signature = OSType(0x744C6345)   // 'tLcE'
    private static let hotKeyID: UInt32 = 1
    private static var hotKeyRef: EventHotKeyRef?
    private static var handlerRef: EventHandlerRef?
    private static var action: (() -> Void)?

    static func register(_ action: @escaping () -> Void) -> Bool {
        if hotKeyRef != nil {
            // 已经注册着（只更新回调）
            self.action = action
            return true
        }
        self.action = action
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
                guard err == noErr, pressed.signature == LongCaptureEscapeHotKey.signature,
                      pressed.id == LongCaptureEscapeHotKey.hotKeyID else {
                    return OSStatus(eventNotHandledErr)
                }
                LongCaptureEscapeHotKey.action?()
                return noErr
            }, 1, &spec, nil, &handler)
            guard status == noErr, let handler else {
                self.action = nil
                return false
            }
            handlerRef = handler
        }
        let id = EventHotKeyID(signature: signature, id: hotKeyID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(kVK_Escape), 0, id, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            self.action = nil
            return false
        }
        hotKeyRef = ref
        return true
    }

    static func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        action = nil
        if let handler = handlerRef {
            RemoveEventHandler(handler)
            handlerRef = nil
        }
    }
}
