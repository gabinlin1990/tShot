# 测试

> 返回 [README](../README.md) · 其他文档：[功能详情](FEATURES.md) · [开发指南](DEVELOPMENT.md)

```bash
bash scripts/test.sh          # CLI：typecheck 全部源码 + 编译纯逻辑与 Tests/*.swift 跑断言
```

或直接用 Xcode 跑同一套断言（`tShotTests` 是独立的逻辑测试 bundle，不启动 App，与 `scripts/test.sh` 同构）：

```bash
xcodebuild -scheme tShot -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
```

也可以在 Xcode 打开工程按 ⌘U。测试入口有两处、共享同一份断言代码：
- `scripts/test.sh` → `Tests/Support/main.swift`（命令行）
- `Tests/Support/tShotHarnessTests.swift`（XCTest，每个测试组一个 `func`，内部断言 `runXxxTests() == 0`）

新增一个测试组时要同步改：`Tests/你的Tests.swift`、`Tests/Support/main.swift`、`Tests/Support/tShotHarnessTests.swift`、`scripts/test.sh`（编译列表）；若该测试依赖 `tShot/Capabilities/` 下的纯逻辑文件，还需要把它加进 `tShot.xcodeproj/project.xcproj` 的 test target 文件表（`tShot/Domain/` 下新增文件会自动被纳入）。

