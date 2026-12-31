# 开发指南

> 返回 [README](../README.md) · 其他文档：[架构设计](ARCHITECTURE.md) · [内存预算与可释放性](MEMORY.md) · [测试](TESTING.md)

## 环境与构建

- macOS 14+，Xcode 27（开发环境：macOS 27.3 / Xcode 27.3 / Swift 6.4）
- 打开 `tShot.xcodeproj` 按 ⌘R 运行；命令行跑断言 `bash scripts/test.sh`、本地 CI `bash scripts/ci-local.sh`（含 `xcodebuild test`）或
  `xcodebuild -scheme tShot -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test`
- **Swift Package 依赖**：更新器在独立包 AppUpdater（`https://github.com/gabinlin1990/AppUpdater`，GitHub URL 依赖 `from: 0.1.0`，版本锁在 `tShot.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`）。Xcode / xcodebuild 首次打开或构建会自动解析（需联网，之后走缓存）；`scripts/test.sh` 的 typecheck 需要包模块，会自己调 `xcodebuild -resolvePackageDependencies` 缓存到 `build/.build-tests/spm`（首次 / 依赖变化需联网）。包自己在 AppUpdater 仓库里 `swift test`（69 个 XCTest）
- `scripts/ci-local.sh` 会自动找 Xcode（优先 `DEVELOPER_DIR`，其次 `xcode-select -p`，兜底 `/Applications/Xcode.app`）；不签名（首次解析 Swift Package 需联网，之后走缓存）
- **双变体（direct / store）**：单 target，靠编译条件 `TSHOT_STORE` 与两套 entitlements 区分（`tShot/Domain/AppVariant.swift` 是判定入口）：
  - 工程默认（Xcode ⌘R Debug / ⌘U / `test.sh`）不变：`tShot.entitlements`（沙盒）+ 不注入 `TSHOT_STORE`（编译 direct 逻辑，更新器照常编译）；
  - direct 打包：`bash scripts/make-release.sh --variant direct`（默认）→ 命令行覆盖 `ENABLE_APP_SANDBOX=NO` + `CODE_SIGN_ENTITLEMENTS=<绝对路径>/Config/tShot.direct.entitlements`；`Config/tShot.direct.entitlements` 是空 dict（无 app-sandbox）；
  - store 打包：`bash scripts/make-release.sh --variant store` → 默认沙盒 + `tShot.entitlements`（**无 `network.client`**）+ `SWIFT_ACTIVE_COMPILATION_CONDITIONS=TSHOT_STORE`；`UpdateSupport.swift` / `UpdateConfig.swift` / `UpdateTexts.swift` 整文件 `#if !TSHOT_STORE`，菜单 / 设置「更新」区 / 自动检查 / UIHelper `.checkForUpdates` 入口都包在 `#if !TSHOT_STORE`；
  - 新增更新器调用点时：放在 `#if !TSHOT_STORE` 里（`Tests/Domain/AppVariantTests.swift` 会扫全部源码断言这一点）；新增 entitlements 键同时判断是否两变体都需要（沙盒专属键只放 `tShot.entitlements`）。
  - 注意：命令行构建设置会漏到 SwiftPM 包目标（AppUpdaterCore 等），所以 `CODE_SIGN_ENTITLEMENTS` 必须传绝对路径（脚本已处理）；`test.sh` 会对 direct 与 `-D TSHOT_STORE` 两套条件各跑一遍 typecheck。
- 工程使用 Xcode 新格式 `project.xcproj`（JSON）+ 同步文件夹引用：`tShot/` 下新增 `.swift` 文件**无需改工程**；但被单测用到的 `tShot/Capabilities/` 纯逻辑文件需要同时加入：
  1. `scripts/test.sh` 编译列表
  2. `tShot.xcodeproj/project.xcproj` 里 `tShotTests` target 的 `file-reference` 列表（`kind: "file-reference"`，membership 形如 `"tShotTests/compile-sources"`）
  （`tShot/Domain/` 整个文件夹已并入测试 target，新增文件自动生效）

## 代码组织约定

