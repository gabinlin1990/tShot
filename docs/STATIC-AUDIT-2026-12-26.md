# tShot 静态代码审计（2026-12-26）

> 只读静态审查，未改任何代码。范围：`tShot/`（219 个 Swift 文件，约 4.7 万行）。
> 方法：4 路并行通读（更新/网络/自动化入口、Capabilities 核心管线、存储与持久化、App/Flows/UI）+ 自动化模式扫描（`Process`、`Unsafe*`/`Unmanaged`、`fatalError`、全局事件监听、可变全局状态、`@unchecked Sendable` 等）。标「已复核」的条目由主审对着代码逐行确认过。

严重度：**P0** = 数据丢失 / 安全边界失守，建议马上修；**P1** = 真实使用易触发或明显隐患；**P2** = 健壮性 / 纵深防御。

---

## P0

### P0-1 录屏保存失败 → 把唯一一份录像删掉（已复核）
- 位置：`tShot/Flows/RecordingFlowController+Preview.swift:103-106`（`saveDirectly` catch）、`:120-122`（`copyToClipboard` catch）、`:141-149`（`promptSave`：先 `removeItem` 目标位置已有文件，再 `moveItem`；失败也在 catch 里删 `result.url`）；另 `tShot/Flows/RecordingFlowController.swift:507-512`。
- 问题：临时文件 `result.url` 是完整可播放的成品；目标目录不可写（bookmark 失效 / 权限 / 磁盘满 / 外置卷拔出）就 `removeItem(at: result.url)` —— 录了几分钟的东西直接销毁；`promptSave` 还会先删掉用户选中位置已有的同名文件，再 move（失败即双向丢失）。
- 建议：失败时保留临时文件并让用户重试 / 另存 / 明确丢弃；目标文件用 `replaceItemAt` 或先 move 到临时名再替换，不要「先删再移」。

### P0-2 更新验签可被本机调试键绕开；解压只验 bundle id、还主动剥 quarantine → 任意同用户进程可让 tShot「自动装一个任意 App」
- 位置：`tShot/Flows/UpdateController.swift:38-40, 50-58`（`TSHOTAppcastURL` 从 `UserDefaults.standard` 读）、`:141-143`（override 路径 `requireSignature: false`）、`:206-210`（`verifyPinned` 只在 `requireSignature` 时）；解压校验 `:337-345`、`tShot/Domain/UpdateInstall.swift:151-165`（`stripQuarantine`）。
- 问题：
  1. `TSHOTAppcastURL` 是**发布构建也生效**的调试开关（无 `#if DEBUG`、无回环限制）：`defaults write` 或 `--args` 即可让 tShot 拉任意 appcast 且**跳过 Ed25519 验签** → sha256 自洽即可下载 / 解压 / 替换 `/Applications/tShot.app`（上次更新已存过目录 bookmark，不会再弹授权）。
  2. 解压后的 App 只比对 `bundleIdentifier`，全程无 `SecStaticCodeCheckValidity` / designated requirement 校验，且主动 `removexattr(com.apple.quarantine)`（不加 `XATTR_NOFOLLOW`）—— Gatekeeper 最后一道防线也被程序自己关掉。于是「私钥不泄露」是唯一信任根。
  3. `ditto -x -k` 解压前不检查 zip 条目（`..`、绝对路径、符号链接、炸弹）；`tShot/Flows/UpdateController.swift:317-340`。
- 建议：`TSHOTAppcastURL` / `TSHOTReleasesPageURL` / `TSHOT_LONGCAPTURE_DEBUG_RECT` 用 `#if DEBUG` 编译期剔除（或至少只允许回环 + 显式 debug 标记）；解压后对 `.app` 做 `SecStaticCodeCheckValidity` + 固定 requirement，通过后才 `stripQuarantine`；解压前枚举条目拒绝穿越 / 符号链接，限制展开体积。

