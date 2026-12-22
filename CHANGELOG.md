# Changelog

本项目遵循语义化版本（[SemVer](https://semver.org/lang/zh-CN/)）。日期为 Asia/Shanghai。

## [Unreleased]

### 选区工具区快捷键
- 对齐 iShot 的选区快捷键，统一收口到 `SelectionShortcuts`（Domain 唯一事实源）：方框 **1**、箭头 **4**、画笔 **5**、马赛克 **6**、文本 **7**（2 / 3 / 8 / 9 预留给椭圆 / 直线 / 步骤 / 高亮）；贴图 **T**、OCR **O**、长截图 **S**、保存为文件 **U / ⌘S**、确认 **↩**、复制 **⌘C**、取色 **C**、撤销 **⌘Z**、重做 **⇧⌘Z**、取消 **ESC**
- `SelectionView+Keyboard` 只做「事件 → 命令 → 现有方法」分发；文本编辑框 Esc 同源匹配；悬停说明 / VoiceOver 标签 / OCR 提示 / 设置页「标注」只读快捷键表共用同一份键位与显示串；全部快捷键名称与提示走 `L10n.t` 中 / 英国际化（英文单测兜底无中文残留）
- 新增 **⌘C** 强制复制（无视确认动作设置）、**U / ⌘S** 保存为文件；OCR 键位由 `t` 改为 **O**、**T** 改为贴图（文本编辑中与录制选区模式不触发工具快捷键）
- 新增 `SelectionShortcutsTests` 172 项断言（总计 38 组 2437 项）

### App Sandbox 适配
- 开启 App Sandbox（`tShot.entitlements`：app-sandbox / files.user-selected.read-write / files.bookmarks.app-scope / device.audio-input）
- 自动保存目录改 security-scoped bookmark（选目录时同时保存；写前 startAccessing、写完 stopAccessing；过期自动重造；沙盒默认目录改为容器 Documents，非沙盒仍桌面）
- 新增沙盒单测（沙盒检测、默认目录、bookmark 快照往返、坏 bookmark 回退、空 bookmark 当没设过等）与 `docs/SANDBOX.md` 手动验证清单

### 上架通用准备（不上架也受益）
- 修正最小系统版本：`MACOSX_DEPLOYMENT_TARGET` 27.3 → **14.0**（Xcode 构建 + 测试按 14.0 通过）
- 新增 `tShot/PrivacyInfo.xcprivacy`（无追踪 / 不收集数据；UserDefaults `CA92.1`、FileTimestamp `C617.1`/`3B52.1`），已随 App 打入 Resources
- `INFO` 补 `LSApplicationCategoryType=public.app-category.productivity`、`NSHumanReadableCopyright`
- 新增 `tShot/zh-Hans.lproj/InfoPlist.strings` + `en.lproj/InfoPlist.strings`（显示名、麦克风用途本地化）

- 无障碍（VoiceOver）：自绘工具栏（5 工具 / 贴图 / OCR / 长截图 / 撤销重做 / 保存 / 确认 / 色点 / 字体 / 类型 / 滑块 / 色盘）、长截图预览面板、录制控制条、贴图窗口全部接入 NSAccessibility；新增 `AccessibilityItems` / `RecordingControlLayout` 纯逻辑与 185 项断言（总计 37 组 2242 项）

### 工程 / 开源基础
- 新增 **Apache-2.0** 许可证（LICENSE）
- 源码按职责分目录：`tShot/App`、`tShot/Domain`、`tShot/UI`、`tShot/Flows`、`tShot/Capabilities`；拆分 5 个超长文件（SettingsWindowController / AppDelegate / RecordingAudioMixer / SelectionView+Interaction / RecordingFlowController）
- 测试接入 Xcode：新增 `tShotTests` XCTest target 与共享 scheme（⌘U / `xcodebuild test`），与 `scripts/test.sh` 共用同一份断言代码（36 组 2047 项）
- 新增 `.githooks/pre-push` + `scripts/install-git-hooks.sh`；`.gitignore` 补 Xcode/SwiftPM 规则并移出已跟踪的 xcuserdata
- 文档拆分：`README.md`（简介/快速开始）+ `docs/{FEATURES,USAGE,ARCHITECTURE,TESTING,DEVELOPMENT}.md` + `CONTRIBUTING.md` / `SECURITY.md`

### 打磨（P0/P1/P2）
- 选区体验：窗口候选高亮、8pt 吸附 + 参考线、全屏十字线、尺寸角标、放大镜取色（`c` 复制 hex）、光标形状
- 跨屏选区：拖框可跨屏延伸，确认/保存/贴图按屏逐块裁剪合成（1x/2x 混合）
- 贴图：不透明度（右键 / `[` `]`）、状态栏多贴图管理、鼠标穿透与恢复、全屏 App 层级修正
- 长截图：预览面板「贴图」出口、后台抓帧 + SCContentFilter 缓存 + 自适应间隔、固定条带检测
- 录屏：暂停/继续（时间轴扣减、状态栏计时冻结）、点击光圈、录后预览、系统声音 + 麦克风混音
- 输出行为：确认动作（复制 / 保存 / 贴图）、自动保存目录、缩略通知浮窗
- 配置健壮性：OCR / 录屏 / 暂存上限版本化快照 + 损坏回退；快捷键冲突检测；开机自启；首次引导；诊断信息拷贝
- 视觉：面板统一（PanelStyle）、遮罩/贴图淡入、工具栏 hover 高亮

## [1.0.0] - 2026-12-21

初始版本（完整功能面）：

- 截图：冻结屏遮罩、拖选/移动/八向拉伸、五种标注（方框/箭头/画笔/文本/马赛克）、色盘、撤销重做、标注再编辑、PS 式历史
- 选区文字识别（本地 Vision，按 `t` 或工具按钮），进度提示 + 结果浮窗，精度可配置
- 长截图（滚动监测 + 帧间配准拼接 + 实时预览）
- 贴图（工具栏 pin / ⌥⌘P；二次截图包含贴图）
- 截图暂存（最近 1–30 张，状态栏「最近截图」）
- 选区录屏（MP4；帧率/清晰度/倒计时/光标/系统声音/麦克风；状态栏停止与暂停；角标闪烁；录后预览）
- 多屏与跨屏合成、中英界面切换、设置窗口分区、快捷键可配置、开机自启、首次引导、诊断信息
