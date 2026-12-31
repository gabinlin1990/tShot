# 双变体（direct / store）与 App Sandbox

> 返回 [README](../README.md) · 其他文档：[开发指南](DEVELOPMENT.md) · [发布与更新](RELEASE.md)

## 两个变体（同一份代码 / 同一个 bundle id）

单 target `tShot`，靠编译条件 `TSHOT_STORE` 与两套 entitlements 区分（[`AppVariant`](../tShot/Domain/AppVariant.swift)）：

| | **direct**（默认，非沙盒直发） | **store**（App Store，沙盒） |
|---|---|---|
| 编译条件 | 无（默认） | `-D TSHOT_STORE`（`scripts/make-release.sh --variant store` 注入） |
| entitlements | `Config/tShot.direct.entitlements`（空 dict，无 `app-sandbox`） | `tShot.entitlements`（`app-sandbox` + 6 项，**无 `network.client`**） |
| 沙盒设置 | 打包时 `ENABLE_APP_SANDBOX=NO`、`ENABLE_USER_SELECTED_FILES=`、`REGISTER_APP_GROUPS=NO` | 工程默认 `ENABLE_APP_SANDBOX=YES`、`ENABLE_USER_SELECTED_FILES=readwrite`、`REGISTER_APP_GROUPS=YES` |
| 自更新（AppUpdater） | 保留：菜单「检查更新…」/ 启动 1.5s 自动检查 / 设置「更新」区 / UIHelper 转发 | **编译期整体裁剪**：`UpdateSupport.swift`、`UpdateConfig.swift`、`UpdateTexts.swift` 在 `#if !TSHOT_STORE` 内不编译；菜单项 / 自动检查 / 设置更新区 / UIHelper `.checkForUpdates` 事件全部包在 `#if !TSHOT_STORE` |
| 网络 | 非沙盒不限制；更新器只访问 GitHub / Gitee 公开 Release | **无网络权限**（`network.client` 已去掉）且更新器入口不存在 |
| 默认保存目录 | 桌面（非沙盒走真实 `~/Desktop`，需 `Config/Info.plist` 的 `NSDesktopFolderUsageDescription` + 11 个 `.lproj` 本地化） | 下载（真实 `~/Downloads`，靠 `downloads.read-write`） |
| 打包 | `scripts/make-release.sh --variant direct`（默认）→ `build/release/tShot-<版本>.zip` + `appcast.json` | `scripts/make-release.sh --variant store` → 只产出 `build/store-release/tShot-<版本>-store.zip`，不生成 appcast、不发布 |
| 当前签名 | Apple Development（Team `47P7D42GZW`；后续可换 Developer ID Application + 公证） | Apple Distribution（`TSHOT_STORE_SIGN_IDENTITY` 可覆盖；本地验证可 `TSHOT_ADHOC=1`） |

- **工程默认（Debug / `xcodebuild test` / `scripts/test.sh`）保持原样**：`tShot.entitlements` + `ENABLE_APP_SANDBOX=YES`、无 `TSHOT_STORE`（编译出 direct 逻辑；测试构建本身不签名沙盒）。
- 两个变体**共用同一个 bundle id**：同机不要同时安装（LaunchServices / 容器 / 登录项会互相覆盖）。
- 更新器入口的裁剪断言：`scripts/test.sh` 对 direct 与 store 两套编译条件各跑一遍 `swiftc -typecheck`；`scripts/make-release.sh --variant store` 打包后断言产物有 `app-sandbox`、无 `network.client`、无 `get-task-allow`、Hardened Runtime，并且二进制里没有 `UpdateSupport/UpdateConfig/UpdateTexts` 符号、没有 appcast / 更新源字符串；direct 断言无 `app-sandbox`。
- AppUpdater 依赖仍留在工程里（store 打包时包目标仍会被编译/链接，但无活跃调用入口，`--variant store` 已校验无更新源字符串与自有更新器符号）；以后要连包一起从 store 构建里去掉，需要拆第二个 target。

## 已经做了什么（沙盒版 / store 变体）

