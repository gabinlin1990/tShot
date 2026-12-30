# AGENTS.md

给 AI 编码助手的项目须知。**先读这一页，再动手。**

## 项目

tShot 是一款 macOS 原生截图 / 录屏工具。Swift + AppKit + ScreenCaptureKit。单人维护。

硬约束（不要违反）：

- **零第三方依赖**：除自有更新器包 AppUpdater（GitHub URL SwiftPM 依赖，第一方、无传递依赖，见 `docs/RELEASE.md` §3）外不引 SwiftPM / CocoaPods 包
- **核心功能离线**：除「检查更新 / 下载更新」（访问 GitHub / Gitee 公开 Release）外不主动发网络请求；OCR 翻译语言包由 macOS 系统按需下载；不上传用户数据、不收集遥测
- **App Sandbox 开着**（`tShot.entitlements`），新增能力要考虑沙盒
- 最低系统 **macOS 14**；`SWIFT_VERSION = 5.0`、`-default-isolation nonisolated`、开启 `MemberImportVisibility`
- 界面文案**必须**用 `L10n.t("中文", "English")`，不得裸写字符串

## 常用命令

```bash
bash scripts/test.sh      # 类型检查全部源码 + 编译运行测试断言（必跑）
bash scripts/ci-local.sh  # 本地 CI：test.sh + xcodebuild test（与线上 CI 同口径）
bash scripts/install-git-hooks.sh   # 可选：push 前自动跑 scripts/ci-local.sh
open tShot.xcodeproj      # Xcode 里 ⌘R 运行 / ⌘U 跑测试
xcodebuild -scheme tShot -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
```

改完代码**必须**让 `bash scripts/test.sh` 通过。它先 `swiftc -typecheck` 整个 App 源码（防止「测试全绿但 App 编不过」），再编译并跑断言。

## 目录职责

```
tShot/App/            应用入口、AppDelegate、热键、权限、开机自启、首次引导
tShot/Domain/         纯逻辑层（约 50 个文件）—— 不碰窗口/全局状态，必须可单测
tShot/UI/             AppKit 视图与窗口控制器
tShot/Flows/          流程编排（截图 / 录屏 / 长截图）
tShot/Capabilities/   能力层：OCR / Recording / LongCapture，对外只暴露窄协议 + 纯数据模型
Tests/                断言代码（CLI + XCTest 共用）
tShotTests/           XCTest 入口包装
scripts/              test.sh、ci-local.sh、release.sh（通用发版）、release.conf、make-release.sh、install-git-hooks.sh
docs/                 项目文档
```

新代码放哪：**能写单测的纯逻辑 → `Domain/`**；界面 → `UI/`；串流程 → `Flows/`；调系统框架 → `Capabilities/<能力>/`，界面侧不要直接 import 引擎框架。

## 约定

- **持久化**：UserDefaults 存带 `version` 的 Codable 快照，编解码 / 版本信封 / 读写统一走 `Domain/VersionedSnapshotStore`（各 store 只留自己的 Snapshot 结构与字段回退 / 迁移规则；参考 `OutputPreferencesStore` / `ToolStyleStore` / `OCROptionsStore`）。缺失、损坏、未知版本、越界值一律回退默认，不要崩。
- **坐标**：Cocoa 屏幕坐标（左下原点、点）↔ 图像像素（左上原点），换算统一走 `CaptureGeometry` / `CrossScreenCompose` 等纯函数。
- **快捷键**：键位唯一事实源是 `Domain/SelectionShortcuts`，别再另起一套。
- **注释/文档**：中文为主；引号、命名跟现有文件保持一致。
- 需要新设置项或新设置分区，按 `docs/DEVELOPMENT.md` 里的步骤做。
- **内存**：大块像素缓冲一律 mmap / 复用池，整屏图不要跨窗口或异步闭包持有，helper 只搬大块 / 一次性的活与标准 AppKit 控件窗口（`--ui-helper`：设置 / 历史 / 引导 / OCR 面板）；写法和实测数字见 `docs/MEMORY.md`。

## 加代码 / 加测试

- `tShot/` 下新增 `.swift` 文件**不需要**改工程（Xcode 用同步文件夹引用）。
- 例外：被测试用到的 `Capabilities/` 纯逻辑文件，要同时加进 `scripts/test.sh` 的编译列表和 `tShot.xcodeproj/project.xcproj` 里 `tShotTests` 的 `file-reference` 列表。
- 加测试组：新建 `Tests/XxxTests.swift`，提供 `func runXxxTests() -> Int`（返回失败断言数）→ 在 `Tests/Support/main.swift` 的 `testRunners` 数组里加上 `runXxxTests` → 在 `Tests/Support/tShotHarnessTests.swift` 加一个 `testXxx()` → 把测试文件加进 `scripts/test.sh` 编译列表与 `project.xcproj` 的 `tShotTests` 文件表。

## 改完别忘了

- 行为有变化 → 更新 `CHANGELOG.md` 的 `[Unreleased]`，并同步相关 `docs/*.md`（FEATURES / USAGE / ARCHITECTURE 等）
- 提交信息风格：`feat: …` / `fix: …` / `docs: …`，中文描述，说清做了什么（参考 `git log`）

## 文档索引

| 文档 | 内容 |
|---|---|
| `docs/FEATURES.md` | 功能细节与已知限制 |
| `docs/USAGE.md` | 完整操作表 |
| `docs/ARCHITECTURE.md` | 分层、能力层、截图流程 |
| `docs/MEMORY.md` | 内存地板线 / 测量口径、可释放性编码规范（大块缓冲、helper 边界） |
| `docs/DEVELOPMENT.md` | 开发约定、扩展指南、上架待办 |
| `docs/TESTING.md` | 测试方式、断言分组 |
| `docs/SANDBOX.md` | 沙盒适配与验证清单 |
| `docs/RELEASE.md` | 打包发布、自动更新（发版：`bash scripts/release.sh`） |
| `.opencode/skills/release/SKILL.md` | 发版 skill：流程 + 发版说明写法（产品层面，功能 / 修复 / 优化） |