### P0-3 暂存索引（`index.json`）被当可信输入：损坏即整表清空，且路径拼到索引外
- 位置：`tShot/Domain/ShelfStore.swift:184-188`（`entries()` 解不出 → `[]`）、`:190-194`（`saveEntries` 失败被 `try?` 吞）、`:262-271`（`add` 以 `entries()` 为基 → `saveEntries(list)`）、`:277-285 / :316-320 / :484-489`（`id` / `fileName` 直接 `appendingPathComponent`）；`tShot/UI/HistoryWindowController.swift:256`（`Dictionary(uniqueKeysWithValues:)`）。
- 问题：
  - 索引一次读取失败 / JSON 损坏 / 任一字段类型不符 → `entries()` 返回 `[]` → 下次入库把整份索引覆盖成 1 条，旧图与文档成永久孤儿（不可逆，无 `.bak`）。
  - `ShelfEntry` 字段全部 `try decode`（强解），且 `id` / `fileName` 不校验就是路径片段 → `../x.png` 能删 / 读到暂存目录之外。
  - 索引里出现重复 `id` → `Dictionary(uniqueKeysWithValues:)` 直接 trap，历史窗口每次刷新都崩。
  - 索引写失败返回成功；读改写全程无串行化。
- 建议：解码失败的条目跳过而不是整表作废；解码失败时先把坏索引另存为 `index.corrupt-<ts>.json` 再重建，且启动时扫孤儿文件回填；校验 `id` / `fileName` 为纯文件名；`Dictionary(_:uniquingKeysWith:)`；写索引失败上抛并回滚已写 PNG。

### P0-4 `ScreenRecorder` 的 `writer` / `isRecording` / `isPaused` 跨线程无锁
- 位置：`tShot/Capabilities/Recording/ScreenRecorder.swift:23-42`（裸 `var` 属性）、`:214-226`（`stop()` 在任意线程写）、`:237-260`（抓帧 / 音频回调线程读 `isRecording`、`writer`）。
- 问题：实时回调线程（SCStream sampleQueue、麦克风队列）读 `writer` / `isRecording`，`stop()` / `cancel()` 在另一线程置 `false` / `nil`，中间没有锁；`frameQueue.sync {}` 屏障挡不住「已过 guard、还没入队」的那一帧，会与 `writer.finish()` 并发。
- 后果：Swift 引用并发 retain/release 可能 over-release 崩溃；与 `finish()` 抢可变状态（丢尾帧 / 崩溃）。
- 建议：一把锁保护这些状态（guard 时原子取局部强引用），stop 流程「置停止标志 → 取走引用 → 停流 → 排空队列 → finish」。

---

## P1

### P1-1 多窗口截图的确认 / 复制 / 贴图 / 保存 / OCR 走 `Task`，没有重入守卫
- 位置：`tShot/Flows/CaptureFlowController.swift:883-900, 962-975, 1012-1025, 1069-1078, 1396-1400`。
- 问题：多窗口分支 `Task { @MainActor in ... await composeMultiWindowFinalImage ... }` 在 `await` 期间遮罩还没关，`isBusy` 仍为 false → 连按回车 / ⌘C / 保存会重复执行（两次剪贴板、两条历史、两个 NSSavePanel）。
- 建议：加 `isFinalizing` 标志（并纳入 `isBusy`），进入前 `guard !isFinalizing`。

### P1-2 主线程同步等编码 / 等队列
- `tShot/Domain/ScreenshotOutput.swift:187`：`copyToPasteboard` 用 `group.wait()` 在主线程等 PNG + TIFF 编码完成（4K 截图上百毫秒，长图可达秒级）。调用点：`CaptureFlowController.swift:1441`、`LongCaptureController.swift:1143`、`PinWindowController.swift:84`、`DocumentEditFlowController.swift:247`。
- `tShot/Flows/LongCaptureController.swift:1131, 1172, 1246, 1280, 544`：`workQueue.sync` 从主线程（`complete/promptSave/finish/...`）同步等配准队列；`streamSourceReady` 从流回调线程 `workQueue.sync`。
- 建议：剪贴板写入改异步（后台编码 → 回主线程写 pasteboard）；长截图改 `workQueue.async` + 预生成快照图。