- 脚本开头先对 App 全部源码 `swiftc -typecheck`（防止「单测全绿但 App 编不过」），再用 `swiftc` 把纯逻辑源码与 `Tests/*.swift` 编成一个命令行测试程序，不需要启动 App，也不需要屏幕录制权限。当前共 64 个测试组、5900 项断言（所有测试文件统一用 `TestBed`，不再各自复制 expect 断言函数；`TestBed` 的 message 参数默认空串）。发版时 `scripts/release.sh` 会用 `bash scripts/test.sh --check-docs` 校验这里的数字与实际输出一致，不一致会中止发版。
- **系统级自动化入口**（`Tests/Domain/AutomationCommandTests.swift`，84 项）：8 个动作表与 URL 往返、kebab-case ID、是否需要空闲流程；URL 大小写 / 尾斜杠 / 省略 host 合法变体，非 tshot scheme / 未知动作 / 空动作 / query / fragment / 额外路径 / 端口 / user 拒绝；互斥矩阵（截图 / 录屏 / 取色任一忙时 6 个占用动作拒绝、贴图 / 历史窗口放行）；中英错误文案且英文无中文残留。
- **设置页自动排版**（`Tests/Domain/SettingsFormLayoutTests.swift`，43 项）：空 / 多行分区高度公式、行槽位自顶向下递增与行距、行不越出上下留白、文案换行（行高变高）时后续行与分区整体下移且不重叠、页面高度 / 分区槽位 / 底边距保留。界面侧的行高由 AppKit cell 实测，不依赖此单测覆盖绘制。
- **版本化快照传输层**（`Tests/Domain/VersionedSnapshotStoreTests.swift`，17 项）：`VersionedSnapshotStore` 编码→解码往返、扁平 JSON 带 `version` 不套嵌套层、nil / 非 JSON / 缺字段 / 字段类型不对 / 旧版本 / 未知版本 → nil、UserDefaults 读 / 写 / clear 与 key 隔离。
- 覆盖：拖框方向归一化、手柄/内部/外部命中（含 8 点容差与角优先、小 / 细长选区容差按短边 1/4 收窄）、移动与边界夹紧、拉伸与越界翻转、Shift 等比拉伸（四角 / 四边中点 / 翻转 / bounds 夹紧 / 退化 base）、有效选区判定、手柄点位、1x/2x/多屏/越界/非法输入的像素换算、箭头头部几何（±25°、线宽比例、短箭头夹紧、零长度）、标注角/箭头端点手柄命中、方框变形翻转、箭身命中、箭头平移夹紧、HSV→RGB（红/绿/蓝/橙/灰/黑/绕圈）、色盘点→(色相,饱和度)（右/上/左/下/半半径/圆心/圆外夹紧）、明度条位置→明度（含上下夹紧、零高度）。
- **无障碍元素清单**（`AccessibilityItemsTests`，240 项）：选区帮助文案动态取自快捷键事实源、工具栏元素标签 / 工具说明 / 确认动作跟随确认按钮标签、元素可用状态与 frame 换算、色盘通道步进、操作反馈播报文案（切工具 / 取色 / OCR / 速查 / 不可用原因）中英与无中文残留。
- **无障碍补充检查**（`AccessibilityAuditTests`，164 项）：Increase Contrast / Reduce Transparency 调色板（实底、边框加粗、按钮 / 次要文字 / 禁用态 / 滑轨 / 焦点环对比度）与面板路径内缩、绘制缓存 key；历史网格 Home/End/PageUp/PageDown 与方向导航；录制控制条键盘焦点顺序 / 按键命令 / 循环；录屏裁剪 `nudging` 夹取与把手几何、VoiceOver 滑块元素；录屏 / 历史 / OCR 浮窗中英标签与英文无中文残留。
- **`HotKeyConfig`**（`Tests/Domain/HotKeyConfigTests.swift`，44 项）：截图默认 ⌥⌘A、录屏默认 ⌥⌘R、贴图默认 ⌥⌘P、历史截图默认 ⌥⌘H、文字识别默认 ⌥⌘O（5 个槽位独立及默认值）、修饰键显示顺序 ⌃⌥⇧⌘、F 键/方向键的菜单 keyEquivalent 换算、⚠️校验（无修饰/仅 Shift/未知键拒绝）、从 NSEvent 录制（合法/非法）。
- **`SelectionShortcuts`**（`Tests/Domain/SelectionShortcutsTests.swift`，344 项）：工具区快捷键唯一事实源——16 条命令（5 工具 + 11 操作，含 `?` 速查）均有唯一个默认绑定且无重复键位；默认键位对齐 iShot（1/4/5/6/7、T/O/S/U/↩/⌘C/C/⌘Z/⇧⌘Z/?/ESC，保存只保留单键 U）；2/3/8/9 预留不触发；修饰键精确匹配与 capsLock / fn / numericPad 忽略；NSEvent 匹配路径；显示串 / 键帽拆分（`⇧ ⌘ Z`、`?` 单键帽、两个回车去重为 `↩`、修饰键顺序）；候选键位解析（无修饰键允许 / 方向键拒绝 / 小键盘回车归并）；配置替换 / 冲突检测 / 恢复默认级联；JSON 快照持久化（往返、默认不落盘、损坏 / 版本不符 / 冲突 / 非法键位回退默认、unknown 忽略与缺失补默认）；运行期 `update` 冲突拒绝与落盘、`resetBinding` / `resetAll`；命令可用性（录制选区屏蔽、无有效选区、无撤销 / 重做）；中英文标题 / 工具说明 / 悬停提示（确认动作跟随存目录 / 复制 / 保存 / 贴图），且逐条校验英文标题与说明无中文残留、全部命令中英已翻译。
- **`HistoryStack`**（`Tests/Domain/HistoryTests.swift`，27 项）：commit 忽略无变化、多步撤销/重做、撤销后新操作清空 redo、撤到底/重做到底、reset、结构化文档快照。
- **`AnnotationSession` 状态机**（`Tests/Domain/AnnotationSessionTests.swift`，51 项）：属性区显隐规则与粘性展开（点工具后常驻、resetAll 才清）、点工具同键取消/换键清选中并收色盘、画完自动选中且工具保持选中（不退出）、按稳定 id 选中/取消选中（重复点幂等）、色盘开关与「＋」只收起不重开、`resetAll`。
- **数据模型**（`Tests/Domain/DocumentModelTests.swift`，86 项）：Annotation 稳定 id（拷贝不变、改属性不变、新建不同）与 `==` 忽略 id、AnnotationDocument 按 id 查找同名标注与删除后下标变化、HistoryStack 撤销/重做后 `contains(id:)`、ToolStyleStore 默认值/各工具互不共用/滑块范围夹取/adopt/styleKind 优先级，打码样式默认马赛克 / setRedactionStyle / adopt 跟随选中打码标注样式；默认字体按系统语言挑（zh-Hans→PingFang SC、zh-Hant→PingFang TC、ja/ko/其它）。
- **统一渲染**（`Tests/Domain/AnnotationPainterTests.swift`，23 项）：预览与导出逐像素一致（方框/椭圆/箭头/直线/画笔/文本/马赛克/高斯模糊/纯色色块）、2x 导出 CTM 位置与线宽、马赛克按块取样、纯色色块实心填充与边界不渗色、高斯模糊抹平条纹且边缘不透明。
- **工具栏布局**（`Tests/Domain/ToolbarLayoutTests.swift`，99 项）：尺寸/两行布局、选区贴底翻到上方、贴右夹回视图、各工具专属按钮（颜色/字体/类型/滑块；打码按马赛克/高斯模糊/纯色色块切换颜色区与大小滑块）、点击命中、交互项命中矩形（悬停说明气泡锚点，含越界下标返回 nil）、滑块加宽命中区、色盘布局。
- **截图输出**（`Tests/Domain/OutputTests.swift`，8 项）：默认文件名（固定时区）、PNG 魔数、原子写文件、写入失败抛 writeFailed、剪贴板 PNG+TIFF。
- **`AnnotationTools`**（`Tests/Domain/AnnotationToolsTests.swift`，31 项）：画笔逐段命中（横/竖/单点/空点集/超距）、画笔整体平移与越界夹取、文本 iShot 式逐行（按 \n 拆行/空行、不自动换行、越长越宽、多行宽=最长行、两行更高）、`boundingRect` 左上锚点固定向右下扩（空文本占位框）、新形态 `Annotation` Equatable（文本字体不同、画笔点不同、马赛克大小不同）。
- **原始分辨率冻结快照**（`Tests/Domain/ScreenSnapshotTests.swift`，53 项）：长边 2100 不降采样（`previewImage` 宽高与原图一致）、预览像素方向与颜色与原图逐像素一致、边界像素取色与原图一致、同像素采样缓存命中与换像素重新取样、跨旧分块边界 / 小区块裁剪方向与像素正确、右下越界夹取与完全越界 / 零尺寸 / null 矩形返回 nil、放大镜 11×11 取样窗、1×1 极小图。
- **截图暂存**（`Tests/Domain/ShelfStoreTests.swift`，49 项）：上限夹取（0→1、31→30）/ 默认 10 / 存取与默认值；空目录 / 缺索引 / 索引损坏回退空；存入写 PNG、元数据（像素/点/时间）、按条目与按 id 读回、pointSize 为 0 兜底像素/2、最新在前；超上限淘汰最旧并删文件（上限 2 / 上限 1）；删除单条与清空同时删文件；默认目录以 `/tShot/shelf` 结尾；`didChangeNotification` 变更通知（存入 / 删除成功 / 清空各发一次，删除不存在条目不发）。
- **录屏音频**（`Tests/Capabilities/Recording/RecordingAudioTests.swift`，280 项）：限幅（正负/边界/NaN/无穷）、线性重采样（同采样率原样、空数组、24k→48k 插值、48k→24k 降采样、44.1k 441 帧 → 480 帧常量保持）；`RecordingAudioChunk` 单声道复制双声道、`mix` 等长/不等长补零/正负硬限幅/空块；LPCM 解析（规范 Float32 立体声往返、单声道复制、Int16 立体声/单声道、Float64、非交错 planar、4 声道取前两声道、44.1k 重采样、AAC 非 LPCM 返回 nil、非法 PTS 返回 nil）、封装（空块/非法 PTS 拒绝）；`RecordingAudioMixer`（systemOnly 直通不改样本且忽略麦克风、microphoneOnly 单声道转立体声且忽略系统声、mixed 同 PTS 相加/到达顺序无关/不同 timescale 对齐、双路限幅、长度不等分块补齐、PTS 错位只输出重叠并缓存余下、乱序旧块丢弃、重叠块去重、小间隔补零、大间隔重开、兜底单路输出后与迟到一路混音、完全错开丢落后段、缓存上限丢弃最旧、reset、非法输入丢弃后仍可混音）；`RecordingOptionsStore`（默认关、缺失键/旧数据沿用默认、保存后字面键 `tShot.recording.capturesMicrophone` 读写、全字段往返、关闭回读、独立 suite 隔离与清理）；麦克风权限决策（选项关全部 skip、已授权 capture、未询问 requestAccess、拒绝/受限 skipWithAlert、生效值）、麦克风错误文案；`ScreenRecorder` 麦克风接线（mock 流/麦克风/写入器：全关不创建麦克风、只开麦克风启动+直写+停、双路混音成 1 块并校验样本和与 PTS、麦克风启动失败降级继续录、失败但有系统声音照常直通、未接线降级、流/写入器启动失败回滚并停麦克风、cancel 清理、双路只有系统声音等待不写、非法麦克风样本忽略）。
- **录屏能力层**（`Tests/Capabilities/Recording/RecordingTests.swift`，145 项）：系统声音（默认关 / 开启时写入器收到 includesAudio / 音频帧经队列写入并计入结果 / 关闭时 includesAudio=false）、清晰度上限（原画不缩 / 高清 ≤1080 / 标清 ≤720 / 不放大 / 宽度取偶 / 默认值）、计时显示 mm:ss（0/小数/超 99 分/负数）、帧率归一化（0/负/120→60）、选区合法性、sourceRect 相对副屏 + 翻 Y、像素尺寸 ×scale 取偶（奇数/最小值 2×2）、帧间隔与时长（0 帧/时间戳倒退）、默认文件名与输出路径（固定时区确定性）、错误中文文案；`ScreenRecorder` 注入 mock 流 + mock 写入器验证生命周期：正常 start→来帧→stop（帧经队列写入、先停流再 finish）、重复 start/stop 与未录制 stop 报错、无效 region 不碰依赖、写入器/流启动失败回滚状态与清半成品、cancel 清理、options 帧率归一化传递、finish 错误上抛；GIF：写入器工厂按格式选择、采样率传递与越界归一化（999→30 / 默认 15）、GIF 强制关闭系统声音与麦克风且不送音频帧；`GIFVideoWriter` 真实 ImageIO 编码（60 fps 源按 10 fps 采样 10 帧、每帧延迟 0.1s 累计 1s、GIF 魔数 / 帧数 / loop=0 / 无音频、拒绝非 GIF 格式、空录制 `emptyRecording` 不留半成品、cancel 删半成品并重置）。
- **选区体验**（`SelectionSnapTests` 73 / `ColorMagnifierTests` 41 / `SelectionCursorTests` 41 / `SelectionOverlayLayoutTests` 100）：吸附候选边/阈值/点与矩形吸附/拉伸移动夹取；放大镜坐标翻 Y、hex 换算、11×11 取样贴边、面板与信息行布局、靠边翻转；光标形状判定与手柄方向映射；角标避让工具栏；不可用轻提示 toast 顶部居中与超宽夹取；快捷键速查浮层两列布局（行数 / 不重叠 / 居中 / 小窗口不越界）；工具栏悬停说明气泡布局（贴按钮上方 / 顶部放不下翻下方 / 左右与超宽夹回屏幕）。
- **跨屏合成**（`CrossScreenComposeTests` 102 / `CrossScreenStitchTests` 32）：单屏不变、两屏水平/垂直拼接、三屏与偏移屏、负坐标副屏、1x/2x 混合、部分相交/完全在副屏、无缝取整、标注变换映射；真实像素级拼接验证（Y 方向、接缝、透明缺口）。
- **跨屏截图拼接**（`CrossScreenCombineTests` 65）：两块屏水平 / 垂直排列的拼接几何（顶对齐 / 左对齐、空白透明、左右 / 上下顺序、按屏幕位置 vs 按选择顺序）、1x+2x 混合像素比归一、真实拼图读像素；跨屏偏好（默认关 / 拼成一张 / 按屏幕位置、往返、老快照缺字段回退、未知枚举回退）；跨屏双选区「上次选区」记录往返 / 第二块非法丢弃 / 老记录回退单屏。
- **多窗口截图**（`MultiWindowCaptureTests` 90）：选中集合切换 / 前后层级顺序 / 窗口 + 桌面底板画布；合成方案（画布像素、原位摆放、后→前绘制顺序、屏外部分只取可见、壁纸底板）；单位矩形 → 抓图像素裁剪；独立截图网格平铺（2 窗左右并排 / 3 窗 2 列网格 / 完整屏外窗口 / 桌面壁纸底板 / 空白透明 / 缺抓图留空 / 按屏幕上→下左→右排序）；真实拼图读像素；按实际遮罩出图（选中窗口矩形内保留实际像素 / 窗口外透明 / 桌面底板整屏保留）；出图方式选择条布局与命中。
- **贴图透明度 / 摘要**（`PinOpacityTests` 40）：步进夹取（20–100%）、档位标题、UserDefaults 记忆；多贴图摘要与关闭/穿透状态。
- **长截图抓帧**（`LongCaptureCaptureTests` 104）：自适应间隔、**有界帧队列**（容量 / FIFO / 满队列不覆盖不丢旧帧 / 取走后腾位 / removeAll）、固定条带检测（吸顶/底栏/侧栏、没在滚/尺寸变化）、固定条带下配准不重影；**暗色稀疏文字页回归**（背景占比 >90% 下连续滚动逐像素一致、无重叠跳屏判失败不硬拼）；**预览布局/自家窗口排除** 88 项（含贴图按钮、悬浮遮罩几何、浮窗 ID 并集排除）。
- **录屏时间轴 / 暂停**（`RecordingTimelineTests` 58）：暂停跨度扣减、恢复帧 PTS 平移、mock 生命周期（暂停丢帧丢音频、cancel）；**录屏音频** `RecordingAudioTests` 280 项（混音、麦克风策略、PCM 编解码）。
- **输出偏好 / 通知 / 快捷键冲突 / 配置健壮性 / 引导诊断**（`OutputPreferencesTests` 81 / `OutputFormatTests` 236 / `ThumbnailNotificationTests` 59 / `HotKeyConflictTests` 42 / `ConfigRobustnessTests` 76 / `LaunchGuideDiagnosticsTests` 96）：确认动作（直存目录 / 复制 / 保存 / 贴图）与自动保存重名后缀、通知布局与面板样式（含 Reduce Motion 时淡入淡出时长归零）、5 槽位冲突检测与提示文案、三处版本化快照损坏/未知版本/越界回退、自启 store、首次引导标记与文案（8 个快捷键行、菜单栏图标可显示 / 设置入口 / 权限授权步骤）、诊断文本（含历史截图 / OCR 快捷键与输出格式 / 录屏输出）。
- **输出格式与录屏输出**（`Tests/Domain/OutputFormatTests.swift`，236 项）：`ImageFormat`（PNG/JPEG/HEIC/TIFF 扩展名 / UTType / `supportsQuality` / 去重）、`ImageQuality`（低中高压缩率递增）、`VideoFormat`（MP4 (H.264) / MP4 (HEVC) / GIF / HEIC 的扩展名 / UTType / `supportsAudio` / `supportsSamplingRate` / 去重；HEICS 采样率 1–10 fps 归一化与下拉档位；快照 key `hevc` / `heics` 与 `formatSummary`）、`RecordingSaveBehavior` 三选；中英 `helpText` 全部非空且互不相同（GIF 写明不含声音）、GIF 采样率 `?` 说明中英文、停止确认文案按保存行为 / 格式切换（含 GIF，中英）；输出偏好 v1 快照往返 / 老快照缺格式字段保持 PNG + 高质量 / 未知格式回退；多格式编码真实解码（魔数与宽高）、JPEG / HEIC 低质量体积更小、文件名扩展名跟随格式、按格式写文件与自动保存重名 `-2.jpg`；录屏输出偏好快照往返（GIF + 采样率）/ 缺 key / 损坏 / 非 Data / 未来版本 / 未知枚举 / 缺失或越界采样率（15 默认、0→1、99→30、非标准 12 保留）/ 空白路径回退、`formatSummary`（MP4 / GIF 20 fps / 归一化）、目录解析与 `~` 展开、默认目录及只设 bookmark 判定；`RecordingGeometry` GIF 采样率归一化 / 下拉选项（补非标准当前值、去重）/ 帧延迟量化（10 fps 0.1s、15 fps 0.06/0.07 交替且 15 帧正好 1s、30 fps 0.03/0.04 且 30 帧正好 1s）、默认文件名与输出路径格式参数（含 `.gif`）；`RecordingOutput.save` 直存默认名 / 重名 `-2` / GIF `.gif` 命名与 `-2.gif` / 移动后删临时文件 / 非法目录 `writeFailed`、`copyToPasteboard` 按格式 UTType + MP4 附 `public.movie` / GIF 不附 `public.movie` 与缺文件 `readFailed`；`OutputNotice.saveToDirectory` 标题与文件名、诊断新字段（含 `GIF 15 fps`）。
- **OCR 能力层**（`Tests/Capabilities/OCR/OCRTests.swift`，123 项）：归一化框 → 选区视图坐标（左下同原点只缩放平移）、归一化框 → 像素矩形（翻 Y）、阅读顺序（两行两列 / 同行左右 / 换行上下 / 空与单行 / 两栏文章按栏读 / 表格仍按行读 / 每栏不足 4 行不拆栏）、结果拼文本、默认选项（默认全部主流识别语言）、`OCRLanguage` 目录 / 归一 / 按系统支持过滤、选项快照保存精度与语言互不覆盖 / 旧快照回退默认、`OCRService` 注入 mock 引擎（成功 / 引擎不可用 / 识别失败透传）、依赖不满足抛 `dependencyRequirementUnmet`、错误描述、运行依赖 `OCRDependency`（库名 / 最低版本 / 版本比较与展示 / 不满足提示文案 / 调用前校验）、进度提示浮窗位置（贴选区上方居中 / 上方放不下翻下方 / 左右夹在屏幕内 / 占满屏尺寸不变）、精度选项存储（默认精确 / 保存快速读回 / 未知值回退精确 / 字符串键互转 / 中文名）。
- **翻译方向 / 按行批量回填 / 语种识别**（`Tests/Capabilities/Translation/TranslationTests.swift`，72 项）：语种标识归一（zh-Hans / zh-Hant / zh-TW / en-US / ja / ko / 大小写 / 不支持与空串 → nil）、语种自称、预设方向（10 个、无重复、无同语种互译、含自动方向与中↔英）、方向显示文案（显式 + 自动）、默认方向（中文 → 英文；英文 / 日文 / 韩文 → 简体中文；语种不明按界面语言）、`TranslationAvailability` 的可选 / 需下载语义、方向筛选（全可用保序 / 只留可用 / 默认不可用回退第一个 / 全不支持或缺失 → nil）、`TranslationBatchPlanner`（按行拆分保留空行 / 空白行不送翻译 / 请求 id 带原行号 / 按原行序回填 / 缺失与空译文行回退原文 / 单行 / 空文本）、`NaturalLanguage` 语种识别（空文本 / 空白 → nil，英 / 中 / 日 / 韩）、`TranslationFailure` 文案。
- **样式持久化**（`Tests/Domain/StylePersistenceTests.swift`，180 项）：默认载入=默认值、改颜色/线宽/字体/lastTool 保存后重载一致且其它工具不受影响、快照 JSON 与稳定字符串键、损坏/缺字段/类型错/未知版本回退默认、clearPersistence、缺失工具补默认与越界夹取。
- **交互 reducer**（`Tests/Domain/SelectionInteractionTests.swift`，108 项）：按下判定优先级（选中标注手柄 > 标注边缘命中（iShot 式：方框/文本/马赛克=边框带，箭头/画笔=线身）> 无工具时点框内主体 > 选区手柄（只吃选区外侧/边框线；有标注 / 工具激活时也优先，拉伸选区）> 激活工具 + 选区内（空白或框内）叠加画新的 > 有标注锁定选区 > 选区内部移动 > 重新框选）、边框带/线身/主体命中与手柄命中、工具激活时描边选中切换箭头、框内叠加（马赛克上写文本等）、越界选中下标忽略、双击文本标注的命中（只认文本、重叠取上层、框边容差）、悬停光标语义（可抓位置 → 抓手，框内工具激活时 → 箭头）。
- **手势临时状态**（`Tests/Domain/SelectionDragStateTests.swift`，30 项）：`SelectionDragState.Mode` 默认值与相等性（含关联值手柄不同则不等）、`isAdjustingSelection` 只在 creating/moving/resizing 为真、值语义（拷贝后互不影响）。
- **选区子状态**（`SelectionTooltipStateTests` 47 / `ColorPickerStateTests` 120 / `TextEditingStateTests` 79 项）：悬停气泡三态机（首现延迟排期 / pending 相同不重排 / 换内容重排 / 到点先校验再上屏 / 已显示立即切换 / 收起 / 过期丢弃）、色盘 HSV（拖色轮与明度条夹取、RGB 换算、VoiceOver 通道步进、值语义）、文本编辑值状态（按内容算框、选区内夹取、结束只清 rect 与 editingID、begin 属性解析）。
- **OCR 选区裁剪**（`Tests/Capabilities/OCR/OCRCropTests.swift`，28 项）：1x / 2x / 非零原点选区 → 图像像素矩形、Y 翻转（视图底边 = 图像最下面几行）、越界夹取、完全在图外 / 宽高不足 1 像素 / 零尺寸 / 空选区 / 视图或图像尺寸为 0 → nil、小数像素取整（1.5x）、`crop` 尺寸与位置（右下角涂绿验证没把 Y 搞反）。
- **长图拼接**（`Tests/Capabilities/LongCapture/StitchTests.swift`，51 项）：合成内容 + 确定性噪声 → 帧间配准算真实位移（发给滚动多少无关）、向下单步/多步累加、向上从顶部拼、水平向右/向左拼、画面没动（unchanged）、滚过头 lowConfidence、帧太小 insufficientOverlap、不相关画面 lowConfidence、尺寸不一致 sizeMismatch、噪声容忍、最大长度上限 limitReached、`PixelBuffer` ⇄ `CGImage` 往返与顶行方向。1856×1916 选区每帧配准 ≈ 40–50ms。
- **块级 ZNCC 配准**（`Tests/Capabilities/LongCapture/BlockRegistrationTests.swift`，57 项）：`seamY`/`deltaBottom` 公式与几何校验（跨底边/越界舍弃）、梯度纹理筛选（纯色块剔除）、ZNCC 对整体亮度/对比度不变与反相/无纹理拒绝、dHash 汉明距离与近似静止；降采样粗定位 + 全分辨率精修（ds=2 精确对齐 47）、暗色稀疏文字页连续滚动逐像素一致、顶部窄带失手后整帧兜底精确对齐 100、dx 偏移超标拒绝/放宽后对齐、吸顶栏固定条带不重影、周期重复内容判 `ambiguous` + `hasAlignmentRisk` 标记与唯一纹理恢复清除。
- **长截图会话**（`Tests/Capabilities/LongCapture/LongCaptureSessionTests.swift`，35 项）：首帧建画布、同帧忽略、自动识别并锁定向下方向（只支持向下；向上/水平位移不拼入）、锁定后继续拼、拼不上的失败计数与成功后清零、锁定方向后失败、非法帧 sizeMismatch、最大长度 limitReached。
- **长截图预览布局与悬浮遮罩几何**（`Tests/Capabilities/LongCapture/LongCapturePreviewLayoutTests.swift`，88 项）：面板优先放选区左侧、左边放不下放右侧、两侧都不行夹回屏幕、垂直夹紧、第二块屏坐标、预览图等比缩放/贴顶/贴底/非法输入、面板内部区域不重叠与按钮顺序（完成→保存→取消）；悬浮遮罩边框/压暗镂空严格落在选区外（2x 屏距边界 2px、分数坐标同样包住），保证自身 overlay 不会被采进长图；自家窗口排除策略 `OwnWindowExclusion`（显式窗口号 / CGWindowList PID 列表 / bundleID 取并集，其它 App 不误排除）。
- **工具栏布局** 新增长截图按钮断言（在撤销左边、点击命中 → `.longCapture`）。
- **状态栏图标开关**（`Tests/Domain/StatusBarVisibilityTests.swift`，8 项）：默认隐藏、打开/关闭读回一致、值变化才发通知、UserDefaults 键名固定、开关文案（设置与首次引导共用）非空。
- **授权后自动继续**（`Tests/Domain/PermissionResumeTests.swift`，37 项）：偏好默认开启 / 版本化快照写读 / 损坏与未知版本回退；等待状态机 arm / 未授权保留 / 授权消费一次 / 取消 / 覆盖 / 超时边界丢弃。
- **状态栏 logo 图标**（`Tests/Domain/StatusBarIconTests.swift`，9 项）：尺寸 18×18、template（随菜单栏深浅色灰色着色）、2x 位图验证「水」「丁」两处有墨且中间留白、`makeImage(size:)` 自定义尺寸仍为 template。
- **本地化 & 悬停说明**（`Tests/Domain/L10nTooltipTests.swift`，110 项）：语言解析（跟随系统简繁中文 / 英 / 日 / 韩 / 法 / 德 / 西 / 葡 / 意 / 俄与回退、显式语言覆盖）、取文案与 `%@` / `%1$@` 占位符替换、9 份译文表完整性（每语言 538 条、非空、占位符数量一致）、工具栏各按钮与滑块悬停说明（中/英、标题 + 当前快捷键 + 本地化工具说明、确认按钮跟随确认动作、色点越界回退、滑块带当前值）、简洁无障碍标签、语言选项名。
- 输出 `✅ N 项断言全部通过` 即通过（失败会以非 0 退出码结束，可挂 CI / git hook）。

