import XCTest

/// 把仓库里已有的自定义断言包成 XCTest 用例。
///
/// `Tests/*.swift` 里每个 `runXxxTests()` 都跑一组断言并返回「失败条数」，
/// 所以这里每个测试组一个 `func`，内部只断言返回值为 0。
/// 断言逻辑与 `scripts/test.sh`（swiftc 命令行）完全共用同一份 `Tests/` 代码，不重复实现。
/// 说明：`Tests/main.swift`（命令行入口，有顶层代码）不参与本 target。
final class tShotHarnessTests: XCTestCase {
    override func setUp() {
        super.setUp()
        resetSharedTestDefaults()   // 每个用例前复位共享偏好（与 scripts/test.sh 入口一致）
    }

    func testOutputTransform() {
        XCTAssertEqual(runOutputTransformTests(), 0, "整图变换（旋转/翻转）断言有失败")
    }

    func testFileNameTemplate() {
        XCTAssertEqual(runFileNameTemplateTests(), 0, "文件名模板断言有失败")
    }

    func testStatusBarIcon() {
        XCTAssertEqual(runStatusBarIconTests(), 0, "状态栏图标断言有失败")
    }

    func testStatusBarVisibility() {
        XCTAssertEqual(runStatusBarVisibilityTests(), 0, "状态栏显示/隐藏断言有失败")
    }

    func testGeometry() {
        XCTAssertEqual(runGeometryTests(), 0, "选区几何断言有失败")
    }

    func testAnnotationSession() {
        XCTAssertEqual(runAnnotationSessionTests(), 0, "标注会话断言有失败")
    }

    func testHistory() {
        XCTAssertEqual(runHistoryTests(), 0, "撤销/重做历史断言有失败")
    }

    func testHotKeyConfig() {
        XCTAssertEqual(runHotKeyConfigTests(), 0, "快捷键配置断言有失败")
    }

    func testHotKeyScheme() {
        XCTAssertEqual(runHotKeySchemeTests(), 0, "快捷键方案（预设 / 迁移 / 切换回滚 / 冲突）断言有失败")
    }

    func testSelectionShortcuts() {
        XCTAssertEqual(runSelectionShortcutsTests(), 0, "工具区快捷键断言有失败")
    }

    func testAnnotationTools() {
        XCTAssertEqual(runAnnotationToolsTests(), 0, "标注工具断言有失败")
    }

    func testOCR() {
        XCTAssertEqual(runOCRTests(), 0, "OCR 断言有失败")
    }

    func testOCRStaged() {
        XCTAssertEqual(runOCRStagedTests(), 0, "OCR 两段式断言有失败")
    }

    func testStitch() {
        XCTAssertEqual(runStitchTests(), 0, "长截图拼接断言有失败")
    }

    func testBlockRegistration() {
        XCTAssertEqual(runBlockRegistrationTests(), 0, "块级 ZNCC 配准断言有失败")
    }

    func testLongCaptureSession() {
        XCTAssertEqual(runLongCaptureSessionTests(), 0, "长截图会话断言有失败")
    }

    func testLongCaptureCapture() {
        XCTAssertEqual(runLongCaptureCaptureTests(), 0, "长截图抓帧断言有失败")
    }

    func testLongCaptureStream() {
        XCTAssertEqual(runLongCaptureStreamTests(), 0, "长截图流式抓帧断言有失败")
    }

    func testLongCapturePreviewLayout() {
        XCTAssertEqual(runLongCapturePreviewLayoutTests(), 0, "长截图预览布局断言有失败")
    }

    func testCanvasBuffer() {
        XCTAssertEqual(runCanvasBufferTests(), 0, "画布存储断言有失败")
    }

    func testLongCaptureHelper() {
        XCTAssertEqual(runLongCaptureHelperTests(), 0, "长截图 helper 协议断言有失败")
    }

    func testLongCaptureEscape() {
        XCTAssertEqual(runLongCaptureEscapeTests(), 0, "长截图 Esc 取消断言有失败")
    }

    func testLiveText() {
        XCTAssertEqual(runLiveTextTests(), 0, "选字 helper 断言有失败")
    }

