import Cocoa
import Carbon.HIToolbox

private let tb = TestBed("HotKeyRecordingTests.swift")

// 全局热键录制互斥（HotKeyRecordingArbiter）+ 注册失败回滚（HotKeyApply）单测

/// 模拟 HotKeyRecorderView 的录制状态机：begin 先登记全局唯一录制者再开始监听，
/// cancel / end 先清自己的录制状态再调 arbiter.end（与真实视图的调用顺序一致）
private final class FakeRecorder: HotKeyRecordingCancellable {
    private let arbiter: HotKeyRecordingArbiter
    private(set) var isRecording = false
    private(set) var cancelCount = 0

    init(arbiter: HotKeyRecordingArbiter) {
        self.arbiter = arbiter
    }

    func begin() {
        guard !isRecording else { return }
        arbiter.begin(self)
        isRecording = true
    }

    /// 模拟 HotKeyRecorderView.cancelRecording → endRecording → arbiter.end
    func cancelRecording() {
        cancelCount += 1
        end()
    }

    func end() {
        guard isRecording else { return }
        isRecording = false
        arbiter.end(self)
    }
}

func runHotKeyRecordingArbiterTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: - 1) 单个录制者：begin 登记 / end 清空
    // ============================================================

    do {
        let arbiter = HotKeyRecordingArbiter()
        let a = FakeRecorder(arbiter: arbiter)
        tb.expect(arbiter.active == nil, "初始没有录制者")
        tb.expect(!arbiter.end(a), "没在录时 end 无效")

        a.begin()
        tb.expect(arbiter.active === a, "begin 后 active = A")
        tb.expect(a.isRecording, "A 在录")
        tb.expectEqual(a.cancelCount, 0, "自己 begin 不会被取消")

        a.end()
        tb.expect(arbiter.active == nil, "A 自己 end 后清空")
        tb.expect(!a.isRecording, "A 已停止录制")
    }

    // ============================================================
    // MARK: - 2) 互斥：开始新录制前先取消旧的（同一时刻只剩一个录制者）
    // ============================================================

    do {
        let arbiter = HotKeyRecordingArbiter()
        let a = FakeRecorder(arbiter: arbiter)
        let b = FakeRecorder(arbiter: arbiter)
        a.begin()
        b.begin()
        tb.expectEqual(a.cancelCount, 1, "B 开始录制 → 旧录制者 A 被取消一次")
        tb.expect(!a.isRecording, "A 停止录制（不再是录制状态）")
        tb.expect(b.isRecording, "B 在录")
        tb.expect(arbiter.active === b, "当前录制者 = B（旧录制者取消时不会把它清掉）")
        let recordingCount = [a, b].filter(\.isRecording).count
        tb.expectEqual(recordingCount, 1, "同一时刻只有一个录制框在录")

        // 被顶替的旧录制者再调 end 不会把新的录制者清掉（stale end）
        a.end()
        tb.expect(arbiter.active === b, "被顶替的 A 调 end 不影响 B")
        // 直接对 arbiter 调 end(old) 也一样
        tb.expect(!arbiter.end(a), "非当前录制者 end 返回 false")
        tb.expect(arbiter.active === b, "非当前录制者 end 后 active 仍是 B")
        tb.expect(arbiter.end(b), "当前录制者 end 返回 true")
        tb.expect(arbiter.active == nil, "B 结束后没有录制者")
    }

    // ============================================================
    // MARK: - 3) 连续点开多个录制框：只留最后一个在录
    // ============================================================

    do {
        let arbiter = HotKeyRecordingArbiter()
        let recs = (0..<4).map { _ in FakeRecorder(arbiter: arbiter) }
        for r in recs { r.begin() }
        for r in recs.dropLast() {
            tb.expectEqual(r.cancelCount, 1, "旧录制框各被取消一次")
            tb.expect(!r.isRecording, "旧录制框已停止")
        }
        tb.expect(recs[3].isRecording, "最后一个录制框在录")
        tb.expectEqual(recs[3].cancelCount, 0, "最后一个录制框没被取消")
        tb.expect(arbiter.active === recs[3], "active = 最后一个录制框")
        tb.expectEqual(recs.filter(\.isRecording).count, 1, "只剩一个录制者在录")
    }

    // ============================================================
    // MARK: - 4) 同一录制者重复 begin / 取消后可重新开始
    // ============================================================

    do {
        let arbiter = HotKeyRecordingArbiter()
        let a = FakeRecorder(arbiter: arbiter)
        let b = FakeRecorder(arbiter: arbiter)
        tb.expect(arbiter.begin(a) == nil, "没有旧录制者时 begin 返回 nil")
        tb.expect(arbiter.begin(a) == nil, "自己是当前录制者时 begin 不取消自己")
        tb.expectEqual(a.cancelCount, 0, "重复 begin 不取消自己")
        tb.expect(arbiter.active === a, "active 仍是 A")

        tb.expect(arbiter.begin(b) === a, "B 顶替 A：begin 返回被取消的旧录制者 A")
        a.begin()   // A 被取消后重新点开
        tb.expect(a.isRecording, "被取消的 A 可以重新开始录制")
        tb.expectEqual(b.cancelCount, 1, "A 重新开始时 B 被取消")
        tb.expect(arbiter.active === a, "active 回到 A")
    }

    // ============================================================
    // MARK: - 5) 失焦取消（cancelRecording）后会清掉当前录制者
    // ============================================================

    do {
        let arbiter = HotKeyRecordingArbiter()
        let a = FakeRecorder(arbiter: arbiter)
        a.begin()
        a.cancelRecording()   // 窗口失焦 / 切页 / 关窗 → 控制器对每个录制框调 cancelRecording
        tb.expect(!a.isRecording, "cancelRecording 后不再录制")
        tb.expect(arbiter.active == nil, "cancelRecording 后没有录制者（全局热键可恢复）")
        a.cancelRecording()   // 幂等：没在录时再取消不会重复 end
        tb.expectEqual(a.cancelCount, 2, "cancelRecording 可重复调用")
        tb.expect(arbiter.active == nil, "重复 cancelRecording 后仍没有录制者")
    }

    // ============================================================
    // MARK: - 6) 弱引用：录制框释放后 active 自动变 nil；单例可用
    // ============================================================

    do {
        let arbiter = HotKeyRecordingArbiter()
        var a: FakeRecorder? = FakeRecorder(arbiter: arbiter)
        a?.begin()
        tb.expect(arbiter.active === a, "A 在录")
        a = nil
        tb.expect(arbiter.active == nil, "录制框释放后 active 自动为 nil（弱引用）")
        tb.expect(HotKeyRecordingArbiter.shared === HotKeyRecordingArbiter.shared, "shared 是单例")
    }

    if tb.failures == 0 {
        print("✅ 热键录制互斥仲裁 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 热键录制互斥仲裁 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}

// ============================================================
// MARK: - 热键注册失败回滚（HotKeyApply）
// ============================================================

func runHotKeyApplyTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let old = HotKeyConfig(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(optionKey | cmdKey))
    let candidate = HotKeyConfig(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(controlKey | shiftKey))
    let occupiedStatus: Int32 = -9878

    // ============================================================
    // MARK: 1) 注册成功：采纳新配置、只注册候选、允许落盘
    // ============================================================

    do {
        var log: [HotKeyConfig] = []
        let outcome = HotKeyApply.apply(candidate: candidate, current: old) { cfg in
            log.append(cfg)
            return .registered
        }
        tb.expectEqual(outcome.config, candidate, "成功：最终配置 = 候选")
        tb.expectEqual(outcome.result, .registered, "成功：结果 = registered")
        tb.expect(!outcome.rolledBack, "成功：没有回滚")
        tb.expect(outcome.shouldPersist, "成功：允许落盘")
        tb.expectEqual(log, [candidate], "成功：只注册了候选一次")
    }

    // ============================================================
    // MARK: 2) 注册失败（被别的 App 占用）：回滚原配置并重新注册旧键、不落盘
    // ============================================================

    do {
        var log: [HotKeyConfig] = []
        let outcome = HotKeyApply.apply(candidate: candidate, current: old) { cfg in
            log.append(cfg)
            return cfg == candidate ? .failed(occupiedStatus) : .registered
        }
        tb.expectEqual(outcome.config, old, "失败：回滚到原配置")
        tb.expectEqual(outcome.result, .failed(occupiedStatus), "失败：结果带上 OSStatus")
        tb.expect(outcome.rolledBack, "失败：标记已回滚")
        tb.expect(!outcome.shouldPersist, "失败：不允许落盘")
        tb.expectEqual(log, [candidate, old], "失败：先试候选，再把旧键装回去")
        tb.expect(outcome.result != .registered, "失败：结果不是 registered")
    }

    // ============================================================
    // MARK: 3) 注册成功后再失败（回到默认键也被占用）同样回滚，旧键只重装一次
    // ============================================================

    do {
        var log: [HotKeyConfig] = []
        let outcome = HotKeyApply.apply(candidate: candidate, current: old) { cfg in
            log.append(cfg)
            return cfg == candidate ? .failed(occupiedStatus) : .registered
        }
        tb.expectEqual(log.filter { $0 == old }.count, 1, "回滚只重新注册旧键一次")
        tb.expectEqual(outcome.config, old, "回滚后配置为旧值")
    }

    // ============================================================
    // MARK: 4) 候选与原值相同且失败：不重复注册、不回滚、不落盘
    // ============================================================

    do {
        var log: [HotKeyConfig] = []
        let outcome = HotKeyApply.apply(candidate: old, current: old) { cfg in
            log.append(cfg)
            return .failed(occupiedStatus)
        }
        tb.expectEqual(log, [old], "原值重录失败：只尝试一次")
        tb.expect(!outcome.rolledBack, "原值重录失败：无需回滚")
        tb.expectEqual(outcome.result, .failed(occupiedStatus), "原值重录失败：返回失败")
        tb.expect(!outcome.shouldPersist, "原值重录失败：不落盘")
        tb.expectEqual(outcome.config, old, "原值重录失败：配置不变")
    }

    // ============================================================
    // MARK: 5) 配置不合规：不碰注册、不落盘、保持原配置
    // ============================================================

    do {
        let invalidNoModifier = HotKeyConfig(keyCode: UInt32(kVK_ANSI_S), modifiers: 0)
        let invalidShiftOnly = HotKeyConfig(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(shiftKey))
        let invalidKey = HotKeyConfig(keyCode: 200, modifiers: UInt32(cmdKey))
        for invalid in [invalidNoModifier, invalidShiftOnly, invalidKey] {
            var log: [HotKeyConfig] = []
            let outcome = HotKeyApply.apply(candidate: invalid, current: old) { cfg in
                log.append(cfg)
                return .registered
            }
            tb.expect(log.isEmpty, "不合规候选（\(invalid.displayString)）：不调用注册")
            tb.expectEqual(outcome.result, .invalidConfig, "不合规候选：结果 = invalidConfig")
            tb.expect(!outcome.rolledBack, "不合规候选：不回滚")
            tb.expect(!outcome.shouldPersist, "不合规候选：不落盘")
            tb.expectEqual(outcome.config, old, "不合规候选：配置保持原值")
        }
        tb.expect(!HotKeyRegistrationResult.invalidConfig.isRegistered, "invalidConfig 不是注册成功")
        tb.expect(!HotKeyRegistrationResult.failed(1).isRegistered, "failed 不是注册成功")
        tb.expect(HotKeyRegistrationResult.registered.isRegistered, "registered 是注册成功")
    }

    // ============================================================
    // MARK: 6) 失败提示文案：L10n（中 / 英）带快捷键显示串、不含未替换占位符
    // ============================================================

    do {
        let previousLanguage = L10n.language
        L10n.language = .simplifiedChinese
        let zh = HotKeyApply.failureMessage(for: candidate)
        tb.expect(zh.contains(candidate.displayString), "中文提示包含候选快捷键显示串")
        tb.expect(zh.contains("注册失败"), "中文提示说明注册失败")
        tb.expect(!zh.contains("%@"), "中文提示占位符已替换")
        tb.expect(zh.contains("已恢复原快捷键"), "中文提示说明已恢复原快捷键")

        L10n.language = .english
        let en = HotKeyApply.failureMessage(for: candidate)
        tb.expect(en.contains(candidate.displayString), "英文提示包含候选快捷键显示串")
        tb.expect(en.contains("Couldn't register"), "英文提示说明注册失败")
        tb.expect(!en.contains("%@"), "英文提示占位符已替换")
        tb.expect(en.contains("Previous shortcut restored"), "英文提示说明已恢复原快捷键")
        tb.expect(zh != en, "中英文案不同")

        L10n.language = previousLanguage
    }

    // ============================================================
    // MARK: 7) 回滚注册结果不再被忽略：Outcome.rollbackResult / rollbackFailed
    // ============================================================

    do {
        // 回滚成功：带回 registered，rollbackFailed = false
        let okRollback = HotKeyApply.apply(candidate: candidate, current: old) { cfg in
            cfg == candidate ? .failed(occupiedStatus) : .registered
        }
        tb.expectEqual(okRollback.rollbackResult, .registered, "回滚成功：rollbackResult = registered")
        tb.expect(!okRollback.rollbackFailed, "回滚成功：rollbackFailed = false")

        // 回滚也失败：rollbackResult 带回失败 OSStatus，rollbackFailed = true（不再静默）
        let badRollback = HotKeyApply.apply(candidate: candidate, current: old) { cfg in
            cfg == candidate ? .failed(occupiedStatus) : .failed(-50)
        }
        tb.expectEqual(badRollback.rollbackResult, .failed(-50), "回滚失败：rollbackResult 保留失败状态")
        tb.expect(badRollback.rolledBack, "回滚失败：仍标记尝试过回滚")
        tb.expect(badRollback.rollbackFailed, "回滚失败：rollbackFailed = true")
        tb.expectEqual(badRollback.config, old, "回滚失败：生效配置仍是旧值")

        // 成功 / 未回滚：rollbackResult = nil，rollbackFailed = false
        let successOutcome = HotKeyApply.apply(candidate: candidate, current: old) { _ in .registered }
        tb.expectEqual(successOutcome.rollbackResult, nil, "成功：没有回滚注册结果")
        tb.expect(!successOutcome.rollbackFailed, "成功：rollbackFailed = false")
        let sameConfigFailed = HotKeyApply.apply(candidate: old, current: old) { _ in .failed(occupiedStatus) }
        tb.expectEqual(sameConfigFailed.rollbackResult, nil, "同值失败：未回滚，没有 rollbackResult")
        tb.expect(!sameConfigFailed.rollbackFailed, "同值失败：rollbackFailed = false")

        // 回滚失败文案：明确说「原快捷键也未能重新注册」，不再谎称「已恢复原快捷键」
        let previousLanguage = L10n.language
        L10n.language = .simplifiedChinese
        let zhBad = HotKeyApply.failureMessage(for: candidate, rollbackFailed: true)
        tb.expect(zhBad.contains("原快捷键也未能重新注册"), "中文回滚失败文案明示原快捷键未恢复")
        tb.expect(!zhBad.contains("已恢复原快捷键"), "中文回滚失败文案不再说已恢复")
        tb.expect(zhBad.contains(candidate.displayString), "中文回滚失败文案带候选快捷键")
        tb.expect(!zhBad.contains("%@"), "中文回滚失败文案占位符已替换")
        let zhOk = HotKeyApply.failureMessage(for: candidate)
        tb.expect(zhOk.contains("已恢复原快捷键"), "未传 rollbackFailed 时保持原文案")
        L10n.language = .english
        let enBad = HotKeyApply.failureMessage(for: candidate, rollbackFailed: true)
        tb.expect(enBad.contains("couldn't be restored either"), "英文回滚失败文案明示原快捷键未恢复")
        tb.expect(!enBad.contains("Previous shortcut restored"), "英文回滚失败文案不再说已恢复")
        L10n.language = previousLanguage

        // HotKeyApplyFailure 携带回滚状态
        let failure = HotKeyApplyFailure(message: zhBad, rollbackFailed: true)
        tb.expect(failure.rollbackFailed && failure.message == zhBad, "HotKeyApplyFailure 保留文案与回滚状态")
    }

    // ============================================================
    // MARK: 8) Carbon 热键事件校验：signature + id 都要一致
    // ============================================================

    do {
        let sig = HotKeyEventMatch.signature
        tb.expectEqual(sig, 0x74536874, "签名 = 'tSht'")
        tb.expect(HotKeyEventMatch.matches(signature: sig, id: 3, expectedSignature: sig, expectedID: 3),
                  "signature + id 一致 → 认领")
        tb.expect(!HotKeyEventMatch.matches(signature: sig, id: 4, expectedSignature: sig, expectedID: 3),
                  "同签名不同 id → 不认领（别的 HotKeyCenter）")
        tb.expect(!HotKeyEventMatch.matches(signature: 0x12345678, id: 3, expectedSignature: sig, expectedID: 3),
                  "同 id 不同签名 → 不认领（防串号）")
        tb.expect(!HotKeyEventMatch.matches(signature: 0, id: 0, expectedSignature: sig, expectedID: 3),
                  "签名和 id 都不一致 → 不认领")
    }

    // ============================================================
    // MARK: 9) 热键暂停状态机：helper 暂停期间退出 → 自动恢复；正常退出不在动热键
    // ============================================================

    do {
        var state = HotKeySuspensionState()
        tb.expect(!state.isSuspended, "初始未暂停")
        tb.expectEqual(state.helperDidExit(), .none, "未暂停时 helper 退出：不动热键（正常退出路径不变）")
        tb.expectEqual(state.setSuspended(false), .none, "未暂停时重复 false：不动热键")
        tb.expectEqual(state.setSuspended(true), .suspendAll, "helper 开始录新快捷键 → 暂停全部热键")
        tb.expectEqual(state.setSuspended(true), .none, "暂停中重复 true：不重复 suspend")
        tb.expectEqual(state.setSuspended(false), .resumeAll, "录完 → 恢复全部热键")
        tb.expect(!state.isSuspended, "恢复后状态复位")
        tb.expectEqual(state.setSuspended(false), .none, "恢复后重复 false：不重复注册")

        // 关键场景：暂停期间 helper 崩溃 / 被杀 → onExit 必须触发恢复
        tb.expectEqual(state.setSuspended(true), .suspendAll, "再次开始录制：暂停")
        tb.expectEqual(state.helperDidExit(), .resumeAll, "暂停期间 helper 退出 → 自动恢复全部热键")
        tb.expect(!state.isSuspended, "自动恢复后状态复位")
        tb.expectEqual(state.helperDidExit(), .none, "恢复后再来一次退出通知：不重复注册")
        // 恢复后还能正常再暂停 / 恢复（重新拉起 helper 录键）
        tb.expectEqual(state.setSuspended(true), .suspendAll, "恢复后可再次暂停")
        tb.expectEqual(state.setSuspended(false), .resumeAll, "恢复后可再次恢复")
    }

    if tb.failures == 0 {
        print("✅ 热键注册失败回滚 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 热键注册失败回滚 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
