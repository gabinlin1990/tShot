# 架构与设计

> 返回 [README](../README.md) · 其他文档：[功能详情](FEATURES.md) · [使用指南](USAGE.md) · [测试](TESTING.md)

## 目录结构（按职责分层）

源码按「可单测逻辑 / 界面 / 流程编排 / 能力层」分层，纯逻辑全部在 `tShot/Domain/`（与 `scripts/test.sh` 编译进测试二进制的文件一一对应）：

```
tShot/
├── App/                # 应用入口与 App 级基础设施
│   ├── main.swift、AppDelegate.swift（+Menu / +Pins / +Settings / +Capture / +Automation）
│   ├── AutomationIntents.swift（快捷指令 AppIntents + AppShortcutsProvider 薄壳）
│   ├── HotKeyCenter.swift、ScreenPermission.swift
│   └── LaunchAtLoginService.swift、FirstLaunchGuideWindowController.swift
├── Domain/             # 纯逻辑层（86 个文件，全部有/可写单测）
│   ├── 系统自动化：AutomationCommand（动作表 + tshot:// 解析 + AutomationBusyState / AutomationPolicy 互斥策略）
│   ├── 选区几何/交互/吸附/光标/放大镜/覆盖层布局：SelectionGeometry、SelectionInteraction、SelectionDragState（手势期临时状态）、SelectionTooltipState（悬停气泡状态机）、ColorPickerState（色盘 HSV 取值）、TextEditingState（文本编辑值状态）、SelectionSnap、SelectionCursor、ColorMagnifier、SelectionOverlayLayout、SelectionToolbarLayout、SelectionToolbarPainter(纯绘制参数)
│   ├── 跨屏合成：CrossScreenCompose、CrossScreenCombine（两块屏各一个选区的拼接：按屏幕位置 / 选择顺序、1x+2x 归一、空白透明；`viewToCanvasTransform` / `canvasAnnotations` 把各屏视图标注换算到拼接画布点坐标）
│   ├── 多窗口截图：MultiWindowCapture（选中窗口 / 桌面底板 / 画布并集、前后层级、出图方式与选择条布局）、MultiWindowCompose（独立截图：完整窗口网格平铺方案 + 拼图 / 壁纸底板 / 空白透明 + 窗口视图标注 → 平铺画布换算 `viewToCanvasTransform` / `canvasAnnotations`；按实际遮罩出图 maskedImage）
│   ├── 标注模型与渲染：Annotation*（含 Codable；`Annotation.mapped(by:)` 合成画布坐标映射，线宽/字号/颜色/id 不变）、AnnotationGeometry、AnnotationDocument、AnnotationSession、AnnotationPainter、AnnotationRenderer、TextBoxRenderer
│   ├── 持久化：VersionedSnapshotStore（版本化 JSON 快照唯一传输层：protocol VersionedSnapshot + encode/decode/load/save/clear，11 个 store 共用，不碰字段语义）
│   ├── 设置页排版：SettingsFormLayout（行高由界面按字体实测传入；分区高度 / 页面高度 / 行与分区槽位自上而下计算，文案换行自动撑高、不重叠）
│   ├── 截图/输出：CaptureGeometry、ScreenSnapshot（原始分辨率冻结快照：整屏原图 1:1 存 mmap 临时映射、遮罩底图原生像素显示）、ScreenshotOutput、CaptureDocument（可编辑截图文档：未标注源图 + 选区 + 矢量标注 + 整图变换，版本化 JSON 编解码 / 合法性校验；标注与变换的 Codable；`CaptureEditorPolicy` 大图像素阈值；`ComposedCanvasGeometry` 合成画布视图点 → 画布点换算）、ShelfStore（暂存读写 + 可编辑文档 / 源图读写 + 历史两阶段原子原地更新 + 源图 / 成品 PNG 容量预算清理 + 孤儿回收 + 变更通知 `didChangeNotification`）、OutputPreferencesStore、OutputNotice、ThumbnailNotificationLayout、PinOpacity、PinSummary
│   ├── 输出格式/录屏输出：OutputFormat（ImageFormat / ImageQuality / VideoFormat / RecordingSaveBehavior + 国际化 helpText / samplingRateHelpText）、RecordingOutputPreferencesStore（录屏输出偏好 v1 快照，含 GIF 采样率与 formatSummary）、RecordingOutput（直存目录 / 剪贴板）
│   ├── 长截图/录屏纯逻辑入口：LongCapturePreviewLayout、RecordingOptionsStore、L10n / L10nCatalog（中英源码 + `%@` 占位符 + 9 份译文表，11 种界面语言）、HotKeyConfig、HotKeyConflict、SelectionShortcuts（键位唯一事实源 + 录制校验 + 版本化 JSON 持久化 + 各语言标题/说明/速查行）、ToolStyleStore、HistoryStack、StatusBar*、DiagnosticsReport、FirstLaunchGuide、LaunchAtLoginStore、NSScreen+Display、PanelStyle（含 Reduce Motion 时长判定 + Increase Contrast / Reduce Transparency 统一调色板 `DisplayOptions` / `Palette`）
├── UI/                 # AppKit 视图与窗口控制器
│   ├── SelectionView（+Layers 分层渲染 / +Annotations / +Interaction / +AnnotationEditing / +Keyboard / +Overlay / +Styling / +ShortcutHelp / +NumericEdit）、MaskWindow、SelectionCursor+AppKit
│   ├── 无障碍：SelectionView+Accessibility、AccessibilitySupport（虚拟 NSAccessibilityElement + VoiceOver announcement / 焦点环统一出口）；录屏控制条 / 预览裁剪条 / 状态项 / 输出提示、OCR 进度与结果、历史网格 / 空态、长截图预览面板均带键盘焦点循环与 VoiceOver 标签；`PanelStyle.refreshAppearance()` 在系统辅助功能显示选项变化时重画所有浮窗
│   ├── FloatingPanel（无边框浮窗唯一配置入口：borderless+nonactivating、isFloatingPanel 先于 level、collectionBehavior 三件套）—— 控制条 / 倒计时 HUD / 通知 / 识别进度 / 预览 / 贴图共用
│   ├── SettingsWindowController（+Pages 表单自动排版：makeSection 收集行，addPopupRow / addCheckboxRow / addHint / addLabelRow / addButtonRow / addPairRow / addDirectoryControls 按内容实测行高，y / 分区高度交给 SettingsFormLayout）、SettingsSectionView、HelpButton（`?` 说明按钮：悬停 tooltip / 点击气泡 / 读屏同文案）、HotKeyRecorderView、SelectionShortcutRecorderView（选区快捷键键帽录制控件）、HistoryWindowController（+ 历史重编辑按钮 / OCR / 双击进编辑器）、DocumentEditorWindowController（普通窗口 + `SelectionView` 文档编辑模式承载 `CaptureDocument`，缩放适配屏幕）
│   ├── PinWindowController、PinManager（贴图 helper 客户端：镜像状态 + IPC）、PinHelperClient、LongCaptureHelperClient（长截图 helper 客户端：协议读写 + 导出请求配对 + 意外退出收尾）、LongCapturePreviewPanel、WindowCandidateProvider
│   ├── RecordingControlPanel、RecordingFramePanel、RecordingStatusItemController、RecordingPreviewWindowController、ClickHighlightController、RecordingAnnotationController（实时标注画布 + 工具条）、RecordingKeystrokeMonitor（全局按键监听）、RecordingAudioMeterController（音量表浮窗）
│   ├── OCRProgressHUD（识别进度浮窗）、OCRResultPanelController（识别结果浮窗：只显示 OCR 原文 + 「翻译」开关）、OCRTranslationPanelController（译文浮窗：方向下拉 / 重试 / 复制译文，贴主面板弹出）
│   ├── AutomationToastController（自动化入口错误轻提示，顶部居中、非阻塞）
│   └── ThumbnailNotificationController（缩略通知浮窗；带可编辑文档时右下角「编辑」按钮直接开历史编辑器）
├── Flows/              # 流程编排（把能力层 + 界面串起来）
│   ├── CaptureFlowController.swift（截图：冻结屏 → 遮罩 → 取消/保存/贴图/长截图/跨屏合成/自存/通知，确认时把可编辑文档（单屏普通截图 / 全屏 / 窗口直达 / 重复上次选区 / 跨屏拼成一张与分别当两次 / 多窗口独立 / 按实际遮罩出图）附着到暂存条目；`start(ocr:)` 全局 OCR 选区自动识别；确认 / 复制 / 贴图 / 保存入口统一 `isFinalizing` 重入守卫，整图编码 / 写盘 / 暂存走 `CaptureOutputWork` 后台串行队列）
│   ├── DocumentEditFlowController.swift（历史重编辑流程：读文档 + 源图 → 打开编辑器 → 确认 / 保存 / 贴图 / 复制时重新渲染、原地更新暂存并复用确认动作输出；默认动作 `.save` 走保存面板、取消留编辑器）
│   ├── OCRSelectionService.swift（选区裁剪 → OCR 识别 → 结果浮窗 / 错误文案）
│   ├── RecordingFlowController.swift（+Preview / +Alerts；选区录屏 + 全屏 / 窗口录屏直达）
│   └── LongCaptureController.swift（长截图主进程编排：遮罩 + 左侧预览面板 + 滚轮方向提示 + 导出；抓帧 / 配准 / 画布在 helper 子进程的 `LongCaptureEngine`，这里只收 `canvas` 小字段与预览缩略图文件、导出时让 helper 写 PNG 再读回成品；完成 / 保存写入暂存时挂无标注可编辑文档，源图引用长图成品）
├── Capabilities/       # 能力层（可替换、不依赖界面）
│   ├── OCR/            # Vision 识别 + 裁剪 + 选项存储
│   ├── Translation/    # 系统 Translation 翻译（macOS 15+，SwiftUI translationTask 宿主）+ 方向策略 + 按行批量回填 + 语种识别
│   ├── Capture/        # ScreenCapturer（冻结整屏抓取 + 按屏裁剪 + 自家窗口排除白名单）+ 长截图选区抓帧（轮询 / SCStream 流式）
│   ├── Recording/      # ScreenCaptureKit 流 + AVAssetWriter + 麦克风 + 音频混音 + 时间轴 + 录制器编排
│   └── LongCapture/    # 像素缓冲、帧间配准、拼接器、会话状态机、固定条带检测、抓帧节奏、流式抓帧 PTS 环 / 选帧与补拼管线；LongCaptureEngine（抓帧 + 配准 + 画布引擎，跑在 helper 子进程）+ LongCaptureHelper / LongCaptureHelperMessages（--longcapture-helper 子进程入口、JSON Lines 协议）
├── Assets.xcassets / Base.lproj
Config/Info.plist       # 静态 Info.plist：CFBundleURLTypes 注册 tshot://（其余键与旧生成值对齐）
Tests/                  # 所有测试代码（单个根目录，按模块分好）
├── Domain/             # 纯逻辑层断言（大部分 *Tests.swift 在这）
├── Capabilities/       # 能力层断言：OCR/ · Translation/ · Recording/ · LongCapture/
└── Support/            # main.swift（scripts/test.sh 的 CLI 入口）+ tShotHarnessTests.swift（Xcode 的 XCTest 壳）
scripts/                # test.sh（typecheck + 断言）、ci-local.sh（本地 CI：test.sh + xcodebuild test）、install-git-hooks.sh
docs/                   # 文档（本目录）
```