    func testOCRCrop() {
        XCTAssertEqual(runOCRCropTests(), 0, "OCR 裁剪断言有失败")
    }

    func testOCRImageBox() {
        XCTAssertEqual(runOCRImageBoxTests(), 0, "OCR 选区图保管盒断言有失败")
    }

    func testCGImageCompactCopy() {
        XCTAssertEqual(runCGImageCompactCopyTests(), 0, "CGImage 紧致拷贝断言有失败")
    }

    func testAnnotationPainter() {
        XCTAssertEqual(runAnnotationPainterTests(), 0, "AnnotationPainter 断言有失败")
    }

    func testDocumentModel() {
        XCTAssertEqual(runDocumentModelTests(), 0, "文档模型断言有失败")
    }

    func testToolbarLayout() {
        XCTAssertEqual(runToolbarLayoutTests(), 0, "工具栏布局断言有失败")
    }

    func testScreenshotOutput() {
        XCTAssertEqual(runScreenshotOutputTests(), 0, "截图输出断言有失败")
    }

    func testClipboardEncoding() {
        XCTAssertEqual(runClipboardEncodingTests(), 0, "剪贴板编码断言有失败")
    }

    func testStylePersistence() {
        XCTAssertEqual(runStylePersistenceTests(), 0, "工具样式持久化断言有失败")
    }

    func testUsageRanking() {
        XCTAssertEqual(runUsageRankingTests(), 0, "使用习惯排行断言有失败")
    }

    func testSelectionInteraction() {
        XCTAssertEqual(runSelectionInteractionTests(), 0, "选区交互判定断言有失败")
    }

    func testSelectionDragState() {
        XCTAssertEqual(runSelectionDragStateTests(), 0, "手势临时状态断言有失败")
    }

    func testSelectionTooltipState() {
        XCTAssertEqual(runSelectionTooltipStateTests(), 0, "悬停气泡状态机断言有失败")
    }

    func testColorPickerState() {
        XCTAssertEqual(runColorPickerStateTests(), 0, "色盘 HSV 状态断言有失败")
    }

    func testTextEditingState() {
        XCTAssertEqual(runTextEditingStateTests(), 0, "文本编辑状态断言有失败")
    }

    func testSelectionSnap() {
        XCTAssertEqual(runSelectionSnapTests(), 0, "选区吸附断言有失败")
    }

    func testSelectionNumericEdit() {
        XCTAssertEqual(runSelectionNumericEditTests(), 0, "选区数值精确输入断言有失败")
    }

    func testColorMagnifier() {
        XCTAssertEqual(runColorMagnifierTests(), 0, "放大镜断言有失败")
    }

    func testSelectionCursor() {
        XCTAssertEqual(runSelectionCursorTests(), 0, "光标断言有失败")
    }

    func testSelectionOverlayLayout() {
        XCTAssertEqual(runSelectionOverlayLayoutTests(), 0, "遮罩布局断言有失败")
    }

    func testScreenSnapshot() {
        XCTAssertEqual(runScreenSnapshotTests(), 0, "冻结快照断言有失败")
    }


    func testL10nTooltip() {
        XCTAssertEqual(runL10nTooltipTests(), 0, "文案与悬停说明断言有失败")
    }

    func testAccessibilityItems() {
        XCTAssertEqual(runAccessibilityItemsTests(), 0, "无障碍元素断言有失败")
    }

    func testAccessibilityElementCache() {
        XCTAssertEqual(runAccessibilityElementCacheTests(), 0, "虚拟无障碍元素缓存断言有失败")
    }

    func testRecording() {
        XCTAssertEqual(runRecordingTests(), 0, "录屏断言有失败")
    }

    func testRecordingStartConcurrency() {
        XCTAssertEqual(runRecordingStartConcurrencyTests(), 0, "录屏起步并发断言有失败")
    }

    func testRecordingAudio() {
        XCTAssertEqual(runRecordingAudioTests(), 0, "录音混音断言有失败")
    }

    func testRecordingTimeline() {
        XCTAssertEqual(runRecordingTimelineTests(), 0, "录屏时间轴断言有失败")
    }

    func testRecordingOverlay() {
        XCTAssertEqual(runRecordingOverlayTests(), 0, "录制叠加层断言有失败")
    }

