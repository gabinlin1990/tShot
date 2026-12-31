import Foundation

// 导出 helper 子进程入口：与 App 的 `main.swift` 同样最先判断、必须在任何测试代码之前。
// 单测把同一个测试可执行文件当真正的 helper 拉起（`--export-helper` + `TSHOT_EXPORT_HELPER=1`），
// 端到端验证请求 → RecordingTrimmer → 终态事件 → 退出这条链路（Xcode 的 XCTest 宿主不会走到这里）。
if ExportHelper.shouldRun() {
    ExportHelper.runAsHelperAndExit()
}

// 测试入口：swiftc 要求顶层语句只在 main.swift 里。
// 新增测试组：把 runXxxTests 加进数组（顺序即运行/打印顺序）→ 在 tShotHarnessTests 加一个 testXxx()。
private let testRunners: [() -> Int] = [
    runStatusBarIconTests, runStatusBarVisibilityTests, runGeometryTests,
    runAnnotationSessionTests, runHistoryTests, runHotKeyConfigTests, runHotKeySchemeTests,
    runSelectionShortcutsTests, runAnnotationToolsTests, runOCRTests,
    runStitchTests, runBlockRegistrationTests, runLongCaptureSessionTests,
    runLongCaptureCaptureTests, runLongCaptureStreamTests, runLongCapturePreviewLayoutTests,
    runCanvasBufferTests, runLongCaptureHelperTests, runLongCaptureEscapeTests,
    runOCRCropTests, runOCRStagedTests, runOCRImageBoxTests, runCGImageCompactCopyTests, runAnnotationPainterTests, runDocumentModelTests,
    runToolbarLayoutTests, runScreenshotOutputTests, runClipboardEncodingTests, runStylePersistenceTests,
    runUsageRankingTests,
    runSelectionInteractionTests, runSelectionDragStateTests, runSelectionTooltipStateTests,
    runColorPickerStateTests, runTextEditingStateTests, runSelectionSnapTests,
    runSelectionNumericEditTests, runColorMagnifierTests, runSelectionCursorTests,
    runSelectionOverlayLayoutTests, runScreenSnapshotTests, runAccessibilityItemsTests,
    runAccessibilityElementCacheTests,
    runL10nTooltipTests,
    runRecordingTests, runRecordingStartConcurrencyTests, runRecordingAudioTests, runRecordingTimelineTests,
    runRecordingOverlayTests,
    runRecordHelperTests,
    runShelfStoreTests, runCrossScreenComposeTests, runCrossScreenStitchTests,
    runCrossScreenCombineTests, runMultiWindowCaptureTests,
    runPinOpacityTests, runPinControlTests, runHelperWriteChannelTests, runOutputPreferencesTests, runOutputFormatTests,
    runThumbnailNotificationTests, runHotKeyConflictTests, runHotKeyRecordingArbiterTests, runHotKeyApplyTests, runConfigRobustnessTests,
    runLaunchGuideDiagnosticsTests, runUpdateSupportTests, runAppVariantTests, runInstallScriptTests, runWindowCapturePickerTests,
    runRecordingTrimTests, runRecordingTrimExportTests,
    runExportHelperTests,
    runOutputTransformTests, runFileNameTemplateTests, runColorToolsTests,
    runVersionedSnapshotStoreTests, runSettingsFormLayoutTests, runMicrophoneDevicePickerTests, runTranslationTests,
    runAutomationCommandTests,
    runAccessibilityAuditTests,
    runAppearanceThemeTests,
    runDestructiveStyleTests,
    runPermissionResumeTests,
    runOCRPanelLayoutTests,
    runOCRTextFormattingTests,
    runLiveTextTests,
    runOCRPanelOptionsTests,
    runOCRPanelConvergeTests,
    runMeasureAnnotationTests,
    runWatermarkTests,
    runFontCatalogTests,
    runExportColorSpaceTests,
    runExportDecorationTests,
    runPickerPresetsTests,
    runOwnAppWindowFilterTests,
    runUIHelperTests,
    runWindowCandidateLoadSchedulerTests,
    runHistoryDateFormatTests,
    runSandboxMigrationTests,
]
var failedCount = 0
for runner in testRunners {
    resetSharedTestDefaults()      // 每组前复位共享偏好：防上一组的语言 / 偏好残留造成偶发失败
    failedCount += runner()
}
exit(failedCount == 0 ? 0 : 1)
