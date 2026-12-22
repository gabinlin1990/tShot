# tShot

纯原生、超轻量的 macOS 截图 / 录屏工具：Swift + AppKit + ScreenCaptureKit，零第三方依赖、完全离线、不收集任何数据。

> A lightweight, native macOS screenshot & screen-recording utility built with Swift, AppKit and ScreenCaptureKit. No third-party dependencies, no network access, no data collection. Documentation is Chinese-first (most users are Chinese); brief English notes are included in this README only.

## 功能速览

- **截图**：全局热键（默认 ⌥⌘A）唤起冻结屏遮罩，拖框 / 移动 / 八向拉伸；窗口候选高亮 + 单击窗口直接选区 + 8pt 吸附、十字线、尺寸角标、放大镜取色（按 `C` 复制 hex）、光标形状提示
- **标注**：方框 / 箭头 / 画笔 / iShot 式文本（点一下即输入、随字数扩框）/ 马赛克；颜色、色盘、线宽、字体、各工具独立记忆；PS 式撤销重做；标注可再编辑
- **选区快捷键**：对齐 iShot —— 1 / 4 / 5 / 6 / 7 切换方框 / 箭头 / 画笔 / 马赛克 / 文本，T 贴图、O OCR、S 长截图、U 保存为文件、↩ 确认、⌘C 复制、C 取色、⌘Z / ⇧⌘Z 撤销重做、? 速查、ESC 取消；设置 → 标注页用键帽样式展示、可录制改键 / 冲突校验 / 恢复默认；悬停显示本地化工具说明 + 当前快捷键；键位、持久化与提示（中 / 英国际化）统一收口在 `SelectionShortcuts`
- **跨屏选区**：选区可越过屏幕边缘延伸到相邻屏，按屏逐块裁剪合成（支持 1x/2x 混合）
- **长截图**：工具栏滚动图标进入；自己滚动页面，自动识别方向、帧间配准累进拼接、左侧实时预览、固定条带（吸顶栏）避让、可减少抓帧间隔；完成后可复制 / 保存 / 直接贴图
- **贴图（钉在屏幕上）**：工具栏 `pin` 按钮原位贴出（⌥⌘P 贴最近一张）；可拖动、四角等比缩放、滚轮锚点缩放、不透明度、多贴图状态栏管理、鼠标穿透；**二次截图会把贴图一起框进画面**
- **截图暂存 / 历史截图**：每次截图自动存入最近 1–30 张（默认 10）；状态栏「最近截图」可贴图 / 复制 / 保存 / 删除 / 清空；**⌥⌘H**（或菜单「历史截图…」）打开历史截图窗口，网格缩略图浏览并一键复制到剪贴板或贴到屏幕
- **录屏**：选区录屏（⌥⌘R）；控制条现选帧率 / 清晰度 / 倒计时 / 光标 / 系统声音 / 麦克风；录制中状态栏计时 + 暂停 / 继续 + 停止；点击光圈；VCR 式四角角标每 5 秒闪一下；设置里可配录屏默认保存行为（直存目录 / 复制到剪贴板 / 自行选择保存路径）、默认保存目录、视频格式（MP4 / GIF）与 GIF 采样率（5–30 fps，默认 15）
- **OCR**：按 `O`（可在设置改键）或工具栏按钮识别选区文字，或 **⌥⌘O**（或菜单「文字识别…」）全局框选一步识别（本地 Vision，离线免费）；进度提示 + 结果浮窗，精度可配（精确 / 快速）；设置页展示运行依赖（`Vision.framework` / 最低 macOS 14.0），版本不足时调用给出升级提示
- **输出行为**：截图与录屏的默认保存行为、默认保存目录与格式均可配；截图支持 PNG / JPEG / HEIC / TIFF 与三档质量（PNG/TIFF 无损忽略质量，JPEG/HEIC 生效），录屏视频格式支持 MP4 与 GIF（GIF 256 色动图、不含声音，可选采样率 5/10/15/20/30 fps，默认 15）；每种文件类型旁有国际化 `?` 说明（悬停 tooltip 随中 / 英切换）；额外自动保存、缩略通知浮窗；剪贴板图片仍附 PNG + TIFF
- **无障碍**：自绘工具栏 / 长截图面板 / 录制控制条 / 贴图窗口支持 VoiceOver（按钮标签中英随语言、可用辅助技术触发，滑块可增减）；键盘切工具 / 取色 / OCR / 快捷键不可用等操作发 VoiceOver announcement 播报
- **体验**：中 / 英界面切换、快捷键（截图 / 录屏 / 贴图 / 历史截图 / 文字识别 5 个槽位）与选区快捷键可录制并检测冲突、开机自启、首次启动引导、设置分区表单、面板风格统一与淡入（尊重系统「减弱动态效果」跳过动画）、悬停说明、拷贝诊断信息

