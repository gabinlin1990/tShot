import Foundation

// 测试入口：swiftc 要求顶层语句只在 main.swift 里
let failedCount = runStatusBarIconTests() + runStatusBarVisibilityTests() + runGeometryTests() + runAnnotationSessionTests() + runHistoryTests() + runHotKeyConfigTests() + runAnnotationToolsTests() + runOCRTests() + runStitchTests() + runLongCaptureSessionTests() + runLongCaptureCaptureTests() + runLongCapturePreviewLayoutTests() + runOCRCropTests() + runAnnotationPainterTests() + runDocumentModelTests() + runToolbarLayoutTests() + runScreenshotOutputTests() + runStylePersistenceTests() + runSelectionInteractionTests() + runSelectionSnapTests() + runColorMagnifierTests() + runSelectionCursorTests() + runSelectionOverlayLayoutTests() + runL10nTooltipTests() + runRecordingTests() + runRecordingAudioTests() + runRecordingTimelineTests() + runShelfStoreTests() + runCrossScreenComposeTests() + runCrossScreenStitchTests() + runPinOpacityTests()
exit(failedCount == 0 ? 0 : 1)
