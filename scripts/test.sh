#!/bin/bash
# 单测：把纯逻辑源码 + 测试文件编成一个命令行程序跑断言。
# 不需要启动 App，也不需要屏幕录制权限。用法: bash scripts/test.sh
# 同一批断言也能在 Xcode 里跑（⌘U）或命令行跑：
#   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
#   xcodebuild -scheme tShot -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
# （Xcode 侧由 tShotTests target 里的 tShotHarnessTests 包一层 XCTest，断言代码共用 Tests/ 下的断言文件）
set -euo pipefail

cd "$(dirname "$0")/.."

OUT_DIR="build/.build-tests"
mkdir -p "$OUT_DIR"

echo "==> 类型检查 App 全部源码（防止“单测全绿但 App 编不过”）"
# 源码按职责分在 App / Domain / UI / Flows / Capabilities 五个子目录下（Xcode 用同步文件夹引用，自动包含）。
# 与 Xcode 工程对齐的三个设置：SWIFT_VERSION=5.0、默认隔离 nonisolated、MemberImportVisibility（缺 import 会像 Xcode 一样报错）
swiftc -typecheck -swift-version 5 -default-isolation nonisolated -enable-upcoming-feature MemberImportVisibility -target "$(uname -m)-apple-macos14.0" \
  tShot/App/*.swift \
  tShot/Domain/*.swift \
  tShot/UI/*.swift \
  tShot/Flows/*.swift \
  tShot/Capabilities/*/*.swift

