import Foundation

// 测试入口：swiftc 要求顶层语句只在 main.swift 里。
// 新增测试组：把 runXxxTests 加进数组（顺序即运行/打印顺序）→ 在 tShotHarnessTests 加一个 testXxx()。
private let testRunners: [() -> Int] = [
    runStatusBarIconTests, runStatusBarVisibilityTests, runGeometryTests,
    runAnnotationSessionTests, runHistoryTests, runHotKeyConfigTests,
    runSelectionShortcutsTests, runAnnotationToolsTests, runOCRTests,
    runStitchTests, runBlockRegistrationTests, runLongCaptureSessionTests,
    runLongCaptureCaptureTests, runLongCaptureStreamTests, runLongCapturePreviewLayoutTests,
    runCanvasBufferTests, runLongCaptureHelperTests,
    runOCRCropTests, runOCRImageBoxTests, runAnnotationPainterTests, runDocumentModelTests,
    runToolbarLayoutTests, runScreenshotOutputTests, runClipboardEncodingTests, runStylePersistenceTests,
    runUsageRankingTests,
    runSelectionInteractionTests, runSelectionDragStateTests, runSelectionTooltipStateTests,
    runColorPickerStateTests, runTextEditingStateTests, runSelectionSnapTests,
    runSelectionNumericEditTests, runColorMagnifierTests, runSelectionCursorTests,
    runSelectionOverlayLayoutTests, runScreenSnapshotTests, runAccessibilityItemsTests,
    runL10nTooltipTests,
    runRecordingTests, runRecordingAudioTests, runRecordingTimelineTests,
    runRecordingOverlayTests,
    runShelfStoreTests, runCrossScreenComposeTests, runCrossScreenStitchTests,
    runCrossScreenCombineTests, runMultiWindowCaptureTests,
    runPinOpacityTests, runOutputPreferencesTests, runOutputFormatTests,
    runThumbnailNotificationTests, runHotKeyConflictTests, runHotKeyRecordingArbiterTests, runHotKeyApplyTests, runConfigRobustnessTests,
    runLaunchGuideDiagnosticsTests, runUpdateTests, runWindowCapturePickerTests,
    runRecordingTrimTests, runRecordingTrimExportTests,
    runOutputTransformTests, runFileNameTemplateTests, runColorToolsTests,
    runVersionedSnapshotStoreTests, runSettingsFormLayoutTests, runTranslationTests,
    runAutomationCommandTests,
    runAccessibilityAuditTests,
    runPermissionResumeTests,
    runOCRPanelLayoutTests,
    runMeasureAnnotationTests,
    runWatermarkTests,
]
var failedCount = 0
for runner in testRunners {
    resetSharedTestDefaults()      // 每组前复位共享偏好：防上一组的语言 / 偏好残留造成偶发失败
    failedCount += runner()
}
exit(failedCount == 0 ? 0 : 1)