- **纯逻辑放 `tShot/Domain/`**：不依赖窗口/全局状态，能写单测的都放这里；AppKit 视图放 `tShot/UI/`，流程编排放 `tShot/Flows/`，能力层放 `tShot/Capabilities/<能力>/`（对外只暴露窄协议 + 纯数据模型，界面侧不直接 import 引擎框架）
- **文案**：界面文案一律 `L10n.t("中文", "English")`（见 `tShot/Domain/L10n.swift`）；带变量用占位符 `L10n.t("已保存 %@", "Saved %@", name)`（支持 `%1$@` 位置引用，译文可调整语序）；繁體 / 日 / 韩 / 法 / 德 / 西 / 葡 / 意 / 俄 走 `L10nCatalog` 译文表（key = 中文 + `\u{1F}` + English，缺译文回退英文），新增或改动中文/英文文案时同步更新对应 `L10nCatalog<Lang>.swift`；日志可用中文或英文
- **持久化**：UserDefaults 用带 `version` 的 Codable 快照，编解码 / 版本信封 / 读写统一走 `Domain/VersionedSnapshotStore`（各 store 只声明自己的 `private struct Snapshot: Codable, VersionedSnapshot` 与字段映射，字段默认回退 / 越界夹取 / legacy key 迁移留在各自文件；参考 `OutputPreferencesStore`（含沙盒 security-scoped bookmark）/ `ToolStyleStore` / `OCROptionsStore`），缺失 / 损坏 / 未知版本 / 越界值一律回退默认
- **坐标约定**：Cocoa 屏幕坐标（左下原点、点）↔ 图像像素（左上原点）；换算统一走 `CaptureGeometry` / `CrossScreenCompose` 等纯函数
- **不引入第三方依赖**（除自有更新器包 AppUpdater —— GitHub URL SwiftPM 依赖、第一方、无传递依赖 —— 外保持零依赖；除「检查更新 / 下载更新」访问 GitHub / Gitee Releases 外不主动发任何网络请求，不上传任何数据；OCR 翻译语言包由 macOS 系统按需下载）
- **内存 / 可释放性**：大块像素缓冲一律 mmap（`CanvasBuffer` / `ScratchBuffer`）或固定复用池，别在堆上持整幅 `Data` / 数组 / `CGContext(data: nil)`；整屏图别跨窗口或异步闭包持有（要留先 `CGImageCompactCopy` 或写文件）；读大文件用 `mappedIfSafe`；helper 只搬大块 / 一次性 / 可崩的活；内存地板线与测量口径见 [MEMORY.md](MEMORY.md)

## 加一个设置项 / 设置分区

设置窗口是「左侧分区导航 + 右侧表单」：`SettingsPage`（`UI/SettingsWindowController.swift`）决定侧栏分区，`UI/SettingsWindowController+Pages.swift` 里每页由 `SettingsSectionSpec`（标题 + 若干行）拼装；样式是平铺分区标题 + 细线，不做卡片。分区高度与 y 坐标**不手填**：行高由 AppKit cell 按当前字体 / 文案宽度实测，`Domain/SettingsFormLayout` 自上而下算槽位（文案换行自动撑高分区，后续行 / 分区整体下移，中英文都不会截断或重叠）。侧栏顺序按功能页排到全局设置（截图 → 录屏 → 标注 → OCR → 快捷键 → 通用），但**默认选中控件最少的「通用」页**（`selectedPage` 默认 `.general`，首次开窗不必先建「截图」页那串下拉 / 复选框，首开内存更低）；打开设置窗的入口想直达某一页就调 `switchPage(to:)`。

- **给已有分区加一项**：在对应 `xxxSections(width:)` 的 `makeSection` 闭包里追加一行——`addPopupRow` / `addCheckboxRow` / `addCheckboxGridRow` / `addHint` / `addLabelRow` / `addButtonRow` / `addPairRow` / `addDirectoryControls`（标签列 110pt、控件列 118pt 起；需要新行型就在 helper 区加一个 `builder.add(height: 实测高度)` 的行方法，不要在页面里写死 y / 高度）；持久化走 `Domain/` 的版本化存储，文案用 `L10n.t`
- **新增独立分区**（如后续录屏 / 翻译 / 二维码）：`SettingsPage` 加 case 与各语言标题 → `buildPage` 的 `switch` 接一页 → 侧栏自动生成，不用动布局代码

## 加一个测试组