- 工程默认开启 App Sandbox：`ENABLE_APP_SANDBOX = YES` + `CODE_SIGN_ENTITLEMENTS = tShot.entitlements`（store 变体也就用这一套）
- `tShot.entitlements` 声明（store 变体）：**不含 `com.apple.security.network.client`**（store 版无联网功能，更新器已裁剪）
  - `com.apple.security.app-sandbox`
  - `com.apple.security.files.user-selected.read-write`（保存面板 / 选目录）
  - `com.apple.security.files.bookmarks.app-scope`（记住用户选的自动保存目录）
  - `com.apple.security.files.downloads.read-write`（默认目录直接用真实 `~/Downloads`）
  - `com.apple.security.device.audio-input`（录屏麦克风）
  - `com.apple.security.device.camera`（录屏摄像头画中画；配合 `Config/Info.plist` 的 `NSCameraUsageDescription`）
- **direct 变体（非沙盒）**：`Config/tShot.direct.entitlements` 是空 dict（无 app-sandbox，也没有沙盒专属的 files / bookmarks / downloads / device / network 键）；Hardened Runtime 仍由工程 Release 的 `ENABLE_HARDENED_RUNTIME=YES` + 签名负责。非沙盒下默认保存目录是真实 `~/Desktop`，读写桌面 / 文稿 / 下载会触发系统 TCC 文件夹授权，`Config/Info.plist` 已补 `NSDesktopFolderUsageDescription` / `NSDocumentsFolderUsageDescription` / `NSDownloadsFolderUsageDescription`（11 个 `.lproj/InfoPlist.strings` 同步本地化）。
- **截图 / 录屏默认保存目录改用 security-scoped bookmark**：
  - 选目录时同时存路径 + bookmark（`OutputPreferencesStore.makeDirectoryBookmark`，录屏输出偏好 `RecordingOutputPreferencesStore` 复用同一套工具）
  - 自动保存 / 直存目录 / 写文件前 `startAccessingSecurityScopedResource` → 写完 `stopAccessing…`；bookmark 过期自动重造
  - 沙盒下默认目录为真实 `~/Downloads`（靠 downloads.read-write entitlement，取不到时回退容器内 `Documents`）；非沙盒仍为桌面
  - 读取顺序：bookmark → 路径 → 默认目录
- 截图暂存（`Application Support/tShot/shelf`）、录屏临时文件随沙盒自动落在容器内，无需改代码；截图 / 暂存临时文件以 0600 独占创建、失败路径清理；启动时清理容器临时目录里超过 24 小时的录屏 / 裁剪遗留文件，并把暂存目录无引用的旧孤儿文件移到 `shelf/orphans/`
- 屏幕录制权限继续走系统 TCC（`CGPreflightScreenCaptureAccess` / `CGRequestScreenCaptureAccess`），不依赖额外 entitlement
- 单实例保护改用本地纯逻辑 `SingleInstanceGuard`（`tShot/Domain/SingleInstanceGuard.swift`，与 AppUpdaterCore 的 `UpdateInstaller.otherInstancePIDs` 同实现）：direct / store 两个变体都不再依赖更新器包

## 从旧版本升级的一次性变化

- UserDefaults 换域（容器内）：热键 / 工具样式 / OCR 精度 / 暂存上限 / 输出偏好 / 首次引导标记回默认，**首次引导会再弹一次**
- 截图暂存目录迁入容器：之前暂存的图看不见（旧文件留在原处可手动删）
- 屏幕录制权限需重新授权一次
- 只发生一次；之后升级（含 App Store 更新）保留容器内配置与暂存

## 手动验证清单（真机点一遍）

> 用 Xcode 跑（会按工程默认 entitlements 签名）；或者在命令行：
> `xcodebuild -project tShot.xcodeproj -scheme tShot -configuration Debug -destination 'platform=macOS' -derivedDataPath /tmp/tshot-dd build`
>
> 验证 store 变体：`TSHOT_ADHOC=1 bash scripts/make-release.sh --variant store`（产物 `build/store-release/tShot-<版本>-store.zip`，脚本已断言 app-sandbox / 无 network.client / 无更新器符号）；验证 direct 变体：`bash scripts/make-release.sh --variant direct "说明"`（产物 `build/release/`）。