> 拆分说明：`SettingsWindowController` 拆出 `HotKeyRecorderView` / `SelectionShortcutRecorderView` / `SettingsSectionView`；`AppDelegate` 按职责拆成 `+Menu` / `+Pins` / `+Settings` / `+Capture`；`SelectionView+Interaction` 拆出 `+AnnotationEditing` / `+Keyboard` / `+ShortcutHelp`；`RecordingFlowController` 拆出 `+Preview` / `+Alerts`；`RecordingAudioMixer` 拆出 `RecordingAudioChunk` / `RecordingAudioPCM` / `RecordingAudioMixer` 三个文件。

## 系统级自动化入口

```
快捷指令 AppIntents / tshot:// URL
  → AutomationURLParser 解析成 AutomationCommand（8 个动作，`Domain/AutomationCommand.swift`）
  → AppDelegate+Automation 统一路由：URL 来源先过 `AutomationURLPolicy` 确认（快捷指令跳过；默认需确认，允许一次 / 总是允许 / 拒绝，默认拒绝；仅总是允许持久化）；AutomationPolicy 按各 flow 的 isBusy 判互斥（忙碌拒绝）
  → 复用现有入口方法（startCapture / startFullScreenCapture / startWindowCapture / startOCR /
    startColorPicker / pinLatestScreenshot / openHistoryWindow / repeatLastCapture）
```