改动 `SelectionView` 的交互或 `ScreenCapturer` 的坐标换算后，先跑这个脚本再提交。

## 开发时建议

- 提交 / push 前可以启用仓库自带的钩子：`bash scripts/install-git-hooks.sh`（启用后 `git push` 前自动跑 `scripts/test.sh`）
- 纯逻辑改动请先补单测；AppKit 界面部分至少保证 `swiftc -typecheck` 通过
- **新增能力（v1.0.30）**：`WindowCapturePickerTests` 23（鼠标下窗口选取 / 遮挡剔除）、`RecordingTrimTests` 47 + `RecordingTrimExportTests` 58（裁剪区间纯逻辑、真实 mp4 / HEVC / gif / HEIC 动图导出（HEVC 保留 hvc1 与音轨））、`AutoScrollPlanTests` 178（自动滚动节奏/自适应/权限/坐标换算）。
- **录屏叠加增强**（`Tests/Domain/RecordingOverlayTests.swift`，74 项）：键盘按键文字拼装（字母 / 组合键修饰顺序 / 空格 / 回车 / 方向键 / 功能键 / 无字符回退 / 纯修饰键不显示）、淡出曲线与可见条目过滤（过期剔除、最多 4 条）；叠加几何（标注视图坐标 → 输出像素变换、右下角画中画宽高比 / 留白 / 竖构图限高 / 圆角、按键字号夹取 / 胶囊尺寸 / 整排居中不重叠）；音量表（dB 归一化、点亮段数、警示段、上升快回落慢）；`RecordingOverlayState`（标注增删撤销清空、按键、reset）；`RecordingOptionsStore` 新字段往返与老快照回退；`RecordingCompositor` 像素级验证（无叠加原样返回、标注只描边且上下方向正确、摄像头画中画与外部不变、按键胶囊底色、过期按键不合成）；`AccessibilityItemsTests` / `AccessibilityAuditTests` 同步控制条新增「标注 / 按键 / 镜头」开关（3 开关、11 个焦点控件）
- **新增能力（v1.0.32）**：`SelectionNumericEditTests` 73（选区数值编辑解析/夹取/像素换算）、`OutputTransformTests` + `FileNameTemplateTests` 63（整图旋转翻转像素级、模板渲染清洗截断回退）、`ColorToolsTests` 120（HEX/RGB/HSL、格式/最近取色存储回退、色块行布局）、`WindowCapturePickerTests`、`AutoScrollPlanTests`、`RecordingTrimTests` + `RecordingTrimExportTests`。