- [ ] **首次启动 / 权限**：首次引导弹出并写明菜单栏图标开关 / 设置入口 / 权限步骤；「打开系统设置」能打开 屏幕录制 设置页、「打开设置…」能打开设置 → 通用；引导窗勾选状态栏图标后菜单栏立即出现，设置页复选框同步；授权后截图正常
- [ ] **截图全链路**：⌃A → 选区内拖动/吸附/放大镜 → 标注 → ✓ 复制到剪贴板 → 粘贴到备忘录正常；暂存新增一张
- [ ] **保存面板**（⤓）：能保存到桌面/下载/自选目录；保存后暂存与缩略通知正常
- [ ] **截图默认保存到自选目录**：
  - 设置 → 截图 → 输出 → 选一个**容器外**目录（如 `~/Pictures/tShotAuto`）→ 默认保存行为选「直接保存到目录」（或开自动保存）
  - 截一张图确认写入成功；再试 JPEG / HEIC + 低 / 高质量，确认扩展名与文件大小变化、PNG / TIFF 时质量下拉置灰
  - **退出 App 重开**再截一张（验证 security-scoped bookmark 跨重启有效）
  - 「恢复默认目录」后落到真实 `~/Downloads`
- [ ] **录屏默认保存行为 / 目录 / 视频格式**：
  - 设置 → 录屏 → 选「直接保存到目录」并选容器外目录 → 录几秒确认直接落盘（右上角轻提示，重名 `-2`）；切「复制到剪贴板」确认可粘贴且临时文件已删；切回「自行选择保存路径」恢复预览 + 保存面板
  - **退出 App 重开**再录一次直存（验证录屏 bookmark 跨重启有效）；帧率 / 清晰度等采集选项仍在开始录屏的控制条上
  - 文件格式旁的 `?` 悬停显示 tooltip、点击弹出气泡显示当前格式在当前界面语言下的说明；切换语言后说明同步换语言
- [ ] **录屏 GIF 与采样率**：设置 → 录屏 → 视频格式选 GIF → 出现「采样率」下拉（5/10/15/20/30 fps，默认 15）与 `?` 说明，切回 MP4 采样率行隐藏；录几秒 → 录后预览播放动图、保存文件为 `.gif` 且循环播放；开声音 / 麦克风仍无音轨；复制到剪贴板仅写 GIF 类型（可粘贴到聊天 / 文档）；直存目录 / 重名 `-2.gif` 正常
- [ ] **录屏（系统声音）**：选区录屏 → 开「声音」→ 录几秒 → 预览/保存 mp4 有声
- [ ] **录屏（麦克风）**：开「麦克风」→ 首次会弹麦克风权限 → 录几秒有旁白；拒绝权限时降级为不带麦克风继续录
- [ ] **录屏暂停/继续**：状态栏菜单暂停 → 计时冻结 → 继续 → 成片时长扣掉暂停
- [ ] **录屏摄像头画中画**：控制条开「镜头」→ 首次弹出摄像头权限 → 允许后录屏区右下角出现圆角画中画（宽约 24%、保持宽高比、竖画面限高 40%）；拒绝或没有摄像头时提示一次并降级为不叠画中画继续录；退出重开后再开「镜头」不再重复弹窗（已授权）
- [ ] **录屏按键显示 / 点击光圈（输入监控）**：开「按键」录几秒，在别的 App 里敲字 → 录屏底部出现按键胶囊并约 2.4 秒淡出；未授权输入监控时只显示 tShot 内按键、不报错不中断录制；去 系统设置 → 隐私与安全性 → 输入监控 授权后可显示全局按键；点击光圈在未授权时仍能退回轮询或正常降级
- [ ] **全局热键**：截图 ⌃A / 录屏 ⌃W / 全屏录屏 ⌃V / 窗口录屏 ⌃Y / 贴图 ⌃P 在别的 App 前台时都生效
- [ ] **全屏 / 窗口录屏直达**：按 ⌃V / ⌃Y 或点菜单，不进遮罩直接开录鼠标所在屏 / 鼠标下最前面的窗口；录完停止确认 / 保存正常；窗口录屏选自家设置窗口时排除自家窗口（不录成空白）；设置 → 快捷键里两个新槽位可改键、冲突红边拒绝、引导同步
- [ ] **贴图**：工具栏 pin 原位贴出；⌃P 贴暂存最新一张；二次截图能把贴图一起框进去
- [ ] **OCR**（`t`）：进度浮窗 → 结果窗 → 复制正常；识别异常 / 子进程超时提示「文字识别子进程被终止」（60 秒超时，取消 / 超时均会终止并回收 helper）
- [ ] **OCR 翻译**（macOS 15+）：结果浮窗底部出现「翻译」开关 → 按下弹出旁边的译文浮窗并自动翻译（主面板只显示原文）；浮窗里换方向即重译、「复制」复制译文、失败可「重试」，再点开关或关窗即收起；已下载语言包时断网可翻，未下载时由系统弹下载授权（沙盒内正常弹、下载完成后可离线翻）；macOS 14 上不显示翻译开关
- [ ] **开机自启**：设置 → 启动 → 打开开关 → 注销/重启后自动运行（或系统设置 → 通用 → 登录项里能看到）
- [ ] **点击光圈**（录屏点击高亮）：录屏时点击鼠标，录屏区出现扩散光圈且不入画
  - ⚠️ 沙盒下全局鼠标监听可能被系统限制（要求「输入监控」授权或静默失败）；如果完全不出光圈，记录现象 → 考虑降级/关闭该功能