- URL Scheme 注册在静态 `Config/Info.plist` 的 `CFBundleURLTypes`（scheme `tshot`），`application(_:open:)` 接收；未完成启动前先缓存，`applicationDidFinishLaunching` 末尾补发。
- 快捷指令（`App/AutomationIntents.swift`）：每个动作一个 `AppIntent`，只把命令交给同一路由；标题 / 描述 / 短语走系统本地化资源（en / zh-Hans `Localizable.strings`），不另起业务文案。
- 只触发不返回结果；录制控制不在自动化动作表内。
- 互斥：8 个动作都要求流程空闲（`AutomationCommand.requiresIdleFlows == true`，贴图 / 历史窗口在截图 / 录屏 / 取色占用时也拒绝）；冷启动未就绪前的命令进 `PendingAutomationQueue`（上限 8，超限丢最旧并保留原始来源 `.url` / `.shortcut` 与顺序），快捷指令未就绪时返回 `.appNotReady`（命令仍入队等待补发）。
- 确认：`AutomationURLPolicy`（纯逻辑可单测）——`tshot://` URL 可被任意本机进程 / 网页触发，默认需要用户确认；主线程弹确认框默认「拒绝」（Return / Esc / 关窗都是拒绝），可选「允许一次」或「总是允许」；仅「总是允许」写 `UserDefaults`（`tShot.automation.urlAllowAlways`）后续直接放行，快捷指令来源不弹确认；忙碌时直接按互斥拒绝、不弹确认框。

## 能力层一览

