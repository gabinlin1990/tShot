#!/bin/bash
# 单测：把纯逻辑源码 + 测试文件编成一个命令行程序跑断言。
# 不需要启动 App，也不需要屏幕录制权限。
# 类型检查需要 AppUpdater 包的 Swift 模块（Xcode 工程按 GitHub URL 依赖 0.1.0+）：
# 首次 / 依赖变化时用 xcodebuild -resolvePackageDependencies 解析到 build/.build-tests/spm 缓存并按需编译模块。
# 用法:
#   bash scripts/test.sh                 # 跑全部断言
#   bash scripts/test.sh --check-docs    # 另校验 docs/TESTING.md 的测试组 / 断言数与实际一致（发版时用）
# 同一批断言也能在 Xcode 里跑（⌘U）或命令行跑：
#   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
#   xcodebuild -scheme tShot -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
# （Xcode 侧由 tShotTests target 里的 tShotHarnessTests 包一层 XCTest，断言代码共用 Tests/ 下的断言文件）
set -euo pipefail

CHECK_DOCS=0
while [ $# -gt 0 ]; do
  case "$1" in
    --check-docs) CHECK_DOCS=1; shift ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "未知参数：$1" >&2; exit 2 ;;
  esac
done

cd "$(dirname "$0")/.."

OUT_DIR="build/.build-tests"
mkdir -p "$OUT_DIR"

echo "==> 准备 AppUpdater 包模块（SwiftPM GitHub 依赖；供全量源码 typecheck 用）"
PKG_SPM_DIR="${OUT_DIR}/spm"
PKG_SRC="${PKG_SPM_DIR}/checkouts/AppUpdater/Sources"
PKG_MODULES_DIR="${OUT_DIR}/package-modules"
PKG_RESOLVED="tShot.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
PKG_STAMP="${OUT_DIR}/spm.stamp"
# 缓存有效 = 包源码已 checkout 且 Package.resolved / 工程文件都没变（否则重新解析）
pkg_stamp_now() { cat "$PKG_RESOLVED" tShot.xcodeproj/project.xcproj 2>/dev/null | shasum | awk '{print $1}'; }
if [ ! -d "$PKG_SRC/AppUpdaterCore" ] || [ "$(cat "$PKG_STAMP" 2>/dev/null || true)" != "$(pkg_stamp_now)" ]; then
  XCODEBUILD=""
  if command -v xcodebuild >/dev/null 2>&1 && xcodebuild -version >/dev/null 2>&1; then
    XCODEBUILD="xcodebuild"
  elif [ -x /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild ]; then
    XCODEBUILD="/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild"
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  fi
  [ -n "$XCODEBUILD" ] || { echo "错误：需要完整 Xcode（xcodebuild）解析 AppUpdater 包依赖（typecheck 需要包模块）" >&2; exit 1; }
  echo "    xcodebuild -resolvePackageDependencies（首次 / 依赖变化时联网拉包，之后走缓存）"
  if ! "$XCODEBUILD" -project tShot.xcodeproj -scheme tShot -resolvePackageDependencies \
      -clonedSourcePackagesDirPath "$PKG_SPM_DIR" -derivedDataPath "${OUT_DIR}/spm-dd" \
      > "${OUT_DIR}/spm-resolve.log" 2>&1; then
    tail -20 "${OUT_DIR}/spm-resolve.log" >&2
    echo "错误：解析 AppUpdater 包依赖失败（离线时先联网跑一次 scripts/test.sh 或 xcodebuild -resolvePackageDependencies）" >&2
    exit 1
  fi
  [ -d "$PKG_SRC/AppUpdaterCore" ] || { echo "错误：解析后仍找不到 AppUpdater 源码（$PKG_SRC）" >&2; exit 1; }
  pkg_stamp_now > "$PKG_STAMP"