### P1-3 截图保存失败直接关遮罩丢图（与长截图行为不一致）
- 位置：`tShot/Flows/CaptureFlowController.swift:1845-1858`（`promptSave` catch → `closeMaskWindows()`）。
- 建议：失败时恢复遮罩 / 重弹保存面板，只有成功才 close（对照 `LongCaptureController.promptSave` 的 `resumeAfterSavePanel`）。

### P1-4 `RecordingFlowController.start()` 守卫漏 `previewController` / `framePanel` / `isResolvingCamera`
- 位置：`tShot/Flows/RecordingFlowController.swift:55-63`（`isBusy` 含 previewController）对照 `start()` 的 guard；`+Preview.swift:25-44`（`previewController = controller` 直接覆盖引用）。
- 后果：录后预览还开着能再开一次录屏，旧 controller 引用丢失、临时文件泄漏。

### P1-5 `UpdateInstall` 回滚 / 备份清理 / 安装后检查的坑
- `tShot/Domain/UpdateInstall.swift:59-66`：回滚 `try? moveItem` 之后无条件 `try? removeItem(at: backup)` —— 回滚失败时旧 App 备份也被删。
- `tShot/Flows/UpdateController.swift:676-693, 518-530`：装完不检查新版是否真起来（超时只弹「手动打开」），备份 60 秒后被 `cleanupStaleBackups` 清掉；`isRelaunched` 只按 bundle id + pid 判，可能被旧同 id 进程骗过。
- `UpdateInstall.swift:36-38`：`.tShot-update-staging-*` 建在 `/Applications` 下，崩溃残留不会被清理。
- 建议：确认回滚成功才删备份；新版成功运行后再清备份；失败时用 `backupURL` 回滚。

### P1-6 `scheduleDetachedOpen` 把 App 路径插值进 `/bin/sh -c`
- 位置：`tShot/Flows/UpdateController.swift:660-665`：`["-c", "sleep 2; /usr/bin/open \"\(appURL.path)\""]`。
- 问题：路径含 `"`、`$()`、反引号即可注入命令（App 被改名等场景）。
- 建议：改用位置参数 `["-c", "sleep 2; exec /usr/bin/open \"$1\"", "sh", appURL.path]`，或不经过 shell。

### P1-7 `CanvasBuffer.makeCGImage()` 零拷贝把可写 mmap 借给 CGImage
- 位置：`tShot/Capabilities/LongCapture/CanvasBuffer.swift:446-470`（`makeCGImage`）、`:157`（内存后端 `realloc`）、`:217-227`（`prepareUpward` `memmove`）。
- 问题：导出图返回后画布继续 `append*` / `memmove` / `realloc` 会让指针悬垂或内容变化；当前靠「用图在前、继续拼在后」的调用顺序侥幸没炸。
- 建议：导出路径做不可变快照（或导出后写时复制）。

### P1-8 `MaskEscapeMonitor` 失活时注册全局裸 Esc
- 位置：`tShot/App/MaskEscapeMonitor.swift:37-44, 87`。
- 问题：`didResignActive` 就注册无修饰 Esc 的 Carbon 全局热键（吞键），正好撞上系统权限弹窗 / 用户切去系统设置时按 Esc。

---

## P2