- **OCR**（`Capabilities/OCR/`）：`OCRModels`（含 `OCRDependency` 依赖库 / 最低版本）/ `OCRLanguage`（20 种主流识别语言目录 + 按系统 Vision 支持过滤）/ `OCRGeometry` / `OCRRecognizing` / `VisionOCRRecognizer`（helper 子进程 60 秒超时 / 取消统一终止，宽限期后 SIGKILL、continuation 只 resume 一次）/ `OCRService`（调用前依赖校验）/ `OCRHelper`（直启纵深防御：校验父进程可执行文件 = 自身 + 环境标记；请求 / 输入文件须在当前用户 0700 私有目录、0600 单链接普通文件且输入同目录，请求 ≤ 256 KB）/ `OCRCrop` / `OCROptionsStore`（精度 + 识别语言快照）
- **Pin**（`Capabilities/Pin/`）：贴图窗口整体跑在 helper 子进程里 —— `PinHelper`（`--pin-helper` + `TSHOT_PIN_HELPER=1` 才启动，自己起一个 accessory 的 `NSApplication`；`PinHelperServer` 收 stdin 命令建 / 关 / 夹取 `PinWindowController`、监听窗口移动与缩放合并节流回 `frame`，最后一个 pin 关掉 0.3s 后 exit，读 stdin EOF 直接 exit 不留孤儿进程）、`PinHelperMessages`（`PinHelperMessage` + JSON Lines `PinHelperWire` + 增量切行 `PinHelperLineBuffer`，主进程与 helper 共用）。贴图开着时窗口 backing（每张 ~18.5MB IOSurface）算在 helper 头上，主进程只在 `PinManager` 留镜像（编号 / 尺寸 / 位置 / 不透明度 / 穿透 / `windowNumber`），截图 / 长截图靠 `windowNumbers` 把贴图窗口算进画面
- **Translation**（`Capabilities/Translation/`）：`TranslationModels`（语种 / 方向 / 可用状态 / `TranslationDirectionPolicy` 方向策略 / `TranslationBatchPlanner` 按行批量回填 / `TranslationFailure`）/ `TranslationLanguageDetector`（NaturalLanguage 本机识别文本语种）/ `TextTranslating`（窄协议）/ `TranslationService`（按系统版本造翻译器，macOS 14 返回 nil）/ `SystemTextTranslator`（macOS 15+：`LanguageAvailability` 判方向可用状态，借透明 SwiftUI `.translationTask` 宿主取得 `TranslationSession` 批量翻译；界面侧不直接 import Translation / SwiftUI）
- **Capture**（`Capabilities/Capture/`）：`ScreenCapturer`（逐屏冻结截图 / 按像素矩形裁剪 / 自家窗口排除白名单 / 多窗口 `captureWindows` 一次列内容逐窗抓完整窗口）、`ScreenRegionCapturer`（长截图选区抓帧源：缓存 filter + `sourceRect` 只抓选区，`preparePlan` 供轮询与流式共用）、`ScreenRegionStreamCapturer`（长截图期间的 `SCStream` 连续抓帧源：只交 `.complete` 帧的 `(PTS, CVPixelBuffer)`，`onReady` 在 `startCapture` **之前**把选区像素尺寸交给上层，首帧边框自检，起流失败 / `didStopWithError` 通知上层回退轮询）、`StreamFrameImage`（`CVPixelBuffer` → `CGImage` 零拷贝桥 + 行 / 列指纹）、`DesktopWallpaper`（多窗口「桌面壁纸当底板」：按屏读桌面壁纸 aspect-fill 到画布像素尺寸）
- **OCR 界面与编排**（不在能力层）：`OCRProgressHUD`、`OCRResultPanelController`（`UI/`，只显示 OCR 原文 + 「翻译」开关；开关按下时弹 `OCRTranslationPanelController` 译文浮窗，方向下拉 / 重试 / 复制译文都在浮窗里；按钮条最小宽度与译文浮窗定位的纯几何在 `Domain/OCRPanelLayout`）、`OCRSelectionService`（`Flows/`，给结果浮窗注入 `TranslationService.makeTranslator()`）
- **Recording**（`Capabilities/Recording/`）：`RecordingModels` / `RecordingGeometry` / `VideoFrameWriting` / `AssetWriterVideoWriter` / `GIFVideoWriter.swift` 里的 `AnimatedImageVideoWriter`（ImageIO 增量写 GIF / HEIC 动图，按采样率抽帧）/ `ScreenStreaming` / `ScreenCaptureKitStream` / `ScreenRecorder`(+Live) / `ScreenRecorder+Timeline` / `RecordHelper`（录屏子进程：`--record-helper` + `TSHOT_RECORD_HELPER=1` 才启动，自己起 accessory 的 `NSApplication`；`RecordHelperServer` 收 stdin 命令驱动 `ScreenRecorder.live()` 与录屏 UI 窗口（控制条 / 红框 / 点击光圈 / 实时标注 / 音量表 / 按键监听 / 录后预览裁剪，都与主进程共用同一套 `UI/Recording*` 类）；回 startResult / stopResult / cancelDone / streamFailure / audioLevel 与 UI 回执 controlStart / controlStop / controlCancel / controlOptions / previewSave / previewDiscard；会话与 UI 都结束 1.5s 后自行 exit，stdin EOF 立即 exit） / `RecordHelperMessages`（`RecordHelperMessage` + JSON Lines `RecordHelperWire` + 增量切行 `RecordHelperLineBuffer` + `RecordHelperErrorPayload` 错误往返 + 主进程侧会话状态机 `RecordHelperSessionState` + UI 记账 `RecordHelperUIState`） / `MicrophoneCapture`（含 `MicrophoneDeviceCatalog` 设备枚举）/ `MicrophonePolicy` / `CameraCapture`（摄像头画中画采样）/ `RecordingOverlayState`（线程安全叠加层状态）/ `RecordingCompositor`（32BGRA 帧上烧录实时标注 / 按键 / 画中画）/ `RecordingAudioChunk` / `RecordingAudioPCM` / `RecordingAudioMixer` / `RecordingTimeline`；**录屏主体与录屏 UI 窗口都跑在 helper 子进程**（主进程 `UI/RecordHelperClient` 与 `Flows/RecordingFlowController` 只留流程状态机、倒计时计时、状态栏红色停止项、保存面板 / 落盘 / 裁剪导出与系统弹窗；控制条 / 红框 / 点击光圈 / 实时标注 / 音量表 / 按键监听 / 录后预览窗由 helper 建窗口并经事件回主进程，实时标注与按键直接写 helper 的 `RecordingOverlayState`（`overlay` 命令仍保留作兼容），摄像头由 helper 自己采集叠加；helper 从选区需要控制条起活到录后预览关闭，保存 / 丢弃 / 关窗后主进程关 stdin 让 helper 退出）；纯几何 / 文案在 `Domain/RecordingOverlayLayout`、`Domain/RecordingKeystroke`（含 `AudioLevelMeter`）
- **LongCapture helper**（`Capabilities/LongCapture/LongCaptureHelper.swift` + `LongCaptureEngine.swift` + `LongCaptureHelperMessages.swift`）：长截图会话整体跑在 helper 子进程里 —— `LongCaptureHelper`（`--longcapture-helper` + `TSHOT_LONGCAPTURE_HELPER=1` 才启动，**不建 `NSApplication`**：`dispatchMain()` 跑主队列 + `NSScreen.screens`（启动时在主队列预热首次查询）；`LongCaptureHelperServer` 收 stdin 命令驱动 `LongCaptureEngine`：SCStream / 轮询抓帧、配准、`CanvasBuffer` 画布、预览缩略图生成全在子进程，读 stdin EOF 直接 exit 不留孤儿进程）、`LongCaptureHelperMessages`（`LongCaptureHelperMessage` + JSON Lines `LongCaptureHelperWire` + `LongCaptureHelperLineBuffer` + 主进程侧纯状态机 `LongCaptureHelperExportTable` / `LongCaptureHelperLifecycle`）。主进程只保留遮罩 / 预览面板 / 滚轮监听 / 导出：helper 每次只回小字段 + 面板视口大小的预览缩略图文件（双槽交替原子写，`preview-<0|1>.rgba`），成品由 helper 写成工作目录里的 PNG（`export-N.png`），主进程 `CGImageSource` 懒解码读回；helper 崩溃 / 被杀时主进程把挂起导出收成 nil、关浮窗、弹明确错误并回调 `onFinish`
- **导出 helper**（`Capabilities/Recording/ExportHelper*.swift`）：GIF / HEIC 动图导出（`RecordingTrimmer` 的 ImageIO 逐帧解码 + 整段编码缓冲，长动图峰值可达几百 MB）搬进一次性子进程 —— `ExportHelper`（`--export-helper` + `TSHOT_EXPORT_HELPER=1` 才启动，不建 NSApplication；`ExportHelperServer` 读 stdin 的请求行、跑 `ExportHelperJob`、写 stdout 的 `progress` / `completed` / `failed` 事件后 exit；stdin EOF 立刻删半成品退出，不留孤儿进程）、`ExportHelperMessages`（`ExportHelperRequest` / `ExportHelperMessage` + JSON Lines `ExportHelperWire` + 增量切行 `ExportHelperLineSplitter` / `ExportHelperMessageBuffer` + 请求校验 `validationFailure()`，主进程与 helper 共用）、`ExportHelperClient`（`RecordingExport.trimmed` 给 App 用：GIF / HEIC 起 helper，MP4 / HEVC 仍在本进程；输出路径 `tShot-trim-<UUID>.<ext>` 由主进程指定，取消关 stdin + SIGTERM、0.5s 后 SIGKILL，失败 / 取消删半成品）；`RecordingTrimmer.trimmed` 增加可选 `destination`（helper 指定输出路径）与 `onProgress`（逐帧上报）
- **界面 helper**（`Capabilities/UIHelper/UIHelperMessages.swift` + `UIHelper.swift`，主进程侧 `UI/UIHelperClient.swift` + `App/AppDelegate+UIHelper.swift`）：设置窗（`SettingsWindowController`）/ 历史窗（`HistoryWindowController`）/ 首次引导（`FirstLaunchGuideWindowController`）/ OCR 结果面板（`OCRResultPanelController`）这四个标准 AppKit 控件窗口整体跑在按需拉起的子进程里 —— `UIHelper`（`--ui-helper` + `TSHOT_UI_HELPER=1` 才启动，自己起一个 accessory 的 `NSApplication`，不建 AppDelegate / 状态栏 / 热键；`UIHelperServer` 收 stdin 命令开 / 关四个窗口，最后一个窗口关闭 3 秒后 exit、stdin EOF 立即 exit）、`UIHelperMessages`（`UIHelperMessage`：命令 openSettings / openHistory / openGuide / showOCRResult / ocrRefineState / ocrError / shelfDidChange；事件 windowOpened / windowClosed / applyHotKey / setHotKeysSuspended / resetToolStyles / checkForUpdates / statusBarVisibilityChanged / languageChanged / enforceSourceBudget / cancelPermissionResume / deleteShelfEntry / editShelfEntry / ocrShelfEntry / pinShelfEntry / revealShelfEntry / ocrRefine / ocrPanelClosed / setLaunchAtLogin / response + JSON Lines `UIHelperWire` + 增量切行 `UIHelperLineBuffer` + 窗口开合状态 `UIHelperWindowState` + 回应等待盒 `UIHelperReplyWaiter`）。主进程是状态 owner：helper 只建窗 / 展示，热键注册、状态栏 / 语言、暂存增删、贴图、编辑器、OCR 识别、开机自启、检查更新都发事件回主进程执行；需要结果的带 `requestID` 同步等 `response`（超时 3 秒兜底）；OCR 结果面板按会话编号与主进程 `OCRSelectionService` 配对（refine 三态 / panelClosed），降级选区图与精确任务仍留在主进程。主进程不再创建这些窗口 → 不再付 AppKit / CoreText 首窗缓存（首窗后地板 35–40MB → 冷启 14–18MB）
- **helper 客户端 stdin 写端（共享）**（`Domain/HelperWriteChannel.swift`）：贴图 / 导出 / 录屏三个 helper 客户端的命令写端统一走 `HelperStdinChannel` —— 子进程 `run()` 后把 `Pipe` 的写端 `dup` 一份（`CLOEXEC`，防被 helper 继承）交给 `HelperWriteChannel` 并立刻关掉 `Pipe` 自带的写端；`HelperWriteChannel` 用裸 POSIX fd + 一条串行队列把「写」和「关」严格 FIFO（`send` 一定先写完、`close` 才关管道；关后 `send` 丢弃；`F_SETNOSIGPIPE` + 写失败丢弃，不抛 ObjC 异常）、`close` 幂等、`deinit` 兜底关 fd。取代原先「`send` 把 JSON 行异步排在队列上 + 另一处直接 `NSFileHandle.close()`」的竞态（排队的写命中已关句柄会抛 `NSFileHandleOperationException` → SIGABRT）
- **LongCapture**（`Capabilities/LongCapture/`）：`LongCaptureModels` / `PixelBuffer` / `ScrollStitch` / `LongImageStitcher` / `LongCaptureSession` / `FixedBand` / `CapturePacing` / `StreamFrameBuffer`（`StreamFrameRing` PTS 环 + `StreamFramePolicy` 选帧 / 补拼决策 + `LongCaptureStats` 会话诊断）、`StreamWatchdog`（流停摆看门狗纯逻辑：2 秒无任何 sample 回调判停摆）、`StreamFramePipeline`（流式抓帧消费侧管线：环 + 指纹缓存 + 上次已处理帧状态 + 选帧 → 喂帧 → 中间帧补拼 → 重试 → 丢弃的完整决策循环，依赖全用闭包注入、payload 泛型，不依赖 AppKit；纯逻辑可单测）、`Domain/LongCaptureStreamFeature`（隐藏调试开关，仅 Debug 构建生效）、`ScrollEventDirectionResolver`（滚轮增量 → 方向提示的纯逻辑：阈值 / 主轴 / 反相抵消 / 去重）、`ScrollWheelDirectionMonitor`（选区内全局滚轮监听，只读不拦，不需要授权；过滤自己进程的合成事件）

