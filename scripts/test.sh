#!/bin/bash
# 单测：把纯逻辑源码 + 测试文件编成一个命令行程序跑断言。
# 不需要启动 App，也不需要屏幕录制权限。用法: bash scripts/test.sh
set -euo pipefail

cd "$(dirname "$0")/.."

OUT_DIR=".build-tests"
mkdir -p "$OUT_DIR"

echo "==> 类型检查 App 全部源码（防止“单测全绿但 App 编不过”）"
# 与 Xcode 工程对齐的三个设置：SWIFT_VERSION=5.0、默认隔离 nonisolated、MemberImportVisibility（缺 import 会像 Xcode 一样报错）
swiftc -typecheck -swift-version 5 -default-isolation nonisolated -enable-upcoming-feature MemberImportVisibility -target "$(uname -m)-apple-macos14.0" tShot/*.swift tShot/Capabilities/*/*.swift

echo "==> 编译测试 (swiftc)"
swiftc -O \
  tShot/SelectionGeometry.swift \
  tShot/SelectionToolbarLayout.swift \
  tShot/CaptureGeometry.swift \
  tShot/CrossScreenCompose.swift \
  tShot/PinOpacity.swift \
  tShot/PinSummary.swift \
  tShot/NSScreen+Display.swift \
  tShot/ScreenCapturer.swift \
  tShot/Annotation.swift \
  tShot/AnnotationDocument.swift \
  tShot/ToolStyleStore.swift \
  tShot/L10n.swift \
  tShot/SelectionToolbarTooltip.swift \
  tShot/SelectionToolbarPainter.swift \
  tShot/ScreenshotOutput.swift \
  tShot/ShelfStore.swift \
  tShot/AnnotationGeometry.swift \
  tShot/AnnotationPainter.swift \
  tShot/AnnotationRenderer.swift \
  tShot/AnnotationSession.swift \
  tShot/SelectionInteraction.swift \
  tShot/SelectionSnap.swift \
  tShot/ColorMagnifier.swift \
  tShot/SelectionCursor.swift \
  tShot/SelectionOverlayLayout.swift \
  tShot/HistoryStack.swift \
  tShot/HotKeyConfig.swift \
  tShot/StatusBarVisibility.swift \
  tShot/StatusBarIcon.swift \
  tShot/TextBoxRenderer.swift \
  tShot/Capabilities/OCR/OCRModels.swift \
  tShot/Capabilities/OCR/OCRGeometry.swift \
  tShot/Capabilities/OCR/OCRRecognizing.swift \
  tShot/Capabilities/OCR/VisionOCRRecognizer.swift \
  tShot/Capabilities/OCR/OCRService.swift \
  tShot/Capabilities/OCR/OCRCrop.swift \
  tShot/Capabilities/OCR/OCROptionsStore.swift \
  tShot/RecordingOptionsStore.swift \
  tShot/Capabilities/Recording/RecordingModels.swift \
  tShot/Capabilities/Recording/RecordingGeometry.swift \
  tShot/Capabilities/Recording/VideoFrameWriting.swift \
  tShot/Capabilities/Recording/ScreenStreaming.swift \
  tShot/Capabilities/Recording/MicrophonePolicy.swift \
  tShot/Capabilities/Recording/MicrophoneCapture.swift \
  tShot/Capabilities/Recording/RecordingAudioMixer.swift \
  tShot/Capabilities/Recording/ScreenRecorder.swift \
  tShot/Capabilities/LongCapture/LongCaptureModels.swift \
  tShot/Capabilities/LongCapture/PixelBuffer.swift \
  tShot/Capabilities/LongCapture/ScrollStitch.swift \
  tShot/Capabilities/LongCapture/LongImageStitcher.swift \
  tShot/Capabilities/LongCapture/LongCaptureSession.swift \
  tShot/Capabilities/LongCapture/FixedBand.swift \
  tShot/Capabilities/LongCapture/CapturePacing.swift \
  tShot/Capabilities/Recording/RecordingTimeline.swift \
  tShot/LongCapturePreviewLayout.swift \
  tShot/OutputPreferencesStore.swift \
  tShot/OutputNotice.swift \
  tShot/ThumbnailNotificationLayout.swift \
  tShot/PanelStyle.swift \
  tShot/HotKeyConflict.swift \
  tShot/LaunchAtLoginStore.swift \
  tShot/FirstLaunchGuide.swift \
  tShot/DiagnosticsReport.swift \
  Tests/GeometryTests.swift \
  Tests/AnnotationSessionTests.swift \
  Tests/HistoryTests.swift \
  Tests/HotKeyConfigTests.swift \
  Tests/AnnotationToolsTests.swift \
  Tests/OCRTests.swift \
  Tests/OCRCropTests.swift \
  Tests/StitchTests.swift \
  Tests/LongCaptureSessionTests.swift \
  Tests/LongCaptureCaptureTests.swift \
  Tests/LongCapturePreviewLayoutTests.swift \
  Tests/AnnotationPainterTests.swift \
  Tests/DocumentModelTests.swift \
  Tests/ToolbarLayoutTests.swift \
  Tests/OutputTests.swift \
  Tests/StylePersistenceTests.swift \
  Tests/SelectionInteractionTests.swift \
  Tests/SelectionSnapTests.swift \
  Tests/ColorMagnifierTests.swift \
  Tests/SelectionCursorTests.swift \
  Tests/SelectionOverlayLayoutTests.swift \
  Tests/L10nTooltipTests.swift \
  Tests/RecordingTests.swift \
  Tests/RecordingAudioTests.swift \
  Tests/RecordingTimelineTests.swift \
  Tests/ShelfStoreTests.swift \
  Tests/OutputPreferencesTests.swift \
  Tests/ThumbnailNotificationTests.swift \
  Tests/HotKeyConflictTests.swift \
  Tests/ConfigRobustnessTests.swift \
  Tests/LaunchGuideDiagnosticsTests.swift \
  Tests/StatusBarVisibilityTests.swift \
  Tests/StatusBarIconTests.swift \
  Tests/CrossScreenComposeTests.swift \
  Tests/CrossScreenStitchTests.swift \
  Tests/PinOpacityTests.swift \
  Tests/main.swift \
  -o "$OUT_DIR/tests"

echo "==> 运行测试"
"$OUT_DIR/tests"
