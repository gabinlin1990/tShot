import Foundation

private let tb = TestBed("PermissionResumeTests.swift")

// 「授权后自动继续」单测：偏好默认值 / 版本化快照回退、等待状态机（arm / 未授权保留 / 授权消费一次 / 取消 / 超时丢弃）

func runPermissionResumeTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: - 偏好：默认开启，版本化快照写入 / 读回 / 损坏回退
    // ============================================================

    let suiteName = "tShot.tests.permissionResume.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        tb.expect(false, "测试用 UserDefaults suite 创建失败")
        print("❌ PermissionResume \(tb.failures)/\(tb.checks) 项断言失败")
        return tb.failures
    }
    defaults.removePersistentDomain(forName: suiteName)
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let key = PermissionResumePreferencesStore.persistenceKey
    tb.expectEqual(key, "tShot.permissionResume.preferences.v1", "持久化键名固定")
    tb.expect(PermissionResumePreferences().autoContinueAfterGrant, "默认开启授权后自动继续")
    tb.expect(PermissionResumePreferencesStore.load(defaults: defaults).autoContinueAfterGrant,
              "没写过设置时默认开启")

    PermissionResumePreferencesStore.save(PermissionResumePreferences(autoContinueAfterGrant: false),
                                          defaults: defaults)
    tb.expect(!PermissionResumePreferencesStore.load(defaults: defaults).autoContinueAfterGrant,
              "关掉后读回 false")
    PermissionResumePreferencesStore.save(PermissionResumePreferences(autoContinueAfterGrant: true),
                                          defaults: defaults)
    tb.expect(PermissionResumePreferencesStore.load(defaults: defaults).autoContinueAfterGrant,
              "重新打开后读回 true")

    // 损坏 / 未知版本 / 无数据 → 一律回退默认开启
    defaults.set(Data("not json".utf8), forKey: key)
    tb.expect(PermissionResumePreferencesStore.load(defaults: defaults).autoContinueAfterGrant,
              "损坏快照回退默认开启")
    defaults.set(Data(#"{"version":99,"autoContinueAfterGrant":false}"#.utf8), forKey: key)
    tb.expect(PermissionResumePreferencesStore.load(defaults: defaults).autoContinueAfterGrant,
              "未知版本快照回退默认开启")
    tb.expect(PermissionResumePreferencesStore.preferences(from: nil).autoContinueAfterGrant,
              "无数据回退默认开启")

    // ============================================================
    // MARK: - 等待状态机
    // ============================================================

    let t0 = Date(timeIntervalSince1970: 1_000)
    var state = PermissionResumeState()
    tb.expect(!state.hasPending, "初始没有等待")
    tb.expect(state.consumeIfGranted(granted: true, at: t0) == nil, "没有等待时授权也不会返回动作")

    state.arm(.capture, at: t0)
    tb.expect(state.hasPending, "arm 后有等待")
    tb.expectEqual(state.pending, .capture, "记下被挡的操作")
    tb.expectEqual(state.armedAt, t0, "记下 armedAt")
    tb.expect(state.consumeIfGranted(granted: false, at: t0.addingTimeInterval(1)) == nil, "还没授权不消费")
    tb.expect(state.hasPending, "没授权时继续等")

    tb.expectEqual(state.consumeIfGranted(granted: true, at: t0.addingTimeInterval(2)), .capture,
                  "授权后返回原操作")
    tb.expect(!state.hasPending, "消费后清空")
    tb.expect(state.consumeIfGranted(granted: true, at: t0.addingTimeInterval(3)) == nil, "只恢复一次")

    // 取消（用户点了「稍后」/ 别的入口已正常开始）
    state.arm(.recording, at: t0)
    state.cancel()
    tb.expect(!state.hasPending, "cancel 清空等待")
    tb.expect(state.consumeIfGranted(granted: true, at: t0.addingTimeInterval(1)) == nil, "取消后授权也不恢复")

    // 等待期间又触发了另一个入口：覆盖旧操作
    state.arm(.capture, at: t0)
    state.arm(.colorPicker, at: t0.addingTimeInterval(1))
    tb.expectEqual(state.pending, .colorPicker, "再次 arm 覆盖旧操作")
    tb.expectEqual(state.consumeIfGranted(granted: true, at: t0.addingTimeInterval(2)), .colorPicker,
                  "恢复最新被挡的操作")

    // 超时：恰好到时限仍恢复；超过时限丢弃，不会很久以后突然自动开遮罩
    let timeout = PermissionResumeState.timeout
    tb.expectEqual(timeout, 300, "等待时限 300 秒")
    state.arm(.ocr, at: t0)
    tb.expectEqual(state.consumeIfGranted(granted: true, at: t0.addingTimeInterval(timeout)), .ocr,
                  "恰好到时限仍恢复")
    state.arm(.ocr, at: t0)
    tb.expect(state.consumeIfGranted(granted: true, at: t0.addingTimeInterval(timeout + 0.01)) == nil,
              "超过时限不恢复")
    tb.expect(!state.hasPending, "超时丢弃等待")
    state.arm(.ocr, at: t0)
    tb.expect(!state.expireIfNeeded(at: t0.addingTimeInterval(timeout)), "未超时 expireIfNeeded 返回 false")
    tb.expect(state.hasPending, "未超时仍等待")
    tb.expect(state.expireIfNeeded(at: t0.addingTimeInterval(timeout + 1)), "超时 expireIfNeeded 返回 true")
    tb.expect(!state.hasPending, "expireIfNeeded 清掉等待")

    // 动作 rawValue 固定（用于日志 / 诊断）
    tb.expectEqual(PermissionResumeAction.capture.rawValue, "capture", "动作 rawValue 固定")
    tb.expectEqual(PermissionResumeAction.ocr.rawValue, "ocr", "动作 rawValue 固定")
    tb.expectEqual(PermissionResumeAction.fullScreenCapture.rawValue, "fullScreenCapture", "动作 rawValue 固定")
    tb.expectEqual(PermissionResumeAction.windowCapture.rawValue, "windowCapture", "动作 rawValue 固定")
    tb.expectEqual(PermissionResumeAction.repeatLastSelection.rawValue, "repeatLastSelection", "动作 rawValue 固定")
    tb.expectEqual(PermissionResumeAction.recording.rawValue, "recording", "动作 rawValue 固定")
    tb.expectEqual(PermissionResumeAction.fullScreenRecording.rawValue, "fullScreenRecording", "全屏录屏动作 rawValue 固定")
    tb.expectEqual(PermissionResumeAction.windowRecording.rawValue, "windowRecording", "窗口录屏动作 rawValue 固定")
    tb.expectEqual(PermissionResumeAction.colorPicker.rawValue, "colorPicker", "动作 rawValue 固定")

    if tb.failures == 0 {
        print("✅ PermissionResume \(tb.checks) 项断言全部通过")
    } else {
        print("❌ PermissionResume \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