## 截图流程

```
⌥⌘A / 菜单「截图」
  → 权限检查（无权限则引导去系统设置）
  → ScreenCapturer.captureFullScreen：逐屏抓一张冻结截图（此时还没弹遮罩）
  → 每屏立即拷成 ScreenSnapshot（原始分辨率 mmap 快照）并释放整屏原图
  → 激活 App，presentMask：每块屏建一个透明 MaskWindow（CALayer 分层合成：底图 contents + 矢量遮罩/选区层 + 局部 2x 叠加位图），contentView = SelectionView(快照)
  → 用户拖选 / 移动 / 拉伸 → 回车
  → 视图坐标 → 窗口坐标 → 全局屏幕坐标（convert → convertToScreen）
  → ScreenCapturer.crop：CaptureGeometry.pixelRect 把屏幕坐标换算成像素矩形，从冻结图裁出
  → AnnotationRenderer.render：把标注（方框 / 箭头，AnnotationGeometry 换算到裁剪图像素）画进裁剪图
  → 写剪贴板（`copyToPasteboardAsync`：后台并行编码 PNG + TIFF，回主线程写 NSPasteboard，返回 PNG 供暂存复用）
  → 存暂存（`ShelfStore`）：成品 `{id}.png` 派生；可编辑文档 `{id}.doc.json` + 未标注源图 `{id}.source.png`（无标注且无裁剪 / 变换时源图引用成品）
```