    func testRecordHelper() {
        XCTAssertEqual(runRecordHelperTests(), 0, "录屏 helper 断言有失败")
    }

    func testUIHelper() {
        XCTAssertEqual(runUIHelperTests(), 0, "界面 helper 断言有失败")
    }

    func testWindowCandidateLoadScheduler() {
        XCTAssertEqual(runWindowCandidateLoadSchedulerTests(), 0, "遮罩候选窗口延后加载状态机断言有失败")
    }

    func testRecordingTrim() {
        XCTAssertEqual(runRecordingTrimTests(), 0, "录屏裁剪区间断言有失败")
    }

    func testRecordingTrimExport() {
        XCTAssertEqual(runRecordingTrimExportTests(), 0, "录屏裁剪导出断言有失败")
    }

    func testShelfStore() {
        XCTAssertEqual(runShelfStoreTests(), 0, "截图暂存断言有失败")
    }

    func testCrossScreenCompose() {
        XCTAssertEqual(runCrossScreenComposeTests(), 0, "跨屏合成断言有失败")
    }

    func testCrossScreenStitch() {
        XCTAssertEqual(runCrossScreenStitchTests(), 0, "跨屏拼接断言有失败")
    }

    func testMultiWindowCapture() {
        XCTAssertEqual(runMultiWindowCaptureTests(), 0, "多窗口截图断言有失败")
    }

    func testCrossScreenCombine() {
        XCTAssertEqual(runCrossScreenCombineTests(), 0, "跨屏拼接断言有失败")
    }

    func testPinOpacity() {
        XCTAssertEqual(runPinOpacityTests(), 0, "贴图透明度断言有失败")
    }

    func testHelperWriteChannel() {
        XCTAssertEqual(runHelperWriteChannelTests(), 0, "helper 客户端写通道断言有失败")
    }

    func testOutputPreferences() {
        XCTAssertEqual(runOutputPreferencesTests(), 0, "输出偏好断言有失败")
    }

    func testOutputFormat() {
        XCTAssertEqual(runOutputFormatTests(), 0, "输出格式与录屏输出断言有失败")
    }

    func testThumbnailNotification() {
        XCTAssertEqual(runThumbnailNotificationTests(), 0, "缩略通知断言有失败")
    }

    func testHotKeyConflict() {
        XCTAssertEqual(runHotKeyConflictTests(), 0, "快捷键冲突断言有失败")
    }

    func testConfigRobustness() {
        XCTAssertEqual(runConfigRobustnessTests(), 0, "配置健壮性断言有失败")
    }

    func testLaunchGuideDiagnostics() {
        XCTAssertEqual(runLaunchGuideDiagnosticsTests(), 0, "首次引导/开机自启/诊断信息断言有失败")
    }

    func testUpdateSupport() {
        XCTAssertEqual(runUpdateSupportTests(), 0, "更新器配置 / 9 语言文案断言有失败")
    }

    func testAppVariant() {
        XCTAssertEqual(runAppVariantTests(), 0, "双变体（direct / store）entitlements / Info.plist / 脚本 / 编译裁剪断言有失败")
    }

    func testInstallScript() {
        XCTAssertEqual(runInstallScriptTests(), 0, "一行安装脚本（模板 / 渲染 / 发版接线 / 行为）断言有失败")
    }

    func testWindowCapturePicker() {
        XCTAssertEqual(runWindowCapturePickerTests(), 0, "窗口截图选取断言有失败")
    }

    func testColorTools() {
        XCTAssertEqual(runColorToolsTests(), 0, "取色格式 / 最近取色历史断言有失败")
    }

    func testVersionedSnapshotStore() {
        XCTAssertEqual(runVersionedSnapshotStoreTests(), 0, "版本化快照传输层断言有失败")
    }

    func testSettingsFormLayout() {
        XCTAssertEqual(runSettingsFormLayoutTests(), 0, "设置页自动排版断言有失败")
    }

    func testTranslation() {
        XCTAssertEqual(runTranslationTests(), 0, "翻译方向 / 批量回填 / 语种识别断言有失败")
    }