更细的功能列表与已知限制见 [docs/FEATURES.md](docs/FEATURES.md)，完整操作表见 [docs/USAGE.md](docs/USAGE.md)。

## 环境要求

- macOS 14+（Intel 与 Apple Silicon 均支持；Release 默认编通用二进制 arm64 + x86_64）
- Xcode（当前开发环境：macOS 27.3 / Xcode 27.3 / Swift 6.4）；仅跑测试也可用 Command Line Tools + `bash scripts/test.sh`
- 首次使用需在 系统设置 → 隐私与安全性 → **屏幕录制** 中授权（见 [docs/USAGE.md#首次运行屏幕录制权限](docs/USAGE.md#首次运行屏幕录制权限)）

工程已开启 **App Sandbox**（`tShot.entitlements`），包含 `PrivacyInfo.xcprivacy`（无追踪 / 不收集数据；UserDefaults 与文件时间戳按 CA92.1 / C617.1 声明）、中英 `InfoPlist.strings`，最小系统版本 14.0；自动保存目录用 security-scoped bookmark 适配沙盒。上架前仍需正式 Bundle ID / 签名身份 / App Store Connect 物料，见 [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md#状态--发布待办app-store-上架前) 与 [docs/SANDBOX.md](docs/SANDBOX.md)。

## 快速开始

```bash
git clone git@github.com:gabinlin1990/tShot.git
cd tShot
open tShot.xcodeproj      # Xcode 里 ⌘R 运行
# 或纯命令行跑测试：
bash scripts/test.sh
```

## 测试

- 命令行：`bash scripts/test.sh` —— 先 `swiftc -typecheck` 全部源码，再编译纯逻辑与 `Tests/*.swift` 执行断言（当前 39 组、3004 项）
- Xcode：打开工程按 **⌘U**，或 `xcodebuild -scheme tShot -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test`（`tShotTests` 与脚本共用同一份断言代码）
- 可启用仓库自带 git 钩子：`bash scripts/install-git-hooks.sh`（push 前自动跑测试）

详见 [docs/TESTING.md](docs/TESTING.md)。

## 仓库结构

```
tShot/App/       应用入口、AppDelegate、全局热键、权限、引导、开机自启
tShot/Domain/    纯逻辑层（46 个文件，可单测：几何/吸附/标注/快捷键/拼接/存储/布局……）
tShot/UI/        AppKit 视图与窗口（选区、工具栏、设置、贴图、录屏面板……）
tShot/Flows/     流程编排（截图 / 录屏 / 长截图）
tShot/Capabilities/  OCR / Recording / LongCapture 能力层
tShotTests/      XCTest 入口；Tests/  断言代码；scripts/  测试与钩子脚本；docs/  文档
```

架构、截图流程与踩坑记录见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)；开发约定与如何扩展见 [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)。

## 文档

| 文档 | 内容 |
|---|---|
| [docs/FEATURES.md](docs/FEATURES.md) | 功能详情与已知限制 |
| [docs/USAGE.md](docs/USAGE.md) | 环境要求、首次授权、完整操作表 |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | 目录结构、能力层一览、截图流程、设计取舍 |
| [docs/TESTING.md](docs/TESTING.md) | 测试方式、断言分组、如何加测试 |
| [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) | 构建运行、代码约定、扩展指南、上架/发布待办 |
| [docs/SANDBOX.md](docs/SANDBOX.md) | App Sandbox 适配说明与真机手动验证清单 |
| [docs/RELEASE.md](docs/RELEASE.md) | 打 Release 包、GitHub Releases 上传、自建更新器与本地调试 |
| [CHANGELOG.md](CHANGELOG.md) | 版本变更记录 |
| [CONTRIBUTING.md](CONTRIBUTING.md) | 参与贡献指南 |
| [SECURITY.md](SECURITY.md) | 安全与隐私说明 |

## 贡献

欢迎 issue / PR。提交前请跑 `bash scripts/test.sh`（或启用 `.githooks`），并阅读 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 许可证

[Apache License 2.0](LICENSE) © 2026 linjiabin