## 设计要点（踩过的坑）

- **为什么「先截图、后遮罩」**：遮罩窗口是不透明的，里面画的是一张冻结截图。底下没有任何真实窗口，鼠标点哪儿都只会落到自己的 SelectionView 上，物理上不可能点到下层 App；同时也避免了「隐藏遮罩→等 90ms→再抓屏」这种把遮罩拍进去/时机不稳的问题。
- **遮罩为什么能盖住菜单栏和 Dock**：`NSWindow.level = .screenSaver`（1000），高于菜单栏(24)、Dock(20)；`collectionBehavior` 加上 `.canJoinAllSpaces / .fullScreenAuxiliary`。
- **无边框窗口怎么收键盘**：`canBecomeKey` 重写为 `true`；视图 `acceptsFirstResponder` + `acceptsFirstMouse`；`makeFirstResponder(view)`。否则 ESC/回车收不到，第一下点击也会被吞。
- **为什么还要 `NSApp.activate(ignoringOtherApps: true)`**：macOS 14+ 新的 `NSApp.activate()` 在热键唤起这种后台时机**不生效**（实测 `isActive` 仍为 false），键盘事件还会发给原来的 App；旧 API 实测有效。只在前台才激活，避免对系统玻璃窗口（`_NSGlassEffectWindow`）调 makeKeyWindow 刷警告。
- **水印（按图独立，不是第十一个标注工具）**：水印属于「这张图」的文档 —— `AnnotationDocument.watermark`（进撤销 / 重做快照）与 `CaptureDocument.watermark`（随 `{id}.doc.json` 持久化；老文档缺字段解码为 nil）。三个纯逻辑文件：
  - `Domain/Watermark.swift`：值类型配置（文字 / 图片、字体、`sizePercent` 按图片短边百分比、颜色、描边开关、`opacity` 0.05–0.5、`angle` -90…90、`placement` 平铺 / 单条），常量 + 夹取函数（损坏数据一律回退默认），宽容 `Codable`（缺字段 / 类型不对 / 越界都回退或夹取，绝不抛错）。
  - `Domain/WatermarkLayout.swift`：纯算法（有单测）——占位符替换（注入 `now` / 时区）、单个水印项尺寸、平铺中心点（按「旋转后外接矩形 + 间距」算步长，最少行列数铺满整张画布并整体居中，最外圈越过画布边缘 → 旋转后也不露白角；项数上限 `maxTileCount` 防极端参数拖死重绘）、单条中心点（九宫格锚点取自「画布内缩半个项尺寸」的矩形，四角 / 四边紧贴画布边）。
  - `Domain/WatermarkPainter.swift`：**唯一绘制实现**（预览与导出共用）。文字用 CoreText 排一行、取墨迹紧包围盒居中，先描边（`strokeWidth` 为字号百分比，随字号缩放）后填充；图片用 `context.draw` 等比缩放 + `setAlpha`。`AnnotationRenderer` 在画完所有标注后 `saveGState` → 用 `transform.inverted()` 把 CTM 还原成「输出像素（y 向上）」→ 以整幅输出矩形为画布画水印（百分比按输出短边算，1x / 2x 一致）→ `restoreGState`。预览侧在 `SelectionView` 里多一层 `watermarkLayer`（夹在 annotationLayer 与 overlayLayer 之间，层高 = 选区，按渲染键跳过未变重绘），画布 = 选区（视图点）。
  - `Domain/WatermarkLibrary.swift`：水印库（`library.json`，`VersionedSnapshotStore` 编码 + 原子写；逐条容错解码）+ 图片资产库 `WatermarkAssetStore`（内容寻址 `<sha256>.<ext>`、去重、位图缓存、`pruneUnreferenced` 按「库条目 + 当前文档 + 暂存文档」合并引用清理）+ `WatermarkPreferencesStore`（记住上次用过的参数，只用于预填开关打开后的配置，新图默认仍无水印）。
  - 界面：工具栏右侧第二个是**水印**按钮（`SelectionToolbarItem.watermark`，悬停说明 + 无障碍元素），点开 `UI/WatermarkPanelController`（`FloatingPanel.aboveMaskLevel` 的浮窗，手动 frame 排版）；拖滑块期间 `continuous = true` 只刷新预览，松手 / 关面板时由 `SelectionView.commitWatermarkEditIfNeeded()` 提交一次历史（与拖动标注同一套「手势前后各取一次快照」口径）。