fi
mkdir -p "$PKG_MODULES_DIR"
if [ ! -f "${PKG_MODULES_DIR}/AppUpdaterCore.swiftmodule" ] \
   || [ ! -f "${PKG_MODULES_DIR}/AppUpdaterUI.swiftmodule" ] \
   || [ -n "$(find "$PKG_SRC" -name '*.swift' -newer "${PKG_MODULES_DIR}/AppUpdaterUI.swiftmodule" 2>/dev/null | head -1)" ]; then
  swiftc -emit-module -parse-as-library -module-name AppUpdaterCore -swift-version 5 \
    -target "$(uname -m)-apple-macos14.0" \
    "${PKG_SRC}/AppUpdaterCore"/*.swift \
    -emit-module-path "${PKG_MODULES_DIR}/AppUpdaterCore.swiftmodule"
  swiftc -emit-module -parse-as-library -module-name AppUpdaterUI -swift-version 5 \
    -target "$(uname -m)-apple-macos14.0" \
    -I "${PKG_MODULES_DIR}" \
    "${PKG_SRC}/AppUpdaterUI"/*.swift \
    -emit-module-path "${PKG_MODULES_DIR}/AppUpdaterUI.swiftmodule"
fi

echo "==> 类型检查 App 全部源码（防止“单测全绿但 App 编不过”）"
# 源码按职责分在 App / Domain / UI / Flows / Capabilities 五个子目录下（Xcode 用同步文件夹引用，自动包含）。
# 与 Xcode 工程对齐的三个设置：SWIFT_VERSION=5.0、默认隔离 nonisolated、MemberImportVisibility（缺 import 会像 Xcode 一样报错）
# 两套编译条件都查：默认 = direct（更新器启用）；-D TSHOT_STORE = store（更新器入口 / UpdateSupport 全部裁剪）。
swiftc -typecheck -swift-version 5 -default-isolation nonisolated -enable-upcoming-feature MemberImportVisibility \
  -I "${PKG_MODULES_DIR}" -target "$(uname -m)-apple-macos14.0" \
  tShot/App/*.swift \
  tShot/Domain/*.swift \
  tShot/UI/*.swift \
  tShot/Flows/*.swift \
  tShot/Capabilities/*/*.swift

echo "==> 类型检查 store 变体源码（-D TSHOT_STORE：更新器入口必须裁剪干净）"
swiftc -typecheck -D TSHOT_STORE -swift-version 5 -default-isolation nonisolated -enable-upcoming-feature MemberImportVisibility \
  -I "${PKG_MODULES_DIR}" -target "$(uname -m)-apple-macos14.0" \
  tShot/App/*.swift \
  tShot/Domain/*.swift \
  tShot/UI/*.swift \
  tShot/Flows/*.swift \
  tShot/Capabilities/*/*.swift