- **HEICS 动图写入器 `bufferedFrames` 无上限**：`tShot/Capabilities/Recording/GIFVideoWriter.swift:75, 251, 285-302` —— 长录制常驻内存线性涨，可能 jetsam 被杀丢整段。
- **OCR 临时目录 / 文件权限过宽**：`tShot/Capabilities/OCR/VisionOCRRecognizer.swift:24-26, 76-84`（默认 0755 / 0644，崩溃后残留整屏 RGBA 截图；同仓库 mmap 都是 0600 + 即建即 unlink）。
- **`appendUp` 缺 `startRow + topBand + newLines <= maxRows` 校验；`ensureWritable` 的 `while cap < rows` 在 `rows > maxRows` 时死循环**：`CanvasBuffer.swift:236-239, 150-161`。
- **指针逃出 `withUnsafeBufferPointer` 作用域**：`BlockRegistration.swift:453-455`、`CanvasBuffer.swift:41-46`（`CanvasView(pixelBuffer:)`）、`PixelBuffer.swift:113-121`。
- **横向长截图导出额外整幅堆数组**：`CanvasBuffer.swift:366-380, 524-533` —— reta 长图可能同时存在 mmap 画布 + 数百 MB 数组。
- **`uniqueFileName` 9999 冲突后返回已存在名字**：`tShot/Domain/ScreenshotOutput.swift:70-81`。
- **`ShelfEntry` 强 decode + 索引写失败被吞 + 无串行化**：`ShelfStore.swift:35-45, 190-194, 262-271`。
- **`AutoScrollTrace` 用固定可预测临时路径 + 默认权限**：`LongCapture/AutoScrollTrace.swift:34, 63-65`。
- **抓帧看门狗定时器可在 `stop()` 之后被 `armWatchdog` 重新武装（空转）**：`Capture/ScreenRegionStreamCapturer.swift:238-250`（`armWatchdog` 未复查 `stopped`）。
- **「正在安装」阶段取消被忽略**：`UpdateController.swift:458-465, 509-513`（关窗仍 `onCancel` 但安装前没 `Task.checkCancellation()`）。
- **下载地址允许 `http`、无体积上限**：`UpdateFeed.swift:96-112`、`UpdateFileDownload.swift:41-62`。
- **URL scheme `history` / `pin-latest` 在录屏 / 遮罩 / 取色占用时仍可触发**（`AutomationCommand.swift` `requiresIdleFlows == false`）；`pendingAutomationCommands` 无上限；AppIntent 未就绪时先返回成功。
- **`RecordingKeystrokeMonitor` 未授权时静默失效**（全局监听 token 非 nil 但永不回调，`if globalMonitor == nil` 日志不触发）；录制期间所有按键（含密码）会烧进视频，`RecordingKeystrokeMonitor.swift:20-31`。
- **重编辑保存丢 `{app}` / `{title}` / `{seq}` 命名上下文**：`DocumentEditFlowController.swift:221, 274, 295`（`context: .empty`）。
- **`ToolStyleStore` 单键坏值 → 整表回退默认**：`ToolStyleStore.swift:340-355, 377-379`。
- **跨屏选区 creating / resizing 行为不一致**：`SelectionView+Interaction.swift:452-462` 对照 `:378-383`。
- **保存面板取消后 `restoreMaskWindows` 没重装 Shift 监听**（多窗口点选失效）：`CaptureFlowController.swift:1828, 1876-1890`。

---

## 做得不错的地方（供对照，不用改）

- `FileNameTemplate.sanitize`（`/`、`:`、全角斜杠、控制符、NUL 全折掉 + 200 字节截断）与 `CaptureDocument.isValid` 校验做得扎实。
- mmap 临时文件：`O_EXCL` + `0600` + 建完即 `unlink`；`CGDataProvider` 的 `passRetained` / `releaseData` 配对正确。
- `UpdateFeed`：签名字段长度前缀规范化、多源同版本 sha256 不一致整次拒绝。
- 自动化 URL 解析：对 query / fragment / user / port / path 全显式拒绝。
- 权限引导：屏幕录制 / 辅助功能按状态提示、拒绝后不重复弹系统框；事件监听成对清理。

---

## 建议的修复顺序

1. P0-1（录屏失败删唯一产物）
2. P0-2（调试键绕过验签 + 补代码签名校验）
3. P0-3（索引损坏 / 路径 / 重复 id 崩）
4. P0-4（ScreenRecorder 数据竞争）
5. P1-1 ~ P1-4（重入、主线程阻塞、保存失败丢图、录屏状态互斥）
6. 其余按清单做即可
