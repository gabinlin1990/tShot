import Foundation

private let tb = TestBed("LongCaptureEscapeTests.swift")

// 长截图 Esc 取消（Domain/LongCaptureEscapePolicy + Capabilities/LongCapture/LongCaptureEscapeMonitor）
// 单测：阶段判定 / 预览面板按键路由 / 监听注册与移除生命周期（假后端，不碰真实 NSEvent / Carbon）

/// 假监听后端：记录安装 / 移除次数与 token，保留回调供测试手动触发
private final class FakeEscapeBackend {
    var globalKeysAuthorized = false
    var localInstallSucceeds = true
    var globalMonitorInstallSucceeds = true
    var hotKeyRegisterSucceeds = true

    private(set) var localInstallCount = 0
    private(set) var globalInstallCount = 0
    private(set) var hotKeyRegisterCount = 0
    private(set) var hotKeyUnregisterCount = 0
    private(set) var removedTokens: [Int] = []
    private(set) var liveTokens: Set<Int> = []
    private(set) var localHandler: ((UInt16) -> Bool)?
    private(set) var globalHandler: ((UInt16) -> Void)?
    private(set) var hotKeyHandler: (() -> Void)?

    private var nextToken = 100

    private func makeToken() -> Int {
        nextToken += 1
        liveTokens.insert(nextToken)
        return nextToken
    }

    func hooks() -> LongCaptureEscapeMonitor.Hooks {
        LongCaptureEscapeMonitor.Hooks(
            addLocalKeyDown: { [weak self] handler in
                guard let self else { return nil }
                self.localInstallCount += 1
                guard self.localInstallSucceeds else { return nil }
                self.localHandler = handler
                return self.makeToken()
            },
            addGlobalKeyDown: { [weak self] handler in
                guard let self else { return nil }
                self.globalInstallCount += 1
                guard self.globalMonitorInstallSucceeds else { return nil }
                self.globalHandler = handler
                return self.makeToken()
            },
            removeEventMonitor: { [weak self] token in
                guard let self, let value = token as? Int else { return }
                self.removedTokens.append(value)
                self.liveTokens.remove(value)
            },
            canObserveGlobalKeys: { [weak self] in self?.globalKeysAuthorized ?? false },
            registerHotKey: { [weak self] handler in
                guard let self else { return false }
                self.hotKeyRegisterCount += 1
                guard self.hotKeyRegisterSucceeds else { return false }
                self.hotKeyHandler = handler
                return true
            },
            unregisterHotKey: { [weak self] in
                guard let self else { return }
                self.hotKeyUnregisterCount += 1
                self.hotKeyHandler = nil
            }
        )
    }
}

/// 模拟控制器里与 Esc 判定相关的状态（与 LongCaptureController 同口径喂进 escapeStage）
private struct EscapeStageStub {
    var hasCanvas = false
    var isExporting = false
    var isPaused = false
    var isFinished = false

    var stage: LongCaptureEscapePolicy.Stage {
        LongCaptureEscapePolicy.stage(hasCanvas: hasCanvas, isExporting: isExporting,
                                     isPaused: isPaused, isFinished: isFinished)
    }

    var shouldCancel: Bool {
        LongCaptureEscapePolicy.action(for: stage) == .cancelSession
    }
}

func runLongCaptureEscapeTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: - 1) 纯逻辑：Esc 键码 / 阶段映射 / 动作
    // ============================================================

    tb.expectEqual(LongCaptureEscapePolicy.escapeKeyCode, 53, "Esc 虚拟键码 = 53（kVK_Escape）")
    tb.expect(LongCaptureEscapePolicy.isEscapeKey(keyCode: 53), "keyCode 53 是 Esc")
    for other in [UInt16(0), 36, 48, 49, 51, 115, 116, 121, 123, 124, 125, 126] {
        tb.expect(!LongCaptureEscapePolicy.isEscapeKey(keyCode: other), "keyCode \(other) 不是 Esc")
    }

    // 阶段映射：已收尾 > 保存面板暂停 > 导出 > 有画布捕获中 > 等首帧（waitingForFirstFrame）
    tb.expectEqual(LongCaptureEscapePolicy.stage(hasCanvas: false, isExporting: false, isPaused: false, isFinished: false),
                   .waitingForFirstFrame, "刚进入 / 等 helper 首帧 → waitingForFirstFrame")
    tb.expectEqual(LongCaptureEscapePolicy.stage(hasCanvas: true, isExporting: false, isPaused: false, isFinished: false),
                   .capturing, "已有画布、滚动拼接中 → capturing")
    tb.expectEqual(LongCaptureEscapePolicy.stage(hasCanvas: false, isExporting: true, isPaused: false, isFinished: false),
                   .exporting, "第一帧还没到就点了导出 → exporting")
    tb.expectEqual(LongCaptureEscapePolicy.stage(hasCanvas: true, isExporting: true, isPaused: false, isFinished: false),
                   .exporting, "已有画布导出中 → exporting")
    tb.expectEqual(LongCaptureEscapePolicy.stage(hasCanvas: true, isExporting: false, isPaused: true, isFinished: false),
                   .savePanel, "保存面板打开 → savePanel")
    tb.expectEqual(LongCaptureEscapePolicy.stage(hasCanvas: false, isExporting: false, isPaused: true, isFinished: false),
                   .savePanel, "保存面板打开（还没画布）→ savePanel")
    tb.expectEqual(LongCaptureEscapePolicy.stage(hasCanvas: true, isExporting: true, isPaused: true, isFinished: false),
                   .savePanel, "保存面板暂停优先于导出标记（promptSave 期间两者同时为真）")
    tb.expectEqual(LongCaptureEscapePolicy.stage(hasCanvas: false, isExporting: true, isPaused: true, isFinished: false),
                   .savePanel, "保存面板暂停优先于导出（无画布）")
    tb.expectEqual(LongCaptureEscapePolicy.stage(hasCanvas: false, isExporting: false, isPaused: false, isFinished: true),
                   .finished, "已收尾 → finished")
    tb.expectEqual(LongCaptureEscapePolicy.stage(hasCanvas: true, isExporting: true, isPaused: true, isFinished: true),
                   .finished, "收尾优先于保存面板 / 导出等其它状态")

    // 16 种状态组合逐一核对（与控制器标志一一对应）
    for canvas in [false, true] {
        for exporting in [false, true] {
            for paused in [false, true] {
                for finished in [false, true] {
                    let expected: LongCaptureEscapePolicy.Stage
                    if finished { expected = .finished }
                    else if paused { expected = .savePanel }
                    else if exporting { expected = .exporting }
                    else { expected = canvas ? .capturing : .waitingForFirstFrame }
                    tb.expectEqual(LongCaptureEscapePolicy.stage(hasCanvas: canvas, isExporting: exporting,
                                                                 isPaused: paused, isFinished: finished),
                                   expected,
                                   "阶段映射 combo c=\(canvas) e=\(exporting) p=\(paused) f=\(finished)")
                }
            }
        }
    }

    // 各阶段动作：启动等待 / 捕获中 / 导出中 → 取消；保存面板 / 已收尾 → 忽略
    tb.expectEqual(LongCaptureEscapePolicy.action(for: .waitingForFirstFrame), .cancelSession, "等首帧 Esc → 取消会话")
    tb.expectEqual(LongCaptureEscapePolicy.action(for: .capturing), .cancelSession, "滚动拼接中 Esc → 取消会话")
    tb.expectEqual(LongCaptureEscapePolicy.action(for: .exporting), .cancelSession, "导出画布中 Esc → 取消会话")
    tb.expectEqual(LongCaptureEscapePolicy.action(for: .savePanel), .ignore, "保存面板打开时 Esc → 不取消会话")
    tb.expectEqual(LongCaptureEscapePolicy.action(for: .finished), .ignore, "已收尾后 Esc → 不看")

    // 按按键判定：只有 Esc（53）触发，其它键一律忽略
    for stage in [LongCaptureEscapePolicy.Stage.waitingForFirstFrame, .capturing, .exporting] {
        tb.expectEqual(LongCaptureEscapePolicy.action(keyCode: 53, stage: stage), .cancelSession,
                       "Esc 在 \(stage) → cancelSession")
        tb.expectEqual(LongCaptureEscapePolicy.action(keyCode: 36, stage: stage), .ignore,
                       "回车在 \(stage) → ignore")
        tb.expectEqual(LongCaptureEscapePolicy.action(keyCode: 49, stage: stage), .ignore,
                       "空格在 \(stage) → ignore")
    }
    for stage in [LongCaptureEscapePolicy.Stage.savePanel, .finished] {
        tb.expectEqual(LongCaptureEscapePolicy.action(keyCode: 53, stage: stage), .ignore,
                       "Esc 在 \(stage) → ignore")
    }

    // ============================================================
    // MARK: - 2) 预览面板（自身为 key window 时）的 Esc 路由
    // ============================================================

    tb.expectEqual(LongCaptureEscapePolicy.previewKeyAction(keyCode: 53), .cancelSession, "预览面板 Esc → 取消长截图")
    for other in [UInt16(36), 49, 51, 123, 124] {
        tb.expectEqual(LongCaptureEscapePolicy.previewKeyAction(keyCode: other), .ignore,
                       "预览面板非 Esc（keyCode \(other)）→ 不处理，交回 super")
    }

    // ============================================================
    // MARK: - 3) 监听生命周期：已授权（本地 + 全局旁听，不吞键）
    // ============================================================

    do {
        let backend = FakeEscapeBackend()
        backend.globalKeysAuthorized = true
        var shouldHandle = true
        var cancelCount = 0
        let monitor = LongCaptureEscapeMonitor(hooks: backend.hooks(),
                                               shouldHandle: { shouldHandle },
                                               onEscape: { cancelCount += 1 })
        tb.expectEqual(monitor.route, .inactive, "初始 route inactive")
        tb.expect(!monitor.isRunning, "初始未运行")

        monitor.start()
        tb.expect(monitor.isRunning, "start 后运行中")
        tb.expectEqual(monitor.route, .localAndGlobalPassive, "已授权 → 本地 + 全局旁听")
        tb.expectEqual(backend.localInstallCount, 1, "本地监听装 1 次")
        tb.expectEqual(backend.globalInstallCount, 1, "全局监听装 1 次")
        tb.expectEqual(backend.hotKeyRegisterCount, 0, "已授权时不用热键兜底")
        tb.expectEqual(backend.liveTokens.count, 2, "本地 + 全局两个 token 都在")

        // 重复 start 幂等
        monitor.start()
        tb.expectEqual(backend.localInstallCount, 1, "重复 start 不重复装本地监听")
        tb.expectEqual(backend.globalInstallCount, 1, "重复 start 不重复装全局监听")
        tb.expectEqual(backend.hotKeyRegisterCount, 0, "重复 start 不注册热键")

        // 本地：Esc 消费并取消；其它键放行
        tb.expectEqual(backend.localHandler?(53), true, "本地 Esc 被消费")
        tb.expectEqual(cancelCount, 1, "本地 Esc → 取消 1 次")
        tb.expectEqual(backend.localHandler?(36), false, "本地回车放行不消费")
        tb.expectEqual(cancelCount, 1, "本地回车不触发取消")

        // 全局：旁听到 Esc → 取消；其它键忽略
        backend.globalHandler?(58)
        tb.expectEqual(cancelCount, 1, "全局非 Esc 不触发取消")
        backend.globalHandler?(53)
        tb.expectEqual(cancelCount, 2, "全局 Esc → 取消 1 次（不消费，原 App 照常收到）")

        // shouldHandle = false（例如已收尾 / 保存面板）：两种入口都不取消，本地也不消费（让给面板）
        shouldHandle = false
        tb.expectEqual(backend.localHandler?(53), false, "shouldHandle=false 时本地 Esc 放行")
        backend.globalHandler?(53)
        tb.expectEqual(cancelCount, 2, "shouldHandle=false 时全局 Esc 不取消")
        shouldHandle = true

        // stop：移除两个监听，route→inactive；重复 stop 幂等
        monitor.stop()
        tb.expect(!monitor.isRunning, "stop 后未运行")
        tb.expectEqual(monitor.route, .inactive, "stop 后 route inactive")
        tb.expectEqual(backend.removedTokens.count, 2, "stop 移除 2 个监听")
        tb.expectEqual(backend.liveTokens.count, 0, "没有残留监听 token")
        tb.expectEqual(backend.hotKeyUnregisterCount, 0, "被动路线不碰热键")
        monitor.stop()
        tb.expectEqual(backend.removedTokens.count, 2, "重复 stop 不再移除")

        // 迟到的旧回调（已 stop）：不再取消、不再消费
        tb.expectEqual(backend.localHandler?(53), false, "stop 后迟到本地 Esc 不消费")
        backend.globalHandler?(53)
        tb.expectEqual(cancelCount, 2, "stop 后迟到全局 Esc 不取消")

        // 重新 start（如保存面板关闭后恢复）：重新装监听
        monitor.start()
        tb.expectEqual(monitor.route, .localAndGlobalPassive, "重新 start 恢复被动路线")
        tb.expectEqual(backend.localInstallCount, 2, "重新 start 重装本地监听")
        tb.expectEqual(backend.globalInstallCount, 2, "重新 start 重装全局监听")
        tb.expectEqual(backend.liveTokens.count, 2, "重新 start 后两个 token 都在")
        tb.expectEqual(backend.localHandler?(53), true, "重新 start 后本地 Esc 生效")
        tb.expectEqual(cancelCount, 3, "重新 start 后本地 Esc 取消")
    }

    // ============================================================
    // MARK: - 4) 监听生命周期：未授权（会话级 Esc 热键兜底）
    // ============================================================

    do {
        let backend = FakeEscapeBackend()
        backend.globalKeysAuthorized = false
        var shouldHandle = true
        var cancelCount = 0
        let monitor = LongCaptureEscapeMonitor(hooks: backend.hooks(),
                                               shouldHandle: { shouldHandle },
                                               onEscape: { cancelCount += 1 })
        monitor.start()
        tb.expectEqual(monitor.route, .localAndGlobalHotKey, "未授权 → 本地 + 会话级热键兜底")
        tb.expectEqual(backend.localInstallCount, 1, "本地监听仍装")
        tb.expectEqual(backend.globalInstallCount, 0, "未授权不装全局监听")
        tb.expectEqual(backend.hotKeyRegisterCount, 1, "注册 1 次 Esc 热键")

        backend.hotKeyHandler?()
        tb.expectEqual(cancelCount, 1, "热键 Esc → 取消")
        shouldHandle = false
        backend.hotKeyHandler?()
        tb.expectEqual(cancelCount, 1, "shouldHandle=false 时热键不取消")
        shouldHandle = true
        tb.expectEqual(backend.localHandler?(53), true, "本地 Esc 仍生效")
        tb.expectEqual(cancelCount, 2, "本地 Esc → 取消")

        monitor.stop()
        tb.expectEqual(backend.hotKeyUnregisterCount, 1, "stop 注销热键（保存面板 / 结束不吃 Esc）")
        tb.expectEqual(backend.removedTokens.count, 1, "stop 移除本地监听")
        tb.expectEqual(monitor.route, .inactive, "stop 后 route inactive")
        // 迟到热键回调不再取消
        backend.hotKeyHandler?()
        tb.expectEqual(cancelCount, 2, "stop 后迟到热键不取消")
        monitor.stop()
        tb.expectEqual(backend.hotKeyUnregisterCount, 1, "重复 stop 不重复注销热键")

        // 恢复（保存面板关闭）→ 再次注册
        monitor.start()
        tb.expectEqual(backend.hotKeyRegisterCount, 2, "重新 start 再次注册热键")
        tb.expectEqual(monitor.route, .localAndGlobalHotKey, "重新 start 恢复热键路线")
        backend.hotKeyHandler?()
        tb.expectEqual(cancelCount, 3, "重新 start 后热键 Esc 取消")
    }

    // ============================================================
    // MARK: - 5) 降级分支：全局监听装不上 → 热键；热键也失败 → 只剩本地；本地也失败
    // ============================================================

    do {
        // 已授权但全局监听返回 nil → 退热键兜底
        let backend = FakeEscapeBackend()
        backend.globalKeysAuthorized = true
        backend.globalMonitorInstallSucceeds = false
        var cancelCount = 0
        let monitor = LongCaptureEscapeMonitor(hooks: backend.hooks(),
                                               shouldHandle: { true },
                                               onEscape: { cancelCount += 1 })
        monitor.start()
        tb.expectEqual(monitor.route, .localAndGlobalHotKey, "全局监听装不上 → 退热键兜底")
        tb.expectEqual(backend.globalInstallCount, 1, "全局监听尝试 1 次")
        tb.expectEqual(backend.hotKeyRegisterCount, 1, "热键兜底注册 1 次")
        backend.hotKeyHandler?()
        tb.expectEqual(cancelCount, 1, "兜底热键能取消")
        monitor.stop()
        tb.expectEqual(backend.removedTokens.count, 1, "只移除本地监听 token")
        tb.expectEqual(backend.hotKeyUnregisterCount, 1, "注销热键")
    }

    do {
        // 未授权且热键注册失败 → 只剩本地
        let backend = FakeEscapeBackend()
        backend.hotKeyRegisterSucceeds = false
        var cancelCount = 0
        let monitor = LongCaptureEscapeMonitor(hooks: backend.hooks(),
                                               shouldHandle: { true },
                                               onEscape: { cancelCount += 1 })
        monitor.start()
        tb.expectEqual(monitor.route, .localOnly, "热键失败 → 只剩本地监听")
        tb.expectEqual(backend.localHandler?(53), true, "本地监听仍能取消")
        tb.expectEqual(cancelCount, 1, "本地 Esc 取消")
        monitor.stop()
        tb.expectEqual(backend.removedTokens.count, 1, "本地 token 移除")
        tb.expectEqual(backend.hotKeyUnregisterCount, 0, "没注册过热键不注销")
    }

    do {
        // 本地监听装不上，已授权全局监听可用
        let backend = FakeEscapeBackend()
        backend.globalKeysAuthorized = true
        backend.localInstallSucceeds = false
        var cancelCount = 0
        let monitor = LongCaptureEscapeMonitor(hooks: backend.hooks(),
                                               shouldHandle: { true },
                                               onEscape: { cancelCount += 1 })
        monitor.start()
        tb.expectEqual(monitor.route, .globalPassiveOnly, "本地装不上 → 只有全局旁听")
        backend.globalHandler?(53)
        tb.expectEqual(cancelCount, 1, "全局旁听 Esc 仍能取消")
        monitor.stop()
        tb.expectEqual(backend.removedTokens.count, 1, "移除全局 token")
        tb.expectEqual(backend.hotKeyRegisterCount, 0, "不需要热键")
    }

    do {
        // 本地监听装不上、未授权、热键可用 → 只有热键
        let backend = FakeEscapeBackend()
        backend.localInstallSucceeds = false
        var cancelCount = 0
        let monitor = LongCaptureEscapeMonitor(hooks: backend.hooks(),
                                               shouldHandle: { true },
                                               onEscape: { cancelCount += 1 })
        monitor.start()
        tb.expectEqual(monitor.route, .hotKeyOnly, "本地装不上 + 未授权 → 只有热键")
        backend.hotKeyHandler?()
        tb.expectEqual(cancelCount, 1, "热键 Esc 取消")
        monitor.stop()
        tb.expectEqual(backend.removedTokens.count, 0, "没有监听 token")
        tb.expectEqual(backend.hotKeyUnregisterCount, 1, "热键注销")
    }

    do {
        // 全部不可用
        let backend = FakeEscapeBackend()
        backend.localInstallSucceeds = false
        backend.hotKeyRegisterSucceeds = false
        var cancelCount = 0
        let monitor = LongCaptureEscapeMonitor(hooks: backend.hooks(),
                                               shouldHandle: { true },
                                               onEscape: { cancelCount += 1 })
        monitor.start()
        tb.expectEqual(monitor.route, .inactive, "全部不可用 → route inactive")
        tb.expect(monitor.isRunning, "装不上也标记运行中（重试 / stop 幂等）")
        monitor.stop()
        tb.expectEqual(monitor.route, .inactive, "stop 后仍 inactive")
        tb.expectEqual(cancelCount, 0, "没有入口不会误取消")
    }

    // ============================================================
    // MARK: - 6) 授权状态在两次启动之间变化
    // ============================================================

    do {
        let backend = FakeEscapeBackend()
        backend.globalKeysAuthorized = false
        var cancelCount = 0
        let monitor = LongCaptureEscapeMonitor(hooks: backend.hooks(),
                                               shouldHandle: { true },
                                               onEscape: { cancelCount += 1 })
        monitor.start()
        tb.expectEqual(monitor.route, .localAndGlobalHotKey, "第一次未授权 → 热键")
        monitor.stop()
        backend.globalKeysAuthorized = true
        monitor.start()
        tb.expectEqual(monitor.route, .localAndGlobalPassive, "拿到授权后 → 全局旁听")
        tb.expectEqual(backend.hotKeyRegisterCount, 1, "拿到授权后不再注册热键")
        tb.expectEqual(backend.hotKeyUnregisterCount, 1, "之前的热键已注销")
        tb.expectEqual(backend.globalInstallCount, 1, "全局监听装 1 次")
        backend.globalHandler?(53)
        tb.expectEqual(cancelCount, 1, "全局旁听 Esc 取消")
        monitor.stop()

        backend.globalKeysAuthorized = false
        monitor.start()
        tb.expectEqual(monitor.route, .localAndGlobalHotKey, "授权不可用后又退回热键")
        tb.expectEqual(backend.hotKeyRegisterCount, 2, "热键重新注册")
        backend.hotKeyHandler?()
        tb.expectEqual(cancelCount, 2, "热键 Esc 取消")
        monitor.stop()
    }

    // ============================================================
    // MARK: - 7) 释放（deinit）也会摘监听 / 注销热键
    // ============================================================

    do {
        let backend = FakeEscapeBackend()
        backend.globalKeysAuthorized = true
        var monitor: LongCaptureEscapeMonitor? = LongCaptureEscapeMonitor(
            hooks: backend.hooks(), shouldHandle: { true }, onEscape: {})
        monitor?.start()
        tb.expectEqual(backend.liveTokens.count, 2, "deinit 前两个监听在")
        monitor = nil
        tb.expectEqual(backend.liveTokens.count, 0, "释放后监听全部移除")
        tb.expectEqual(backend.removedTokens.count, 2, "deinit 移除 2 个 token")
    }

    do {
        let backend = FakeEscapeBackend()
        backend.globalKeysAuthorized = false
        var monitor: LongCaptureEscapeMonitor? = LongCaptureEscapeMonitor(
            hooks: backend.hooks(), shouldHandle: { true }, onEscape: {})
        monitor?.start()
        tb.expectEqual(backend.hotKeyRegisterCount, 1, "deinit 前热键已注册")
        monitor = nil
        tb.expectEqual(backend.hotKeyUnregisterCount, 1, "释放后热键注销")
        tb.expectEqual(backend.liveTokens.count, 0, "释放后本地监听移除")
    }

    // ============================================================
    // MARK: - 8) 全阶段状态机：Esc → 取消 / 保存面板与已收尾不取消（被动路线）
    // ============================================================

    do {
        let backend = FakeEscapeBackend()
        backend.globalKeysAuthorized = true
        var state = EscapeStageStub()
        var cancelCount = 0
        let monitor = LongCaptureEscapeMonitor(
            hooks: backend.hooks(),
            shouldHandle: { state.shouldCancel },
            onEscape: { cancelCount += 1 }
        )
        monitor.start()

        // 阶段 1：启动等待首帧（含 helper 卡住 / 无响应）→ 本地或全局 Esc 都取消
        tb.expectEqual(state.stage, .waitingForFirstFrame, "初始阶段 waitingForFirstFrame")
        tb.expectEqual(backend.localHandler?(53), true, "等待首帧：本地 Esc 消费")
        tb.expectEqual(cancelCount, 1, "等待首帧：本地 Esc 取消会话")
        backend.globalHandler?(53)
        tb.expectEqual(cancelCount, 2, "等待首帧：全局 Esc 取消会话")

        // 阶段 2：首帧到达 / 滚动拼接中
        state.hasCanvas = true
        tb.expectEqual(state.stage, .capturing, "首帧后 capturing")
        backend.globalHandler?(53)
        tb.expectEqual(cancelCount, 3, "捕获中：全局 Esc 取消会话")

        // 阶段 3：点「完成 / 贴图 / 保存…」导出画布中
        state.isExporting = true
        tb.expectEqual(state.stage, .exporting, "导出中 exporting")
        tb.expectEqual(backend.localHandler?(53), true, "导出中：本地 Esc 消费")
        tb.expectEqual(cancelCount, 4, "导出中：本地 Esc 取消会话")
        backend.globalHandler?(53)
        tb.expectEqual(cancelCount, 5, "导出中：全局 Esc 也取消会话")

        // 阶段 4：保存面板打开（isPaused，且导出标记此时仍为真）→ Esc 归保存面板
        state.isPaused = true
        tb.expectEqual(state.stage, .savePanel, "保存面板打开 savePanel（暂停优先于导出）")
        tb.expectEqual(backend.localHandler?(53), false, "保存面板：本地 Esc 不消费（放行给面板）")
        backend.globalHandler?(53)
        tb.expectEqual(cancelCount, 5, "保存面板：Esc 不取消会话（留给 NSSavePanel）")

        // 阶段 5：保存面板取消 → 回到捕获
        state.isPaused = false
        state.isExporting = false
        tb.expectEqual(state.stage, .capturing, "关掉保存面板 → 回到 capturing")
        backend.globalHandler?(53)
        tb.expectEqual(cancelCount, 6, "回到捕获后 Esc 再次取消")

        // 阶段 6：已收尾（完成 / 取消 / helper 出错）
        state.isFinished = true
        tb.expectEqual(state.stage, .finished, "收尾后 finished")
        tb.expectEqual(backend.localHandler?(53), false, "已收尾：本地 Esc 不消费")
        backend.globalHandler?(53)
        tb.expectEqual(cancelCount, 6, "已收尾后 Esc 不再取消")
    }

    // ============================================================
    // MARK: - 9) 全阶段状态机：未授权（会话级热键兜底）
    // ============================================================

    do {
        let backend = FakeEscapeBackend()
        backend.globalKeysAuthorized = false
        var state = EscapeStageStub()
        var cancelCount = 0
        let monitor = LongCaptureEscapeMonitor(
            hooks: backend.hooks(),
            shouldHandle: { state.shouldCancel },
            onEscape: { cancelCount += 1 }
        )
        monitor.start()
        tb.expectEqual(monitor.route, .localAndGlobalHotKey, "未授权 → 热键兜底路线")

        backend.hotKeyHandler?()
        tb.expectEqual(cancelCount, 1, "等待首帧：热键 Esc 取消会话")
        state.hasCanvas = true
        backend.hotKeyHandler?()
        tb.expectEqual(cancelCount, 2, "捕获中：热键 Esc 取消会话")
        state.isExporting = true
        backend.hotKeyHandler?()
        tb.expectEqual(cancelCount, 3, "导出中：热键 Esc 取消会话")
        state.isPaused = true
        backend.hotKeyHandler?()
        tb.expectEqual(cancelCount, 3, "保存面板：热键 Esc 不取消会话（控制器此时会 stop 注销热键）")
        monitor.stop()
        tb.expectEqual(backend.hotKeyUnregisterCount, 1, "进入保存面板时控制器 stop → 热键已注销")
        state.isPaused = false
        state.isExporting = false
        monitor.start()
        tb.expectEqual(backend.hotKeyRegisterCount, 2, "保存面板关闭 → 重新注册热键")
        backend.hotKeyHandler?()
        tb.expectEqual(cancelCount, 4, "保存面板关闭后热键 Esc 再次取消")
        state.isFinished = true
        backend.hotKeyHandler?()
        tb.expectEqual(cancelCount, 4, "已收尾后热键 Esc 不取消")
        monitor.stop()
        tb.expectEqual(backend.hotKeyUnregisterCount, 2, "结束时热键注销")
    }

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if tb.failures == 0 {
        print("✅ 长截图 Esc 取消 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 长截图 Esc 取消 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
