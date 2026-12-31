import Cocoa
import Foundation
import os

private let uiHelperHostLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "UIHelperHost")

/// 主进程侧的 ui-helper 接线：设置窗 / 历史窗 / 首次引导 / OCR 结果面板都跑在 `--ui-helper` 子进程里，
/// 这里只保留「状态 owner」的部分——应用热键、改状态栏 / 语言、暂存删除 / 贴图 / 编辑器 / OCR 识别、
/// 开机自启、检查更新，以及把主进程的暂存变化转给 helper 刷新历史窗。
///
/// 窗口本身的开关走 `UIHelperClient` 的 `openSettings` / `openHistory` / `openGuide` /
/// `showOCRResult`；helper 的 `windowOpened` / `windowClosed` 事件只在 `uiHelperWindowState` 里留一份镜像。
extension AppDelegate {
    /// 接线 ui-helper 客户端（applicationDidFinishLaunching 里调一次）
    func setupUIHelper() {
        let client = UIHelperClient.shared
        client.onEvent = { [weak self] message -> UIHelperReply? in
            guard let self else { return nil }
            return self.handleUIHelperEvent(message)
        }
        client.onExit = { [weak self] in
            guard let self else { return }
            self.uiHelperWindowState.reset()
            // helper 若是在「录制新快捷键、全局热键被暂停」期间崩溃 / 被杀，主进程必须自己恢复热键：
            // 下次开窗时录制框并不在录制，不会补发 setHotKeysSuspended(false)
            self.recoverHotKeysAfterUIHelperExit()
            uiHelperHostLogger.info("ui-helper 已退出（下次开窗时重新拉起）")
        }
        // 结果面板的连续识别 / 重选区域：回到 OCR 选区模式（收遮罩重新抓屏 → 框选 → 自动识别）
        MainActor.assumeIsolated {
            OCRSelectionService.shared.onContinue = { [weak self] in
                self?.captureFlow.resumeOCRSelection()
            }
        }
        // 暂存变化（新截图入库 / 删除 / 清空 / 预算清理）：转给 helper，让它开着的历史窗刷新
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(shelfDidChangeForwardToUIHelper),
                                               name: ShelfStore.didChangeNotification,
                                               object: nil)
    }

    @objc func shelfDidChangeForwardToUIHelper() {
        UIHelperClient.shared.notifyShelfChanged()
    }

    // MARK: - helper 事件 → 主进程动作

    /// helper 发回的事件：需要回应的返回 `UIHelperReply`（客户端自动包成 `response`），其余返回 nil
    func handleUIHelperEvent(_ message: UIHelperMessage) -> UIHelperReply? {
        guard let event = message.event else { return nil }
        switch event {
        case .windowOpened:
            if let window = message.window { uiHelperWindowState.markOpened(window) }
            return nil
        case .windowClosed:
            if let window = message.window { uiHelperWindowState.markClosed(window) }
            return nil
        case .applyHotKey:
            guard let slot = message.slot.flatMap(HotKeySlot.init(rawValue:)), let config = message.hotKey else {
                return UIHelperReply(ok: false, message: nil)
            }
            let failure = applyHotKey(config, slot: slot)
            return UIHelperReply(ok: failure == nil, message: failure?.message,
                                 rollbackFailed: failure?.rollbackFailed)
        case .setHotKeysSuspended:
            setAllHotKeysSuspended(message.stateOn ?? false)
            return nil
        case .resetToolStyles:
            resetToolStyles()
            return nil
#if !TSHOT_STORE
        case .checkForUpdates:
            // 事件都在主线程回调；UpdaterController / OCRSelectionService 是 @MainActor，按主线程隔离断言进入
            MainActor.assumeIsolated { UpdateSupport.checkForUpdates() }
            return nil
#endif
        case .statusBarVisibilityChanged:
            // helper 写的是同一个 UserDefaults 域的开关：主进程按最新值重设状态栏图标
            statusBarVisibilityDidChange()
            return nil
        case .languageChanged:
            // 触发主进程里观察 L10n.didChangeNotification 的那些（菜单文案等）
            NotificationCenter.default.post(name: L10n.didChangeNotification, object: nil)
            return nil
        case .appearanceChanged:
            // 设置窗改了外观（ui-helper 已写入共享设置）：主进程应用深浅 + 重画浮层，再转告贴图 / 录屏 helper
            AppearanceSync.applyAndRedraw()
            PinManager.shared.appearanceDidChange()
            recordingFlow.appearanceDidChange()
            return nil
        case .enforceSourceBudget:
            _ = ShelfStore().enforceSourceBudget()
            return nil
        case .cancelPermissionResume:
            PermissionResumeCenter.shared.cancel()
            return nil
        case .deleteShelfEntry:
            guard let id = message.entryID else { return UIHelperReply(ok: false) }
            return UIHelperReply(ok: ShelfStore().remove(id: id))
        case .editShelfEntry:
            openShelfEditor(entryID: message.entryID)
            return nil
        case .ocrShelfEntry:
            recognizeShelfEntry(entryID: message.entryID, windowFrame: UIHelperMessage.rect(from: message.frame))
            return nil
        case .pinShelfEntry:
            pinShelfEntry(entryID: message.entryID)
            return nil
        case .revealShelfEntry:
            revealShelfEntry(entryID: message.entryID)
            return nil
        case .ocrRefine:
            if let session = message.session {
                MainActor.assumeIsolated { OCRSelectionService.shared.handleRefineRequest(session: session) }
            }
            return nil
        case .ocrCancel:
            if let session = message.session {
                MainActor.assumeIsolated { OCRSelectionService.shared.handleCancelRequest(session: session) }
            }
            return nil
        case .ocrContinue:
            if let session = message.session {
                MainActor.assumeIsolated { OCRSelectionService.shared.handleContinueRequest(session: session) }
            }
            return nil
        case .ocrEngage:
            if let session = message.session {
                MainActor.assumeIsolated {
                    OCRSelectionService.shared.handleEngageRequest(session: session,
                                                                  engagement: message.engagement)
                }
            }
            return nil
        case .ocrReselect:
            MainActor.assumeIsolated { OCRSelectionService.shared.handleReselectRequest(session: message.session) }
            return nil
        case .ocrRecapture:
            if let session = message.session {
                MainActor.assumeIsolated { OCRSelectionService.shared.handleRecaptureRequest(session: session) }
            }
            return nil
        case .ocrPanelClosed:
            if let session = message.session {
                MainActor.assumeIsolated { OCRSelectionService.shared.handlePanelClosed(session: session) }
            }
            return nil
        case .requestQuit:
            // helper 窗口里按的 ⌘Q：走主进程正常的退出确认 / 收尾（applicationShouldTerminate → applicationWillTerminate）
            DispatchQueue.main.async {
                MainActor.assumeIsolated { NSApp.terminate(nil) }
            }
            return nil
        case .setLaunchAtLogin:
            return handleLaunchAtLogin(desired: message.stateOn)
        case .response:
            return nil
        }
    }

    /// 应用新全局热键（按槽位分发到原来的 apply*HotKey）：nil = 成功，非 nil = 失败提示（含回滚是否失败）
    func applyHotKey(_ config: HotKeyConfig, slot: HotKeySlot) -> HotKeyApplyFailure? {
        switch slot {
        case .capture: return applyHotKey(config)
        case .fullScreen: return applyFullScreenHotKey(config)
        case .window: return applyWindowHotKey(config)
        case .recording: return applyRecordingHotKey(config)
        case .fullScreenRecording: return applyFullScreenRecordingHotKey(config)
        case .windowRecording: return applyWindowRecordingHotKey(config)
        case .pin: return applyPinHotKey(config)
        case .history: return applyHistoryHotKey(config)
        case .ocr: return applyOCRHotKey(config)
        case .colorPicker: return applyColorPickerHotKey(config)
        }
    }

    /// 全局热键「录制暂停」状态机（主进程唯一一份，主线程使用）：
    /// 只在状态真正变化时才 suspend / register，避免重复注册撞到自己。
    private static var hotKeySuspensionState = HotKeySuspensionState()

    private var hotKeyCenters: [HotKeyCenter] {
        [hotKeyCenter, fullScreenHotKeyCenter, windowHotKeyCenter, recordingHotKeyCenter,
         fullScreenRecordingHotKeyCenter, windowRecordingHotKeyCenter, pinHotKeyCenter,
         historyHotKeyCenter, ocrHotKeyCenter, colorPickerHotKeyCenter]
    }

    /// 设置窗开始 / 停止录快捷键：主进程暂停 / 恢复全部全局热键（与原来的 `onRecordingStateChange` 同口径）
    func setAllHotKeysSuspended(_ suspended: Bool) {
        applyHotKeySuspensionChange(Self.hotKeySuspensionState.setSuspended(suspended))
    }

    /// helper 退出：只有「录制暂停期间退出」（helper 崩溃 / 被杀）才自动恢复全部热键；
    /// 正常退出（没在录制）时状态机返回 .none，不动热键（不重复注册）。
    func recoverHotKeysAfterUIHelperExit() {
        let change = Self.hotKeySuspensionState.helperDidExit()
        if change == .resumeAll {
            uiHelperHostLogger.info("ui-helper 在录制快捷键期间退出：已自动恢复全部全局热键")
        }
        applyHotKeySuspensionChange(change)
    }

    private func applyHotKeySuspensionChange(_ change: HotKeySuspensionState.Change) {
        switch change {
        case .none:
            return
        case .suspendAll:
            for center in hotKeyCenters { center.suspend() }
        case .resumeAll:
            for center in hotKeyCenters {
                let result = center.register()
                if !result.isRegistered {
                    uiHelperHostLogger.error("恢复全局热键失败：\(center.config.displayString, privacy: .public)")
                }
            }
        }
    }

    /// 开机自启：`desired == nil` 只查状态；带值先设置再回状态（helper 按 `launchState` 刷新开关）
    private func handleLaunchAtLogin(desired: Bool?) -> UIHelperReply {
        var succeeded = true
        if let desired {
            succeeded = LaunchAtLoginService.setEnabled(desired)
        }
        let state = LaunchAtLoginService.state
        return UIHelperReply(ok: succeeded, message: nil, launchState: UIHelperLaunchState(state).rawValue)
    }

    // MARK: - 历史窗条目动作（暂存 / 编辑器 / 贴图 / OCR 都在主进程）

    private func shelfEntry(id: String?) -> (store: ShelfStore, entry: ShelfEntry)? {
        guard let id else { return nil }
        let store = ShelfStore()
        guard let entry = store.entries().first(where: { $0.id == id }) else { return nil }
        return (store, entry)
    }

    /// 历史窗「编辑…」：打开主进程里的文档编辑器（编辑后暂存原地更新 → 通知转回 helper 刷新缩略图）
    private func openShelfEditor(entryID: String?) {
        guard let found = shelfEntry(id: entryID) else { return }
        _ = DocumentEditFlowController.shared.openEditor(for: found.entry)
    }

    /// 历史窗「文字 / 二维码识别」：主进程读图跑 OCR（进度提示在主进程，结果面板经 ui-helper 显示）
    private func recognizeShelfEntry(entryID: String?, windowFrame: CGRect?) {
        guard let found = shelfEntry(id: entryID), let image = found.store.image(for: found.entry) else { return }
        let screen = windowFrame.flatMap { frame in
            NSScreen.screens.first { $0.frame.intersects(frame) }
        } ?? NSScreen.main
        MainActor.assumeIsolated {
            OCRSelectionService.shared.recognize(
                croppedImage: image,
                screenRect: windowFrame,
                screen: screen,
                source: .shelf,
                onSuccess: nil,
                onError: { message in
                    UIHelperClient.shared.send(UIHelperMessage(command: .ocrError, message: message))
                }
            )
        }
    }

    /// 历史窗「贴到屏幕」：把暂存文件路径交给 PinManager（贴图 helper 自己解码）
    private func pinShelfEntry(entryID: String?) {
        guard let found = shelfEntry(id: entryID), let url = found.store.fileURL(for: found.entry) else { return }
        PinManager.shared.pin(fileURL: url,
                              pixelSize: CGSize(width: found.entry.pixelWidth, height: found.entry.pixelHeight),
                              pointSize: found.entry.pointSize)
    }

    /// 历史窗「在 Finder 中显示」
    private func revealShelfEntry(entryID: String?) {
        guard let found = shelfEntry(id: entryID) else { return }
        let url = found.store.directory.appendingPathComponent(found.entry.fileName)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
