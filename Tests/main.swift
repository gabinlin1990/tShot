import Foundation

// 测试入口：swiftc 要求顶层语句只在 main.swift 里
let failedCount = runStatusBarIconTests() + runStatusBarVisibilityTests() + runGeometryTests() + runAnnotationSessionTests() + runHistoryTests() + runHotKeyConfigTests() + runAnnotationToolsTests() + runOCRTests() + runStitchTests() + runLongCaptureSessionTests() + runLongCapturePreviewLayoutTests() + runOCRCropTests() + runAnnotationPainterTests() + runDocumentModelTests() + runToolbarLayoutTests() + runScreenshotOutputTests() + runStylePersistenceTests() + runSelectionInteractionTests() + runL10nTooltipTests() + runRecordingTests() + runShelfStoreTests() + runOutputPreferencesTests() + runThumbnailNotificationTests() + runHotKeyConflictTests() + runConfigRobustnessTests() + runLaunchGuideDiagnosticsTests()
exit(failedCount == 0 ? 0 : 1)