1. 新建 `Tests/XxxTests.swift`，提供 `func runXxxTests() -> Int`（返回失败断言数，全过时打印 `✅ … 项断言全部通过`）
2. 在 `Tests/Support/main.swift` 的 `testRunners` 数组里加上 `runXxxTests`
3. 在 `Tests/Support/tShotHarnessTests.swift` 加一个对应 `func testXxx()`（`XCTAssertEqual(runXxxTests(), 0)`）
4. 若测试用到的纯逻辑文件不在 `tShot/Domain/`，把它加进 `scripts/test.sh` 和 `project.xcproj` 的 `tShotTests` 文件表

## 提交与本地护栏

- 启用仓库自带钩子：`bash scripts/install-git-hooks.sh`（`git push` 前自动执行 `scripts/ci-local.sh`）
- 引号风格、命名尽量跟随现有文件；改动较大时同步更新对应 `docs/*.md`

## 状态 / 发布待办（App Store 上架前）

- [x] `MACOSX_DEPLOYMENT_TARGET` 改为 14.0（构建 / 测试已按 14.0 验证）
- [x] 添加 `PrivacyInfo.xcprivacy`（无追踪 / 不收集数据；UserDefaults `CA92.1`、文件时间戳 `C617.1`/`3B52.1`、系统启动时间 `SystemBootTime` `35F9.1`）
- [x] `LSApplicationCategoryType`（`public.app-category.productivity`）、`NSHumanReadableCopyright`
- [x] `InfoPlist.strings` 本地化（`zh-Hans` / `zh-Hant` / `en` / `ja` / `ko` / `fr` / `de` / `es` / `pt-BR` / `it` / `ru` 的 `.lproj`：显示名、麦克风用途）
- [x] 开启 App Sandbox + entitlements（`tShot.entitlements`：app-sandbox / files.user-selected.read-write / files.bookmarks.app-scope / files.downloads.read-write / device.audio-input）；自动保存目录改 security-scoped bookmark、沙盒默认目录改真实 Downloads、bookmark 过期自刷新（见 [SANDBOX.md](SANDBOX.md) 手动验证清单）
- [x] 通用二进制：Release 默认 `ARCHS = arm64 x86_64`（`ONLY_ACTIVE_ARCH = NO`），已实测编出 x86_64+arm64 双架构（App 体积约 3.8 MB）；代码无任何架构相关 API/指令
- [x] 正式 Bundle ID：`io.github.gabinlin1990.tshot`（测试 target 为 `io.github.gabinlin1990.tshotTests`）；改 ID 会切一次配置域/授权
- [ ] `DEVELOPMENT_TEAM`（工程级未固定，`make-release.sh` 默认传 Team `47P7D42GZW`；store 上架前需固定 / 用 Apple Distribution 证书）
- [x] 双变体打包：direct（非沙盒 + 自更新）与 store（沙盒 + 去掉更新器 + 无 `network.client`）都可构建；`make-release.sh --variant direct|store` + `release.sh --variant`；`Config/tShot.direct.entitlements` / `tShot.entitlements`、`Info.plist` 桌面/文稿/下载用途说明 + 11 语言本地化
- [ ] store 上架后续：Apple Distribution 证书、`xcodebuild archive` + `exportArchive` / Transporter 上传脚本、App Store Connect 物料、TestFlight
- [x] Hardened Runtime（Release 开 `ENABLE_HARDENED_RUNTIME=YES`，发布包无 `get-task-allow`；仍 Apple Development 未公证）
- [ ] App Store Connect 物料：截图 / 预览 / 中英描述 / 关键词、隐私政策链接、Review Notes（屏幕录制权限流程 + 联网/隐私说明）
- [ ] 无障碍后续（非阻塞）：选区八向拉伸手柄、标注的选中/移动操作、`setAccessibilityValue` 反向写入
- [x] VoiceOver 无障碍支持（工具栏 / 长截图预览面板 / 录制控制条 / 贴图窗口：容器 group + 现算的虚拟 NSAccessibilityElement，滑块/色盘用 increment/decrement，纯逻辑在 `Domain/AccessibilityItems.swift`）；补一轮键盘焦点与 Increase Contrast / Reduce Transparency 适配（`PanelStyle.DisplayOptions` / `Palette`），录屏状态项 / 预览裁剪条 / 输出提示 / OCR 进度与结果 / 历史网格条目的 VoiceOver 标签与动作