    func testAutomationCommand() {
        XCTAssertEqual(runAutomationCommandTests(), 0, "系统自动化入口解析 / 互斥断言有失败")
    }

    func testAccessibilityAudit() {
        XCTAssertEqual(runAccessibilityAuditTests(), 0, "无障碍补充检查（对比度 / 透明度 / 焦点 / 浮窗）断言有失败")
    }

    func testAppearanceTheme() {
        XCTAssertEqual(runAppearanceThemeTests(), 0, "外观主题（三态 / 深浅调色板 / 持久化 / 缓存 key）断言有失败")
    }

    func testDestructiveStyle() {
        XCTAssertEqual(runDestructiveStyleTests(), 0, "破坏性操作危险样式（色板对比度 / 确认框角色 / 按钮与菜单 / 贴图菜单 / 译文）断言有失败")
    }

    func testPermissionResume() {
        XCTAssertEqual(runPermissionResumeTests(), 0, "授权后自动继续（偏好 / 等待状态机）断言有失败")
    }

    func testHotKeyRecordingArbiter() {
        XCTAssertEqual(runHotKeyRecordingArbiterTests(), 0, "热键录制互斥仲裁断言有失败")
    }

    func testHotKeyApply() {
        XCTAssertEqual(runHotKeyApplyTests(), 0, "热键注册失败回滚断言有失败")
    }

    func testOCRPanelLayout() {
        XCTAssertEqual(runOCRPanelLayoutTests(), 0, "OCR 按钮条 / 译文浮窗定位断言有失败")
    }

    func testOCRTextFormatting() {
        XCTAssertEqual(runOCRTextFormattingTests(), 0, "OCR 文本后处理（合段 / 英文标点）断言有失败")
    }

    func testOCRPanelOptions() {
        XCTAssertEqual(runOCRPanelOptionsTests(), 0, "OCR 面板增强开关断言有失败")
    }

    func testOCRPanelConverge() {
        XCTAssertEqual(runOCRPanelConvergeTests(), 0, "OCR 面板交互收敛（按钮 / 溢出菜单 / 文档归属）断言有失败")
    }

    func testMeasureAnnotation() {
        XCTAssertEqual(runMeasureAnnotationTests(), 0, "直线 / 测量（像素数值 / 刻度 / 标签位置 / Codable）断言有失败")
    }

    func testWatermark() {
        XCTAssertEqual(runWatermarkTests(), 0, "水印断言有失败")
    }

    func testFontCatalog() {
        XCTAssertEqual(runFontCatalogTests(), 0, "字体目录断言有失败")
    }

    func testExportHelper() {
        XCTAssertEqual(runExportHelperTests(), 0, "导出 helper（--export-helper 协议 / 生命周期 / 导出任务）断言有失败")
    }

    func testExportColorSpace() {
        XCTAssertEqual(runExportColorSpaceTests(), 0, "导出 / 合成色域透传断言有失败")
    }

    func testMicrophoneDevicePicker() {
        XCTAssertEqual(runMicrophoneDevicePickerTests(), 0, "设置页麦克风设备异步加载状态机断言有失败")
    }

    func testOwnAppWindowFilter() {
        XCTAssertEqual(runOwnAppWindowFilterTests(), 0, "自家窗口排除（helper 子进程）断言有失败")
    }

    func testPinControl() {
        XCTAssertEqual(runPinControlTests(), 0, "贴图悬浮控制面板 / 右键菜单 / 协议断言有失败")
    }

    func testExportDecoration() {
        XCTAssertEqual(runExportDecorationTests(), 0, "导出装饰（纸感版面 / 绘制 / 色域 / 持久化）断言有失败")
    }

    func testPickerPresets() {
        XCTAssertEqual(runPickerPresetsTests(), 0, "色盘预设色块 / 彩虹环 / 强调色 / 布局 / 无障碍断言有失败")
    }

    func testHistoryDateFormat() {
        XCTAssertEqual(runHistoryDateFormatTests(), 0, "历史窗口日期时间格式断言有失败")
    }

    func testSandboxMigration() {
        XCTAssertEqual(runSandboxMigrationTests(), 0, "双变体沙盒容器迁移（偏好 / 数据 / 幂等 / 失败重试）断言有失败")
    }
}