echo "==> 编译测试 (swiftc)"
# 编译列表 = tShot/Domain/*.swift（可单测层，全部纯逻辑/可离屏跑）+ 能力层里的纯逻辑文件 + Tests/*.swift
swiftc -O -target "$(uname -m)-apple-macos14.0" \
  tShot/Domain/SelectionGeometry.swift \
  tShot/Domain/SelectionNumericEdit.swift \
  tShot/Domain/CaptureDelay.swift \
  tShot/Domain/LastCaptureSelectionStore.swift \
  tShot/Domain/SingleInstanceGuard.swift \
  tShot/Domain/SelectionToolbarLayout.swift \
  tShot/Domain/CaptureGeometry.swift \
  tShot/Domain/CrossScreenCompose.swift \
  tShot/Domain/CrossScreenCombine.swift \
  tShot/Domain/MultiWindowCapture.swift \
  tShot/Domain/MultiWindowCompose.swift \
  tShot/Domain/PinOpacity.swift \
  tShot/Domain/PinSummary.swift \
  tShot/Domain/PinControlGeometry.swift \
  tShot/Domain/PinControlPanelLayout.swift \
  tShot/Domain/PinState.swift \
  tShot/Domain/HelperWriteChannel.swift \
  tShot/Capabilities/Pin/PinHelperMessages.swift \
  tShot/Capabilities/UIHelper/UIHelperMessages.swift \
  tShot/Domain/NSScreen+Display.swift \
  tShot/Capabilities/Capture/ScreenCapturer.swift \
  tShot/Capabilities/Capture/BorderEdgeProbe.swift \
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
  tShot/Domain/HistoryDateFormat.swift \
  tShot/UI/AccessibilitySupport.swift \
  tShot/UI/DestructiveUI.swift \
  tShot/Domain/RecordingControlLayout.swift \
  tShot/Domain/SelectionToolbarPainter.swift \
  tShot/Domain/ScreenshotOutput.swift \
  tShot/Domain/OutputTransform.swift \
  tShot/Domain/FileNameTemplate.swift \
  tShot/Domain/CaptureNamingContext.swift \
  tShot/Domain/ShelfStore.swift \
  tShot/Domain/CaptureDocument.swift \
  tShot/Domain/VersionedSnapshotStore.swift \
  tShot/Domain/SettingsFormLayout.swift \
  tShot/Domain/MicrophoneDevicePickerState.swift \
  tShot/Domain/AnnotationGeometry.swift \
  tShot/Domain/MeasureAnnotation.swift \
  tShot/Domain/AnnotationPainter.swift \
  tShot/Domain/AnnotationRenderer.swift \
  tShot/Domain/PixelColorSpace.swift \
  tShot/Domain/Watermark.swift \
  tShot/Domain/WatermarkLayout.swift \
  tShot/Domain/WatermarkPainter.swift \
  tShot/Domain/WatermarkLibrary.swift \
  tShot/Domain/ExportDecoration.swift \
  tShot/Domain/PickerPresets.swift \
  tShot/Domain/AnnotationSession.swift \
  tShot/Domain/SelectionInteraction.swift \
  tShot/Domain/SelectionDragState.swift \
  tShot/Domain/SelectionTooltipState.swift \
  tShot/Domain/ColorPickerState.swift \
  tShot/Domain/TextEditingState.swift \
  tShot/Domain/SelectionSnap.swift \
  tShot/Domain/WindowCapturePicker.swift \
  tShot/Domain/WindowCandidateLoadScheduler.swift \
  tShot/Domain/OwnAppWindowFilter.swift \
  tShot/Domain/ColorMagnifier.swift \
  tShot/Domain/ScreenSnapshot.swift \
  tShot/Domain/SelectionCursor.swift \
  tShot/Domain/SelectionOverlayLayout.swift \
  tShot/Domain/ShortcutHelpCatalog.swift \
  tShot/Domain/HistoryStack.swift \
  tShot/Domain/HotKeyConfig.swift \
  tShot/Domain/HotKeyRecording.swift \
  tShot/Domain/HotKeyApply.swift \
  tShot/Domain/SelectionShortcuts.swift \
  tShot/Domain/StatusBarVisibility.swift \
  tShot/Domain/StatusBarIcon.swift \
  tShot/Domain/TextBoxRenderer.swift \
  tShot/Domain/FontCatalog.swift \
  tShot/Domain/FontCatalogCache.swift \
  tShot/Capabilities/OCR/OCRModels.swift \
  tShot/Capabilities/OCR/OCRLanguage.swift \
  tShot/Capabilities/OCR/OCRGeometry.swift \
  tShot/Capabilities/OCR/OCRRecognizing.swift \
  tShot/Capabilities/OCR/VisionOCRRecognizer.swift \
  tShot/Capabilities/OCR/OCRHelper.swift \
  tShot/Capabilities/OCR/OCRService.swift \
  tShot/Capabilities/OCR/OCRCrop.swift \
  tShot/Capabilities/OCR/OCROptionsStore.swift \
  tShot/Capabilities/OCR/OCRStagedFlow.swift \
  tShot/Capabilities/Translation/TranslationModels.swift \
  tShot/Capabilities/Translation/TranslationLanguageDetector.swift \
  tShot/Capabilities/Translation/TranslationHostView.swift \
  tShot/Domain/RecordingOptionsStore.swift \
  tShot/Capabilities/Recording/RecordingModels.swift \
  tShot/Capabilities/Recording/CameraCapture.swift \
  tShot/Capabilities/Recording/RecordingOverlayState.swift \
  tShot/Capabilities/Recording/RecordingCompositor.swift \
  tShot/Domain/RecordingKeystroke.swift \
  tShot/Domain/RecordingOverlayLayout.swift \
  tShot/Capabilities/Recording/RecordingGeometry.swift \
  tShot/Capabilities/Recording/VideoFrameWriting.swift \
  tShot/Capabilities/Recording/GIFVideoWriter.swift \
  tShot/Capabilities/Recording/ScreenStreaming.swift \
  tShot/Capabilities/Recording/MicrophonePolicy.swift \
  tShot/Capabilities/Recording/CameraPolicy.swift \
  tShot/Capabilities/Recording/MicrophoneCapture.swift \
  tShot/Capabilities/Recording/RecordingAudioChunk.swift \
  tShot/Capabilities/Recording/RecordingAudioPCM.swift \
  tShot/Capabilities/Recording/RecordingAudioMixer.swift \
  tShot/Capabilities/Recording/ScreenRecorder.swift \
  tShot/Capabilities/Recording/RecordHelperMessages.swift \
  tShot/Capabilities/LongCapture/LongCaptureModels.swift \
  tShot/Capabilities/LongCapture/LongCaptureHelperMessages.swift \
  tShot/Capabilities/LongCapture/PixelBuffer.swift \
  tShot/Capabilities/LongCapture/CanvasBuffer.swift \
  tShot/Capabilities/LongCapture/ScrollStitch.swift \
  tShot/Capabilities/LongCapture/BlockRegistration.swift \
  tShot/Capabilities/LongCapture/DHash.swift \
  tShot/Capabilities/LongCapture/LongCaptureSession.swift \
  tShot/Capabilities/LongCapture/FixedBand.swift \
  tShot/Capabilities/LongCapture/CapturePacing.swift \
  tShot/Capabilities/LongCapture/FrameChange.swift \
  tShot/Capabilities/LongCapture/StreamFrameBuffer.swift \
  tShot/Capabilities/LongCapture/StreamFramePipeline.swift \
  tShot/Capabilities/LongCapture/ScrollEventDirection.swift \
  tShot/Capabilities/Recording/RecordingTimeline.swift \
  tShot/Capabilities/Recording/RecordingTrimmer.swift \
  tShot/Capabilities/Recording/ExportHelperMessages.swift \
  tShot/Capabilities/Recording/ExportHelper.swift \
  tShot/Capabilities/Recording/ExportHelperClient.swift \
  tShot/UI/PinHelperClient.swift \
  tShot/UI/RecordHelperClient.swift \
  tShot/Domain/RecordingTrim.swift \
  tShot/Domain/LongCapturePreviewLayout.swift \
  tShot/Domain/LongCaptureEscapePolicy.swift \
  tShot/Capabilities/LongCapture/LongCaptureEscapeMonitor.swift \
  tShot/Domain/BoundedFrameQueue.swift \
  tShot/Domain/LongCaptureStreamFeature.swift \
  tShot/Domain/OutputPreferencesStore.swift \
  tShot/Domain/AppVariant.swift \
  tShot/Domain/SandboxMigration.swift \
  tShot/Domain/UpdateConfig.swift \
  tShot/Domain/UpdateTexts.swift \
  tShot/Domain/OutputFormat.swift \
  tShot/Domain/RecordingOutputPreferencesStore.swift \
  tShot/Domain/RecordingPreviewPreferencesStore.swift \
  tShot/Domain/RecordingOutput.swift \
  tShot/Domain/OutputNotice.swift \
  tShot/Domain/ThumbnailNotificationLayout.swift \
  tShot/Domain/ThumbnailDismissState.swift \
  tShot/Domain/PanelStyle.swift \
  tShot/Domain/DestructiveAction.swift \
  tShot/Domain/AppearanceMode.swift \
  tShot/Domain/HotKeyConflict.swift \
  tShot/Domain/HotKeyScheme.swift \
  tShot/Domain/LaunchAtLoginStore.swift \
  tShot/Domain/FirstLaunchGuide.swift \
  tShot/Domain/ScreenPermissionPromptPolicy.swift \
  tShot/Domain/MaskFocusPolicy.swift \
  tShot/Domain/PermissionResume.swift \
  Tests/Support/TestBed.swift \
  tShot/Domain/AutomationCommand.swift \
  tShot/Domain/ColorValueFormat.swift \
  tShot/Domain/ColorCopyFormatStore.swift \
  tShot/Domain/UsageRanking.swift \
  tShot/Domain/StyleUsage.swift \
  tShot/Domain/RecentColorStore.swift \
  tShot/Domain/OCRPanelLayout.swift \
  tShot/Domain/OCRPanelStageState.swift \
  tShot/Domain/OCRTextFormatter.swift \
  tShot/Domain/OCRPanelPreferences.swift \
  tShot/Domain/OCRPanelConverge.swift \
  tShot/Domain/OCRDocumentFlow.swift \
  tShot/Domain/OCRImageBox.swift \
  tShot/Domain/CGImageCompactCopy.swift \
  tShot/Domain/LiveTextHelperMessages.swift \
  tShot/Domain/LiveTextSession.swift \
  tShot/Domain/LiveTextPanelLayout.swift \
  tShot/Domain/LiveTextRequestFiles.swift \
  tShot/Domain/LiveTextRequestWorkDirectory.swift \
  tShot/UI/LiveTextHelperClient.swift \
  Tests/Domain/GeometryTests.swift \
  Tests/Domain/AnnotationSessionTests.swift \
  Tests/Domain/HistoryTests.swift \
  Tests/Domain/HotKeyConfigTests.swift \
  Tests/Domain/HotKeySchemeTests.swift \
  Tests/Domain/SelectionShortcutsTests.swift \
  Tests/Domain/AnnotationToolsTests.swift \
  Tests/Capabilities/OCR/OCRTests.swift \
  Tests/Capabilities/OCR/OCRCropTests.swift \
  Tests/Capabilities/OCR/OCRStagedTests.swift \
  Tests/Domain/OCRImageBoxTests.swift \
  Tests/Domain/CGImageCompactCopyTests.swift \
  Tests/Capabilities/LongCapture/StitchTests.swift \
  Tests/Capabilities/LongCapture/BlockRegistrationTests.swift \
  Tests/Capabilities/LongCapture/LongCaptureSessionTests.swift \
  Tests/Capabilities/LongCapture/LongCaptureCaptureTests.swift \
  Tests/Capabilities/LongCapture/LongCaptureStreamTests.swift \
  Tests/Capabilities/LongCapture/LongCapturePreviewLayoutTests.swift \
  Tests/Capabilities/LongCapture/CanvasBufferTests.swift \
  Tests/Capabilities/LongCapture/LongCaptureHelperTests.swift \
  Tests/Capabilities/LongCapture/LongCaptureEscapeTests.swift \
  Tests/Domain/AnnotationPainterTests.swift \
  Tests/Domain/ExportColorSpaceTests.swift \
  Tests/Domain/ExportDecorationTests.swift \
  Tests/Domain/PickerPresetsTests.swift \
  Tests/Domain/MeasureAnnotationTests.swift \
  Tests/Domain/DocumentModelTests.swift \
  Tests/Domain/ToolbarLayoutTests.swift \
  Tests/Domain/OutputTests.swift \
  Tests/Domain/ClipboardEncodingTests.swift \
  Tests/Domain/StylePersistenceTests.swift \
  Tests/Domain/UsageRankingTests.swift \
  Tests/Domain/SelectionInteractionTests.swift \
  Tests/Domain/SelectionDragStateTests.swift \
  Tests/Domain/SelectionTooltipStateTests.swift \
  Tests/Domain/ColorPickerStateTests.swift \
  Tests/Domain/TextEditingStateTests.swift \
  Tests/Domain/SelectionSnapTests.swift \
  Tests/Domain/SelectionNumericEditTests.swift \
  Tests/Domain/WindowCapturePickerTests.swift \
  Tests/Domain/WindowCandidateLoadSchedulerTests.swift \
  Tests/Domain/OwnAppWindowFilterTests.swift \
  Tests/Domain/ColorMagnifierTests.swift \
  Tests/Domain/SelectionCursorTests.swift \
  Tests/Domain/SelectionOverlayLayoutTests.swift \
  Tests/Domain/ScreenSnapshotTests.swift \
  Tests/Domain/L10nTooltipTests.swift \
  Tests/Domain/AccessibilityItemsTests.swift \
  Tests/Domain/AccessibilityElementCacheTests.swift \
  Tests/Domain/AccessibilityAuditTests.swift \
  Tests/Domain/AppearanceThemeTests.swift \
  Tests/Domain/DestructiveStyleTests.swift \
  Tests/Capabilities/Recording/RecordingTests.swift \
  Tests/Capabilities/Recording/RecordingStartConcurrencyTests.swift \
  Tests/Capabilities/Recording/RecordingAudioTests.swift \
  Tests/Capabilities/Recording/RecordingTimelineTests.swift \
  Tests/Capabilities/Recording/RecordHelperTests.swift \
  Tests/Capabilities/UIHelper/UIHelperTests.swift \
  Tests/Capabilities/Recording/RecordingTrimExportTests.swift \
  Tests/Capabilities/Recording/ExportHelperTests.swift \
  Tests/Domain/RecordingTrimTests.swift \
  Tests/Domain/RecordingOverlayTests.swift \
  Tests/Domain/ShelfStoreTests.swift \
  Tests/Domain/OutputPreferencesTests.swift \
  Tests/Domain/OutputTransformTests.swift \
  Tests/Domain/FileNameTemplateTests.swift \
  Tests/Domain/OutputFormatTests.swift \
  Tests/Domain/ThumbnailNotificationTests.swift \
  Tests/Domain/HotKeyConflictTests.swift \
  Tests/Domain/HotKeyRecordingTests.swift \
  Tests/Domain/ConfigRobustnessTests.swift \
  Tests/Domain/LaunchGuideDiagnosticsTests.swift \
  Tests/Domain/StatusBarVisibilityTests.swift \
  Tests/Domain/PermissionResumeTests.swift \
  Tests/Domain/StatusBarIconTests.swift \
  Tests/Domain/CrossScreenComposeTests.swift \
  Tests/Domain/CrossScreenStitchTests.swift \
  Tests/Domain/CrossScreenCombineTests.swift \
  Tests/Domain/MultiWindowCaptureTests.swift \
  Tests/Domain/PinOpacityTests.swift \
  Tests/Domain/PinControlTests.swift \
  Tests/Domain/HelperWriteChannelTests.swift \
  Tests/Domain/UpdateSupportTests.swift \
  Tests/Domain/AppVariantTests.swift \
  Tests/Domain/InstallScriptTests.swift \
  Tests/Domain/VersionedSnapshotStoreTests.swift \
  Tests/Domain/SettingsFormLayoutTests.swift \
  Tests/Domain/MicrophoneDevicePickerTests.swift \
  Tests/Capabilities/Translation/TranslationTests.swift \
  Tests/Domain/ColorToolsTests.swift \
  Tests/Domain/AutomationCommandTests.swift \
  Tests/Domain/OCRPanelLayoutTests.swift \
  Tests/Capabilities/OCR/OCRTextFormattingTests.swift \
  Tests/Capabilities/OCR/OCRPanelOptionsTests.swift \
  Tests/Capabilities/OCR/OCRPanelConvergeTests.swift \
  Tests/Domain/LiveTextTests.swift \
  Tests/Domain/WatermarkTests.swift \
  Tests/Domain/HistoryDateFormatTests.swift \
  Tests/Domain/FontCatalogTests.swift \
  Tests/Domain/SandboxMigrationTests.swift \
  Tests/Support/main.swift \
  -o "$OUT_DIR/tests"

