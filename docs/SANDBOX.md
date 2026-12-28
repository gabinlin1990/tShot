# App Sandbox 适配与手动验证清单

> 返回 [README](../README.md) · 其他文档：[开发指南](DEVELOPMENT.md) · [功能详情](FEATURES.md)

## 已经做了什么

- 工程开启 App Sandbox：`ENABLE_APP_SANDBOX = YES` + `CODE_SIGN_ENTITLEMENTS = tShot.entitlements`
- `tShot.entitlements` 声明：
  - `com.apple.security.app-sandbox`
  - `com.apple.security.files.user-selected.read-write`（保存面板 / 选目录）
  - `com.apple.security.files.bookmarks.app-scope`（记住用户选的自动保存目录）
  - `com.apple.security.files.downloads.read-write`（默认目录直接用真实 `~/Downloads`）
  - `com.apple.security.device.audio-input`（录屏麦克风）
  - `com.apple.security.device.camera`（录屏摄像头画中画；配合 `Config/Info.plist` 的 `NSCameraUsageDescription`）
- **截图 / 录屏默认保存目录改用 security-scoped bookmark**：
  - 选目录时同时存路径 + bookmark（`OutputPreferencesStore.makeDirectoryBookmark`，录屏输出偏好 `RecordingOutputPreferencesStore` 复用同一套工具）
  - 自动保存 / 直存目录 / 写文件前 `startAccessingSecurityScopedResource` → 写完 `stopAccessing…`；bookmark 过期自动重造
  - 沙盒下默认目录为真实 `~/Downloads`（靠 downloads.read-write entitlement，取不到时回退容器内 `Documents`）；非沙盒仍为桌面
  - 读取顺序：bookmark → 路径 → 默认目录
- 截图暂存（`Application Support/tShot/shelf`）、录屏临时文件随沙盒自动落在容器内，无需改代码；截图 / 暂存临时文件以 0600 独占创建、失败路径清理；启动时清理容器临时目录里超过 24 小时的录屏 / 裁剪遗留文件，并把暂存目录无引用的旧孤儿文件移到 `shelf/orphans/`
- 屏幕录制权限继续走系统 TCC（`CGPreflightScreenCaptureAccess` / `CGRequestScreenCaptureAccess`），不依赖额外 entitlement

## 从旧版本升级的一次性变化

- UserDefaults 换域（容器内）：热键 / 工具样式 / OCR 精度 / 暂存上限 / 输出偏好 / 首次引导标记回默认，**首次引导会再弹一次**
- 截图暂存目录迁入容器：之前暂存的图看不见（旧文件留在原处可手动删）
- 屏幕录制权限需重新授权一次
- 只发生一次；之后升级（含 App Store 更新）保留容器内配置与暂存

## 手动验证清单（真机点一遍）

> 用 Xcode 跑（会按 entitlements 签名）；或者在命令行：
> `xcodebuild -project tShot.xcodeproj -scheme tShot -configuration Debug -destination 'platform=macOS' -derivedDataPath /tmp/tshot-dd build`

- [ ] **首次启动 / 权限**：首次引导弹出并写明菜单栏图标开关 / 设置入口 / 权限步骤；「打开系统设置」能打开 屏幕录制 设置页、「打开设置…」能打开设置 → 通用；引导窗勾选状态栏图标后菜单栏立即出现，设置页复选框同步；授权后截图正常
- [ ] **截图全链路**：⌥⌘A → 选区内拖动/吸附/放大镜 → 标注 → ✓ 复制到剪贴板 → 粘贴到备忘录正常；暂存新增一张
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
- [ ] **全局热键**：截图 ⌥⌘A / 录屏 ⌥⌘R / 全屏录屏 ⌥⇧⌘R / 窗口录屏 ⌥⇧⌘W / 贴图 ⌥⌘P 在别的 App 前台时都生效
- [ ] **全屏 / 窗口录屏直达**：按 ⌥⇧⌘R / ⌥⇧⌘W 或点菜单，不进遮罩直接开录鼠标所在屏 / 鼠标下最前面的窗口；录完停止确认 / 保存正常；窗口录屏选自家设置窗口时排除自家窗口（不录成空白）；设置 → 快捷键里两个新槽位可改键、冲突红边拒绝、引导 / 诊断信息同步
- [ ] **贴图**：工具栏 pin 原位贴出；⌥⌘P 贴暂存最新一张；二次截图能把贴图一起框进去
- [ ] **OCR**（`t`）：进度浮窗 → 结果窗 → 复制正常；识别异常 / 子进程超时提示「文字识别子进程被终止」（60 秒超时，取消 / 超时均会终止并回收 helper）
- [ ] **OCR 翻译**（macOS 15+）：结果浮窗底部出现「翻译」开关 → 按下弹出旁边的译文浮窗并自动翻译（主面板只显示原文）；浮窗里换方向即重译、「复制」复制译文、失败可「重试」，再点开关或关窗即收起；已下载语言包时断网可翻，未下载时由系统弹下载授权（沙盒内正常弹、下载完成后可离线翻）；macOS 14 上不显示翻译开关
- [ ] **开机自启**：设置 → 启动 → 打开开关 → 注销/重启后自动运行（或系统设置 → 通用 → 登录项里能看到）
- [ ] **点击光圈**（录屏点击高亮）：录屏时点击鼠标，录屏区出现扩散光圈且不入画
  - ⚠️ 沙盒下全局鼠标监听可能被系统限制（要求「输入监控」授权或静默失败）；如果完全不出光圈，记录现象 → 考虑降级/关闭该功能
- [ ] **长截图**：滚动监测 + 拼接 + 预览面板「贴图」出口正常
- [ ] **暂存目录**：`~/Library/Containers/<bundle-id>/Data/Library/Application Support/tShot/shelf` 有 PNG + index.json
- [ ] **诊断信息**：状态栏菜单「拷贝诊断信息」能拷贝；文本里屏幕录制权限显示正确，自动保存 / 录屏目录等路径已脱敏为 `~/…` 或 `…`（不出现用户名与目录名）
- [ ] **从旧版（非沙盒）升级**：首次会提示引导/重置默认；旧 `~/Library/Application Support/tShot/shelf` 文件不影响新容器

## 上架前仍待办

> 目前对外通过 GitHub / Gitee Releases 分发（Apple Development 证书签名，见 [RELEASE.md](RELEASE.md)）；以下是走 App Store 才需要处理的事项，不阻塞开源发布。

- [x] 正式 Bundle ID：`io.github.gabinlin1990.tshot`（测试 target 为 `io.github.gabinlin1990.tshotTests`；改 ID 会再重置一次 UserDefaults 域，需要迁移策略）
- [x] 通用二进制：Release 默认 `arm64 + x86_64`（已实测双架构，见 [DEVELOPMENT.md](DEVELOPMENT.md)）
- [x] Hardened Runtime（工程 Release 配置 `ENABLE_HARDENED_RUNTIME=YES`，发布包签名去掉 `get-task-allow`：`make-release.sh` 用 `CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO` 并断言产物无 `get-task-allow` 且带 runtime flag；当前仍用 Apple Development 证书签名、未做公证）
- [ ] 公证（notarization）与 App Store 发布证书（Apple Distribution）
- [ ] App Store Connect 物料：截图 / 预览 / 描述 / 关键词 / 隐私政策链接 / Review Notes
- [ ] TestFlight 内测