- [ ] **长截图**：滚动监测 + 拼接 + 预览面板「贴图」出口正常
- [ ] **暂存目录**：`~/Library/Containers/<bundle-id>/Data/Library/Application Support/tShot/shelf` 有 PNG + index.json
- [ ] **从旧版（非沙盒）升级**：首次会提示引导/重置默认；旧 `~/Library/Application Support/tShot/shelf` 文件不影响新容器
- [ ] **direct 变体（非沙盒）**：默认保存目录回到桌面；首次写桌面 / 文稿 / 下载会弹系统文件夹授权（文案来自 `Config/Info.plist` 的三个 `NS*FolderUsageDescription`）；菜单「检查更新…」与自动检查仍在
- [ ] **store 变体（沙盒、无更新器）**：菜单里没有「检查更新…」、设置通用页没有「更新」分区（也没有版本号区）、不会发起任何更新检查；系统设置 → 隐私与安全性里看不到 tShot 的联网权限；截图 / 暂存正常

## 上架前仍待办

> 目前对外通过 GitHub / Gitee Releases 分发 direct 变体（Apple Development 证书签名，见 [RELEASE.md](RELEASE.md)）；以下是走 App Store（store 变体）才需要处理的事项，不阻塞开源发布。

- [x] 正式 Bundle ID：`io.github.gabinlin1990.tshot`（两个变体共用；测试 target 为 `io.github.gabinlin1990.tshotTests`）
- [x] 通用二进制：Release 默认 `arm64 + x86_64`（已实测双架构，见 [DEVELOPMENT.md](DEVELOPMENT.md)）
- [x] Hardened Runtime（工程 Release 配置 `ENABLE_HARDENED_RUNTIME=YES`，发布包签名去掉 `get-task-allow`：`make-release.sh` 用 `CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO` 并断言产物无 `get-task-allow` 且带 runtime flag；direct 仍未公证）
- [x] 双变体打包：direct（非沙盒 + 自更新 + Developer feed）与 store（沙盒 + 去掉更新器 + 无 `network.client`）都能构建；`make-release.sh --variant store` 产出本地 zip 并校验 entitlements（当前仅本地打包，未真机/未上架）
- [ ] App Store 发布证书（Apple Distribution）与 `DEVELOPMENT_TEAM`（工程级仍未固定，脚本默认传 Team `47P7D42GZW`）
- [ ] store 版 `xcodebuild archive` + `exportArchive`（`method app-store-connect`）/ Transporter 上传脚本与流程（目前 `--variant store` 只产出本地 zip，见 [RELEASE.md](RELEASE.md) TODO）
- [ ] App Store Connect 物料：截图 / 预览 / 描述 / 关键词 / 隐私政策链接 / Review Notes
- [ ] TestFlight 内测