- **两套坐标系**：选区是 Cocoa 屏幕坐标（主屏左下为原点、单位点）；`CGImage.cropping` 是左上原点、像素。`CaptureGeometry` 负责翻转 Y 并乘「图像像素 ÷ 屏幕点」的比例。
- **偶奇填充**：`NSBezierPath` 偶奇规则（大矩形 + 选区小矩形）＝选区外压暗、选区保持原亮度，不需要透明洞。
- **长截图 overlay 不能被采进画面**：长截图要一边采选区一边显示选区边框/预览面板，但 `.screenSaver` 级透明 overlay 可能漏过 ScreenCaptureKit 的排除窗口；因此边框整圈画在选区之外（内沿距选区 1pt）、压暗镂空也外扩 1pt（`LongCaptureOverlayGeometry`，有单测），再叠加 overlay/预览面板 `sharingType = .none`、启动抓帧前等浮窗在窗口服务器上屏（`displayIfNeeded` + CGWindowList 轮询）并把浮窗 `NSWindow.windowNumber` 显式传给 `ScreenRegionCapturer`，与 CGWindowList 按 PID、bundleID 三路取并集（贴图窗除外）；保存面板恢复前同样等浮窗重新上屏，首帧基准与后续帧遮罩状态一致。
- **长截图配准：块级 ZNCC 预检 + 全图兜底 + 全分辨率逐行复核**：暗色页面 90% 以上是近黑背景，整块平均差会把错位差异稀释到 0.9 以上（v1.0.12 模板匹配方案因此重复拼接，已回滚）。现在 `BlockRegistration` 从画布重叠带生成候选纹理块（几何校验不跨界；梯度纹理筛掉纯色块；配合 `FixedBandDetector` 跳过吸顶栏/底栏）→ 在下一帧顶部窄带做 ZNCC（过滤置信不足 / 横向偏移超 `maxCrossAxisShiftPx` / 双峰；`deltaBottom = frameLines - baseBlockTop`，`seamY = nextBlockTop + deltaBottom`）→ 按接缝投票（票数不足、分散或双峰判存疑）→ 存疑或预检失败时取消顶部限制做整帧多模板兜底 → 无论预检还是兜底结果，都由 `ScrollStitch` 做全分辨率逐行色差 + 坏行占比复核后才落入画布；仍失败/双峰返回 `.ambiguous`，画布保持原样、`LongCaptureSession.hasAlignmentRisk` 标记风险并在预览提示，不自动结束。滚动方向 1:1 全分辨率、只沿横向做灰度块平均，暗色细文字不会因沿滚动方向降采样跨格丢失。`DHash` 仅用于近似静止帧的空闲跳过（放慢抓帧），不触发结束。长截图 App 层支持**向下 / 向上 / 向左 / 向右滚动**（`LongCaptureSession` 按带符号提示优先试对应方向，候选四向；向上滚时 `CanvasBuffer.prepareUpward()` 预留头部空间、`appendUp` 把旧吸顶栏往前搬并插新内容在它下方，逻辑顺序始终 `[吸顶栏][最新内容][旧内容...]`，`startRow` 偏移不搬正文；水平滚时在会话内把每帧裁掉原画面顶/底固定栏后转置成内部纵向帧（`CanvasBuffer.replaceTransposed` / `ImageTranspose`），向右 = 内部 `.down`、向左 = 内部 `.up` 复用同一套配准 / 拼接管线；原画面左/右侧栏在转置后是顶部/底部条带（`tryHorizontalLock` 用两帧转置指纹检测，左侧栏留最左一份、右侧栏裁掉）；导出 `makeOutputCGImage` / 预览 `makePreviewCGImage` 再转置回原方向，`outputPixelWidth/Height` 给界面正确尺寸；`ScrollStitch` / `BlockRegistration` 按方向镜像、`RegistrationScratch` 区分 `noteAppended` / `notePrepended` / `cachedDirection` 并在数组形状变化时清积分图第 0 行/列；反向滚回已拼内容由行指纹投票 + `ScrollStitch.regionsMatch` 全分辨率复核后以 `.ignored` 忽略）；抓帧用两块轮换复用的 mmap 帧缓冲（`CanvasBuffer.replace(with:)`），配准/块级预检/dHash/位移估计/固定条带指纹都吃 `CanvasView` 只读视图，帧数据不入堆常驻。
- **长截图抓帧与配准解耦（有界帧队列）**：`LongCaptureController` 的抓帧循环只按 `CapturePacer` 间隔抓选区画面并把帧（图 + 抓帧时刻）投进 `BoundedFrameQueue`（`Domain/`，容量 2），**不等配准**就睡到下一拍；`workQueue`（串行）从队列按序取帧做转缓冲 / 去重 / 位移估计 / 配准拼接，按每帧结果更新抓帧节奏（间隔锁 `pacerLock` 共享），再把画布快照送回主线程刷预览——配准时间不再串进采样间隔。队列满 = 配准没追上：抓帧循环等空位（背压，不丢帧不覆盖），待配准帧内存有上限；暂停 / 恢复 / 结束清空队列与抓帧时刻，旧帧不会拼进恢复后的画布。
- **长截图流式抓帧（默认）+ PTS 环 + 中间帧补拼 + 自动回退**：会话期间一条 `SCStream`（`ScreenRegionStreamCapturer`：`sourceRect` 只抓选区、32BGRA、`captureResolution = .best`、`showsCursor = false`、`minimumFrameInterval` 1/60、`queueDepth = 3`）连续抓帧；filter / 配置走 `ScreenRegionCapturer.preparePlan`，与轮询抓帧共用同一套自家窗口排除（显式浮窗号 ∪ CGWindowList PID ∪ bundleID，贴图窗照常入画）、等自家窗口被 SCK 列出、像素尺寸与首帧边框蓝线自检（选区像素尺寸由 `onReady` 在 `startCapture` **之前**交给上层，否则 `sourceRect` 没生效时兜底裁剪会落空、整屏帧被当首帧入画）。**回调侧不拷像素**：只接受 `SCFrameStatus == .complete` 的帧，把 `(PTS, CVPixelBuffer)` 塞进有界的 `StreamFrameRing`（`Capabilities/LongCapture/StreamFrameBuffer.swift`，容量 8，满了挤掉最旧，避免滞留过多像素缓冲）；**没攒够位移（没选中任何帧）时环里只留最新两帧**（`StreamFramePolicy.maxPendingWithoutSelection = 2`，`StreamFramePipeline.consumeNextReadyFrame` 立刻放掉更旧的帧）—— 每帧都攥着一块 SCStream 采样缓冲，而采样缓冲池只有几块：画面静止时 shift == 0 全被 skip、一帧都不会被消费，全留在环里会把池子占满、SCStream 直接停摆（之后怎么滚都没帧进来），留两帧既能继续累计位移也够当大跳的补拼素材；`workQueue` 上按需挑帧（`StreamFramePipeline` 承载环、指纹缓存、上次已处理帧状态与整套选帧 / 补拼决策）：用行 / 列指纹（`FrameChangeProbe.lineSignatures` / `columnSignatures(base:width:height:bytesPerRow:)`，直接在锁住的 32BGRA 像素区上抽样，不拷像素）估「相对上次已处理帧」的位移，`StreamFramePolicy.decide` 只在位移 ≥ 1/8 帧高（目标仍 1/4 帧高；没有上限分支，位移再大也照样交给会话判）时才把那一帧经 `StreamFrameImage.draw` 画进两块轮换复用的 mmap 帧缓冲，并把选帧时已算好的带符号位移直接当配准提示传给 `stitchOnWorkQueue`（同一帧不再重算一遍指纹位移；中间帧补拼 / 重试与轮询帧仍由 `stitchOnWorkQueue` 按会话锁定的滚动轴自己估），之后与轮询抓帧共用 `stitchOnWorkQueue` 的去重（逐字节相同 / `DHash` 近似静止）与配准拼接语义。**中间帧补拼**：某帧 `session.add` 返回 `.failed`（`insufficientOverlap` / `lowConfidence`）且环里还有「上次已处理帧之后、该帧之前」的未处理中间帧时，按时间顺序把它们逐帧喂给 `LongCaptureSession`（每帧都走完整配准 / 校验，不猜位移、不做链式位置推断），中间帧真的让画布长高后再重试原来那帧；`ambiguous` / `sizeMismatch` 不补拼。**还焦点给原 App**：进入长截图后 `restorePreviousApp()` 要把前台还给进长截图前的那个 App —— macOS 14+ 的 `NSApp.yieldActivation(to:)` 只是「允许对方激活」，不会真的切前台（tShot 仍在前台时焦点没真正还回去，键盘事件仍落在 tShot）；所以先 yield 再 `previousApp.activate(from: NSRunningApplication.current, options: [])`（失败退回 `activate(options:)`）。面板 `LongCapturePreviewView.acceptsFirstMouse = true`（App 不在前台时第一下点击也直接响应）。**停摆看门狗**：`ScreenRegionStreamCapturer` 在 `startCapture` 成功后挂 0.5 秒一跳的看门狗定时器（`StreamWatchdog`，只在 `sampleQueue` 上读写），任何 sample 回调（含 idle 帧）刷新时间戳；超过 `silenceTimeout`（2 秒）没有任何回调就判「流停摆」→ `notifyStop` → 控制器回退轮询抓帧（重建 filter / 停止时撤表）；**生命周期**：会话开始先用流；起流失败（权限 / 系统错误 / 首帧重建 filter 后仍失败）或中途 `didStopWithError` → 自动回退 `ScreenRegionCapturer` 轮询路径，画布与会话状态原样保留（只换抓帧来源）；结束 / 取消立刻 `stop()` 置 stopped 并在锁内丢弃迟到回调（`stop()` 返回停流任务）；回退轮询前 `waitForStop()` 等系统侧 `stopCapture()` 真正完成（含停流后才返回的起流回滚任务）再起轮询，轮询抓帧源 / 流帧像素尺寸 / 屏幕 frame 均走锁或缓存，`workQueue` 不跨线程碰 `NSScreen` / 主线程状态；暂停（保存面板）期间帧直接丢弃，恢复前经 `resetFrameState` 统一清掉待配准队列、环里陈旧帧、「上一帧 / 已处理 PTS / 指纹缓存」与（暂停 / 结束时）预览缩略图，暂停期旧帧不会被拼进恢复后的画布。配准仍在 `workQueue`，主线程只刷预览；每会话只在结束打一条诊断汇总（流式收帧 / 跳过 / 处理 / 拼入 / 失败分类 / 中间帧补回 / 回退次数，走过轮询时另带轮询收帧数 —— 轮询帧单记 `polled`，不掺进流式的「跳过 = 收帧 − 选中」口径），不逐帧刷屏。隐藏调试开关 `Domain/LongCaptureStreamFeature`（`tShot.longCapture.streamCapture` / `TSHOT_LONG_CAPTURE_STREAM`，环境变量 > defaults > 默认 true，**仅 Debug 构建生效，Release 编译剔除、恒走流式**）可强制走回轮询做 A/B；其它调试开关同理：`TSHOT_CANVAS_RAM` 只在 Debug 读取，Release 构建不读进程环境变量（画布恒走 mmap）。位移带符号（正 = 向下/向右，负 = 向上/向左）按幅度挑帧；垂直滚动用行指纹、横向滚动用列指纹（`columnSignatures`），四向都走流式 + 中间帧补拼。