echo "==> 编译测试 (swiftc)"
# 编译列表 = tShot/Domain/*.swift（可单测层，全部纯逻辑/可离屏跑）+ 能力层里的纯逻辑文件 + Tests/*.swift
swiftc -O \
  tShot/Domain/SelectionGeometry.swift \
  tShot/Domain/SelectionNumericEdit.swift \
  tShot/Domain/CaptureDelay.swift \
  tShot/Domain/LastCaptureSelectionStore.swift \
  tShot/Domain/SelectionToolbarLayout.swift \
  tShot/Domain/CaptureGeometry.swift \
  tShot/Domain/CrossScreenCompose.swift \
  tShot/Domain/CrossScreenCombine.swift \
  tShot/Domain/MultiWindowCapture.swift \
  tShot/Domain/MultiWindowCompose.swift \
  tShot/Domain/PinOpacity.swift \
  tShot/Domain/PinSummary.swift \
  tShot/Domain/NSScreen+Display.swift \
  tShot/Capabilities/Capture/ScreenCapturer.swift \
  tShot/Domain/Annotation.swift \
  tShot/Domain/AnnotationDocument.swift \
  tShot/Domain/ToolStyleStore.swift \
  tShot/Domain/L10n.swift \
  tShot/Domain/L10nCatalog.swift \
  tShot/Domain/L10nCatalogZhHant.swift \
  tShot/Domain/L10nCatalogJa.swift \
  tShot/Domain/L10nCatalogKo.swift \
  tShot/Domain/L10nCatalogFr.swift \
  tShot/Domain/L10nCatalogDe.swift \
  tShot/Domain/L10nCatalogEs.swift \
  tShot/Domain/L10nCatalogPtBR.swift \
  tShot/Domain/L10nCatalogIt.swift \
  tShot/Domain/L10nCatalogRu.swift \
  tShot/Domain/SelectionToolbarTooltip.swift \
  tShot/Domain/AccessibilityItems.swift \
  tShot/Domain/RecordingControlLayout.swift \
  tShot/Domain/SelectionToolbarPainter.swift \
  tShot/Domain/ScreenshotOutput.swift \
  tShot/Domain/OutputTransform.swift \
  tShot/Domain/FileNameTemplate.swift \
  tShot/Domain/CaptureNamingContext.swift \
  tShot/Domain/ShelfStore.swift \
  tShot/Domain/VersionedSnapshotStore.swift \
  tShot/Domain/SettingsFormLayout.swift \
  tShot/Domain/AnnotationGeometry.swift \
  tShot/Domain/AnnotationPainter.swift \
  tShot/Domain/AnnotationRenderer.swift \
  tShot/Domain/AnnotationSession.swift \
  tShot/Domain/SelectionInteraction.swift \
  tShot/Domain/SelectionDragState.swift \
  tShot/Domain/SelectionTooltipState.swift \
  tShot/Domain/ColorPickerState.swift \
  tShot/Domain/TextEditingState.swift \
  tShot/Domain/SelectionSnap.swift \
  tShot/Domain/WindowCapturePicker.swift \
  tShot/Domain/ColorMagnifier.swift \
  tShot/Domain/ScreenSnapshot.swift \
  tShot/Domain/SelectionCursor.swift \
  tShot/Domain/SelectionOverlayLayout.swift \
  tShot/Domain/HistoryStack.swift \
  tShot/Domain/HotKeyConfig.swift \
  tShot/Domain/SelectionShortcuts.swift \
  tShot/Domain/StatusBarVisibility.swift \
  tShot/Domain/StatusBarIcon.swift \
  tShot/Domain/TextBoxRenderer.swift \
  tShot/Capabilities/OCR/OCRModels.swift \
  tShot/Capabilities/OCR/OCRLanguage.swift \
  tShot/Capabilities/OCR/OCRGeometry.swift \
  tShot/Capabilities/OCR/OCRRecognizing.swift \
  tShot/Capabilities/OCR/VisionOCRRecognizer.swift \
  tShot/Capabilities/OCR/OCRHelper.swift \
  tShot/Capabilities/OCR/OCRService.swift \
  tShot/Capabilities/OCR/OCRCrop.swift \
  tShot/Capabilities/OCR/OCROptionsStore.swift \
  tShot/Capabilities/Translation/TranslationModels.swift \
  tShot/Capabilities/Translation/TranslationLanguageDetector.swift \
  tShot/Domain/RecordingOptionsStore.swift \
  tShot/Capabilities/Recording/RecordingModels.swift \
  tShot/Capabilities/Recording/RecordingGeometry.swift \
  tShot/Capabilities/Recording/VideoFrameWriting.swift \
  tShot/Capabilities/Recording/GIFVideoWriter.swift \
  tShot/Capabilities/Recording/ScreenStreaming.swift \
  tShot/Capabilities/Recording/MicrophonePolicy.swift \
  tShot/Capabilities/Recording/MicrophoneCapture.swift \
  tShot/Capabilities/Recording/RecordingAudioChunk.swift \
  tShot/Capabilities/Recording/RecordingAudioPCM.swift \
  tShot/Capabilities/Recording/RecordingAudioMixer.swift \
  tShot/Capabilities/Recording/ScreenRecorder.swift \
  tShot/Capabilities/LongCapture/LongCaptureModels.swift \
  tShot/Capabilities/LongCapture/PixelBuffer.swift \
  tShot/Capabilities/LongCapture/CanvasBuffer.swift \
  tShot/Capabilities/LongCapture/ScrollStitch.swift \
  tShot/Capabilities/LongCapture/BlockRegistration.swift \
  tShot/Capabilities/LongCapture/DHash.swift \
  tShot/Capabilities/LongCapture/LongCaptureSession.swift \
  tShot/Capabilities/LongCapture/FixedBand.swift \
  tShot/Capabilities/LongCapture/CapturePacing.swift \
  tShot/Capabilities/LongCapture/FrameChange.swift \
  tShot/Capabilities/Recording/RecordingTimeline.swift \
  tShot/Capabilities/Recording/RecordingTrimmer.swift \
  tShot/Domain/RecordingTrim.swift \
  tShot/Domain/LongCapturePreviewLayout.swift \
  tShot/Domain/AutoScrollPlan.swift \
  tShot/Domain/AutoScrollFeature.swift \
  tShot/Domain/OutputPreferencesStore.swift \
  tShot/Domain/SemVer.swift \
  tShot/Domain/UpdateFeed.swift \
  tShot/Domain/UpdateSources.swift \
  tShot/Domain/UpdateNotesFormatter.swift \
  tShot/Domain/UpdateInstall.swift \
  tShot/Domain/OutputFormat.swift \
  tShot/Domain/RecordingOutputPreferencesStore.swift \
  tShot/Domain/RecordingOutput.swift \
  tShot/Domain/OutputNotice.swift \
  tShot/Domain/ThumbnailNotificationLayout.swift \
  tShot/Domain/PanelStyle.swift \
  tShot/Domain/HotKeyConflict.swift \
  tShot/Domain/LaunchAtLoginStore.swift \
  tShot/Domain/FirstLaunchGuide.swift \
  tShot/Domain/ScreenPermissionPromptPolicy.swift \
  tShot/Domain/DiagnosticsReport.swift \
  Tests/Support/TestBed.swift \
  tShot/Domain/ColorValueFormat.swift \
  tShot/Domain/ColorCopyFormatStore.swift \
  tShot/Domain/RecentColorStore.swift \
  tShot/Domain/ColorPickerOverlayLayout.swift \
  Tests/Domain/GeometryTests.swift \
  Tests/Domain/AnnotationSessionTests.swift \
  Tests/Domain/HistoryTests.swift \
  Tests/Domain/HotKeyConfigTests.swift \
  Tests/Domain/SelectionShortcutsTests.swift \
  Tests/Domain/AnnotationToolsTests.swift \
  Tests/Capabilities/OCR/OCRTests.swift \
  Tests/Capabilities/OCR/OCRCropTests.swift \
  Tests/Capabilities/LongCapture/StitchTests.swift \
  Tests/Capabilities/LongCapture/BlockRegistrationTests.swift \
  Tests/Capabilities/LongCapture/LongCaptureSessionTests.swift \
  Tests/Capabilities/LongCapture/LongCaptureCaptureTests.swift \
  Tests/Capabilities/LongCapture/LongCapturePreviewLayoutTests.swift \
  Tests/Domain/AutoScrollPlanTests.swift \
  Tests/Capabilities/LongCapture/CanvasBufferTests.swift \
  Tests/Domain/AnnotationPainterTests.swift \
  Tests/Domain/DocumentModelTests.swift \
  Tests/Domain/ToolbarLayoutTests.swift \
  Tests/Domain/OutputTests.swift \
  Tests/Domain/StylePersistenceTests.swift \
  Tests/Domain/SelectionInteractionTests.swift \
  Tests/Domain/SelectionDragStateTests.swift \
  Tests/Domain/SelectionTooltipStateTests.swift \
  Tests/Domain/ColorPickerStateTests.swift \
  Tests/Domain/TextEditingStateTests.swift \
  Tests/Domain/SelectionSnapTests.swift \
  Tests/Domain/SelectionNumericEditTests.swift \
  Tests/Domain/WindowCapturePickerTests.swift \
  Tests/Domain/ColorMagnifierTests.swift \
  Tests/Domain/SelectionCursorTests.swift \
  Tests/Domain/SelectionOverlayLayoutTests.swift \
  Tests/Domain/ScreenSnapshotTests.swift \
  Tests/Domain/L10nTooltipTests.swift \
  Tests/Domain/AccessibilityItemsTests.swift \
  Tests/Capabilities/Recording/RecordingTests.swift \
  Tests/Capabilities/Recording/RecordingAudioTests.swift \
  Tests/Capabilities/Recording/RecordingTimelineTests.swift \
  Tests/Capabilities/Recording/RecordingTrimExportTests.swift \
  Tests/Domain/RecordingTrimTests.swift \
  Tests/Domain/ShelfStoreTests.swift \
  Tests/Domain/OutputPreferencesTests.swift \
  Tests/Domain/OutputTransformTests.swift \
  Tests/Domain/FileNameTemplateTests.swift \
  Tests/Domain/OutputFormatTests.swift \
  Tests/Domain/ThumbnailNotificationTests.swift \
  Tests/Domain/HotKeyConflictTests.swift \
  Tests/Domain/ConfigRobustnessTests.swift \
  Tests/Domain/LaunchGuideDiagnosticsTests.swift \
  Tests/Domain/StatusBarVisibilityTests.swift \
  Tests/Domain/StatusBarIconTests.swift \
  Tests/Domain/CrossScreenComposeTests.swift \
  Tests/Domain/CrossScreenStitchTests.swift \
  Tests/Domain/CrossScreenCombineTests.swift \
  Tests/Domain/MultiWindowCaptureTests.swift \
  Tests/Domain/PinOpacityTests.swift \
  Tests/Domain/UpdateTests.swift \
  Tests/Domain/VersionedSnapshotStoreTests.swift \
  Tests/Domain/SettingsFormLayoutTests.swift \
  Tests/Capabilities/Translation/TranslationTests.swift \
  Tests/Domain/ColorToolsTests.swift \
  Tests/Support/main.swift \
  -o "$OUT_DIR/tests"

echo "==> 运行测试"
"$OUT_DIR/tests"