echo "==> 运行测试"
if [ "$CHECK_DOCS" = "0" ]; then
  "$OUT_DIR/tests"
else
  TEST_LOG="$(mktemp "${TMPDIR:-/tmp}/tshot-tests.XXXXXX")"
  trap 'rm -f "$TEST_LOG"' EXIT
  "$OUT_DIR/tests" | tee "$TEST_LOG"
  echo "==> 校验文档测试计数（docs/TESTING.md）"
  python3 - "$TEST_LOG" docs/TESTING.md <<'PY'
import re
import sys

log_path, doc_path = sys.argv[1], sys.argv[2]
log = open(log_path, encoding="utf-8").read()
counts = [int(m.group(1)) for m in re.finditer(r"(\d+) 项断言全部通过", log)]
groups, total = len(counts), sum(counts)
doc = open(doc_path, encoding="utf-8").read()
match = re.search(r"当前共 (\d+) 个测试组、(\d+) 项断言", doc)
if not match:
    sys.exit("错误：docs/TESTING.md 里找不到「当前共 N 个测试组、M 项断言」")
doc_groups, doc_total = int(match.group(1)), int(match.group(2))
if (doc_groups, doc_total) != (groups, total):
    sys.exit(
        f"错误：docs/TESTING.md 的测试计数已过时：文档写 {doc_groups} 组 / {doc_total} 项，"
        f"实际是 {groups} 组 / {total} 项。请同步那一段（顺便补上新增测试组的说明）。"
    )
print(f"✅ 文档测试计数一致：{groups} 组 / {total} 项")
PY
fi
