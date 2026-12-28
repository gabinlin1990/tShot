# 测试

> 返回 [README](../README.md) · 其他文档：[功能详情](FEATURES.md) · [开发指南](DEVELOPMENT.md)

```bash
bash scripts/test.sh          # CLI：typecheck 全部源码 + 编译纯逻辑与 Tests/*.swift 跑断言
bash scripts/ci-local.sh      # 本地 CI：scripts/test.sh + xcodebuild test（与线上 CI 同口径）
```

或直接用 Xcode 跑同一套断言（`tShotTests` 是独立的逻辑测试 bundle，不启动 App，与 `scripts/test.sh` 同构）：

```bash
xcodebuild -scheme tShot -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
```

也可以在 Xcode 打开工程按 ⌘U。测试入口有两处、共享同一份断言代码：
- `scripts/test.sh` → `Tests/Support/main.swift`（命令行）
- `Tests/Support/tShotHarnessTests.swift`（XCTest，每个测试组一个 `func`，内部断言 `runXxxTests() == 0`）

## 随机 fuzz / 属性测试（`scripts/fuzz.sh`）

确定性断言（`scripts/test.sh`）之外，还有一套**固定 seed 的随机 fuzz 套件**，专门找纯逻辑层在边界条件下的
崩溃、不变量破坏和静默错值。它**不进** `scripts/test.sh` 的编译列表（所以上面的测试组 / 断言数不受影响），
单独一个脚本跑：

```bash
bash scripts/fuzz.sh                                  # 默认 seed=4028768292（0xF0222024）跑全部 23 个案例，耗时几秒
bash scripts/fuzz.sh --seed 12345                     # 换种子
bash scripts/fuzz.sh --case geometry.pixelRect        # 只跑一个案例
bash scripts/fuzz.sh --list                           # 列出全部案例名与说明
bash scripts/fuzz.sh --seed <N> --case <名> --fail-fast  # 复现单点：第一次断言失败就停
bash scripts/fuzz.sh --exclude geometry.pixelRect,geometry.selection   # 暂时跳过已知问题
```

- 代码在 `Tests/Fuzz/`（`FuzzSupport.swift` 随机源与汇报、`FuzzGeometryCases.swift` / `FuzzSnapshotCases.swift` /
  `FuzzLayoutCases.swift` / `FuzzNumericCases.swift` / `FuzzL10nCases.swift` 五组案例、`main.swift` 入口）。
  被测源码列表直接从 `scripts/test.sh` 的 `swiftc` 列表里解析，`test.sh` 加文件 fuzz 自动跟上。
- **可复现**：随机源是 SplitMix64，第 i 次迭代用 `(seed, 案例名, i)` 派生独立子流——加案例 / 改案例顺序都不会
  挪动既有案例的随机序列。每处失败都打印「断言位置 + 迭代号 + 输入值 + 复现命令」。
- **崩溃可隔离**：脚本按案例分进程跑（`fuzz --case <名>`）。某个案例被 trap（`Int(NaN)` / 字典重复 key 等）时
  只丢那一个案例，其余照常跑完，最后统一汇报 seed、案例名与退出码（`133` = 信号 5 = `SIGTRAP`）。
  用 `--trace` 可以在崩溃前看到「第 N 次迭代」定位到具体那一次。
- 编译用 `swiftc -Onone`（约 40 秒，比 `test.sh` 的 `-O` 快很多）并缓存二进制：源码没改就不重新编译。
  零第三方依赖。
- 退出码：0 全部通过；1 有断言失败或崩溃。**目前默认 seed 下 7 个真实问题会失败**，见下面的已知问题清单。

案例（23 个，每案例默认 200 次迭代）：

| 组 | 案例 | 覆盖的不变量 |
|---|---|---|
| 坐标换算 | `geometry.pixelRect` / `geometry.pixelRectNested` / `geometry.capturePixelSize` / `geometry.selection` / `geometry.crossScreenPlan` / `geometry.crossScreenHostile` / `geometry.combinePlan` / `geometry.combineHostile` | 裁剪不越界、嵌套选区单调、整屏选区 = 整张图；脏坐标（NaN / ±inf / 负数 / 极大）必须返回 nil 或合法值；手柄命中自洽、移动 / 拉伸不越界、Shift 等比保比例；跨屏放置不重叠且标注变换落在画布内 |
| 快照编解码 | `snapshot.randomBytes` / `snapshot.truncated` / `snapshot.versionEnvelope` / `snapshot.storeGarbage` / `snapshot.storeMutated` | 随机字节、合法 JSON 的每个前缀截断、未知 / 溢出 / 错类型 version 一律 nil；15 个 store 读脏数据回退默认；合法快照逐字段改坏后读回值仍在文档规定的范围内（不透明度 0.2–1、张数 1–30、容量 256 MB–4 GB、帧率 1–60、快捷键不冲突） |
| 布局几何 | `layout.selectionOverlay` / `layout.ocrPanel` / `layout.previewPanel` / `layout.settingsForm` | 结果有限非 NaN、放得下就夹在 bounds 内、角标 / 面板不压选区与按钮、按钮不重叠、浮窗优先右侧 → 左侧 → 正下方、预览等比不变形、遮罩边框严格在选区外侧、行 / 分区槽位递增不重叠 |
| 数值夹取 | `numeric.opacityClamps` / `numeric.recordingGeometry` / `numeric.shelfClamps` | NaN / ±inf / 极大值之后夹取结果仍在承诺值域；帧率 / 采样率归一化幂等；像素尺寸取偶且最小 2；GIF 帧延迟一秒凑满 1 秒 |
| 本地化 | `l10n.format` / `l10n.catalog` / `l10n.resolve` | 随机模板（含畸形占位符）与文档口径的参考实现对拍；随机抽查 9 份译文表的 key：非空、占位符数量与英文一致、喂满参数后不残留占位符；首选语言列表永远解析成受支持代码 |

### 已知问题（fuzz 发现，业务代码**尚未**改）

默认 seed `4028768292` 下这 7 条会失败；每条都能按命令单独复现。修复后从本清单里删掉即可：

1. **`CaptureGeometry.pixelRect` 对非有限 / 负尺寸输入返回「看着合法」的错误矩形，而不是 nil**
   （`tShot/Domain/CaptureGeometry.swift:11-32`）。`guard screenFrame.width > 0` 只挡了屏幕尺寸，没有校验
   `globalRect` / `imageSize` 的有限性，NaN 经 `CGRect.integral` / `intersection` 之后变成一个满宽的假裁剪框。
   复现：`bash scripts/fuzz.sh --seed 4028768292 --case geometry.pixelRect --fail-fast`（第 7 次迭代）。
2. **`SelectionGeometry.resized(proportional:bounds:)` 的边中点手柄只夹「垂直那一维」，被拖的那一维能越出 bounds**
   （`tShot/Domain/SelectionGeometry.swift:163-190` 的 `.left/.right` 与 `.top/.bottom` 分支只算
   `2 * verticalRoom` / `2 * horizontalRoom`）。按住 Shift 拖边手柄时选区会跑出本屏，和
   「拉伸过程夹在本屏 bounds 内」的注释矛盾（四角手柄的 `roomX/roomY` 是对的）。
   复现：`bash scripts/fuzz.sh --seed 4028768292 --case geometry.selection --fail-fast`（第 0 次迭代）。
3. **`CrossScreenCompose.plan` 对 `pixelSize = ±inf` 的屏不设防**（`tShot/Domain/CrossScreenCompose.swift:74-78`
   的 `>= 1` 判不出无穷），会给出 `scale = inf`、`canvasSize.height = inf` 的方案。缺 `isFinite` 守卫。
   复现：`bash scripts/fuzz.sh --seed 4028768292 --case geometry.crossScreenHostile --fail-fast`（第 158 次迭代）。
4. **`PinOpacity.clamped` 没有 `isFinite` 守卫**（`tShot/Domain/PinOpacity.swift:25-28`），
   `clamped(nan)` 返回 `nan`（`min/max` 遇 NaN 直接透传），违反「夹到 [minimum, maximum]」；
   `stepped(from:levels:)` 同样带出 NaN，`title(for: .nan)` 还会 `Int(NaN)` trap。
   对照：`Annotation.clampedOpacity` / `snappedLineWidth` 已经有 `guard value.isFinite`。
   复现：`bash scripts/fuzz.sh --seed 4028768292 --case numeric.opacityClamps --fail-fast`（第 13 次迭代）。
5. **`CaptureGeometry.capturePixelSize` 对 NaN / 极大 `pointSize` trap**（`tShot/Domain/CaptureGeometry.swift:39-43`）：
   只校验了 `pixelScale`，`Int((pointSize.width * scale).rounded())` 会 fatalError（`SIGTRAP`）。
   复现：`bash scripts/fuzz.sh --seed 4028768292 --case geometry.capturePixelSize --trace`（第 31 次迭代崩）。
6. **`CrossScreenCombine.plan` 遇到重复 `imageIndex` + `.selectionOrder` trap**
   （`tShot/Domain/CrossScreenCombine.swift:79` 的 `Dictionary(uniqueKeysWithValues:)`：
   `Fatal error: Duplicate values for key: '0'`）。同一仓库的 `ShelfStore` / `HistoryWindowController`
   已经因为同类问题换成了 `uniquingKeysWith`。
   复现：`bash scripts/fuzz.sh --seed 4028768292 --case geometry.combineHostile --trace`（第 2 次迭代崩）。
7. **`RecordingGeometry.evenPixelValue` 对 NaN 输入 trap**（`tShot/Capabilities/Recording/RecordingGeometry.swift:128`
   的 `Int(value.rounded())`）。
   复现：`bash scripts/fuzz.sh --seed 4028768292 --case numeric.recordingGeometry --trace`（第 8 次迭代崩）。

新增一个测试组时要同步改：`Tests/你的Tests.swift`、`Tests/Support/main.swift`、`Tests/Support/tShotHarnessTests.swift`、`scripts/test.sh`（编译列表）；若该测试依赖 `tShot/Capabilities/` 下的纯逻辑文件，还需要把它加进 `tShot.xcodeproj/project.xcproj` 的 test target 文件表（`tShot/Domain/` 下新增文件会自动被纳入）。

- 脚本开头先对 App 全部源码 `swiftc -typecheck`（防止「单测全绿但 App 编不过」），再用 `swiftc` 把纯逻辑源码与 `Tests/*.swift` 编成一个命令行测试程序，不需要启动 App，也不需要屏幕录制权限。当前共 67 个测试组、7834 项断言（所有测试文件统一用 `TestBed`，不再各自复制 expect 断言函数；`TestBed` 的 message 参数默认空串）。发版时 `scripts/release.sh` 会用 `bash scripts/test.sh --check-docs` 校验这里的数字与实际输出一致，不一致会中止发版。
- **系统级自动化入口**（`Tests/Domain/AutomationCommandTests.swift`，177 项）：8 个动作表与 URL 往返、kebab-case ID、是否需要空闲流程（全部动作为 true）；URL 大小写 / 尾斜杠 / 省略 host 合法变体，非 tshot scheme / 未知动作 / 空动作 / query / fragment / 额外路径 / 端口 / user 拒绝；互斥矩阵（截图 / 录屏 / 取色任一忙时全部动作拒绝，含贴图 / 历史窗口；全闲时都放行）；待发队列上限 8 条、超限丢弃最旧并保留原始来源（.url / .shortcut）与顺序、drain 清空；**URL 来源确认策略 `AutomationURLPolicy`**（快捷指令来源不弹确认；URL 来源默认需确认，允许一次仅放行当次、总是允许写入 UserDefaults 持久化、拒绝不执行且不持久化；仅「总是允许」持久化、键名唯一、关闭持久化恢复逐次确认）；中英错误文案且英文无中文残留。
- **OCR 面板按钮条与译文浮窗定位**（`Tests/Domain/OCRPanelLayoutTests.swift`，98 项）：底部按钮条尺寸常量、最小宽度公式（margin×2 + 各按钮宽 + 间距，0 / 负数按钮退化）、主面板按可见按钮组合（关闭 / 复制常驻 + 翻译开关 / 精确识别 / 打开链接）求最小宽度且单调递增、译文浮窗按方向下拉 / 重试求最小宽度、从右往左的按钮 x 序列（正好最小宽度时最左贴左边距、更宽时留白、各组合下相邻按钮不重叠）；译文浮窗定位（右侧放得下贴右侧 + 顶部对齐、正好贴屏幕右沿仍算放得下、差 1pt 改贴左侧、两侧都放不下放正下方左对齐、主面板贴顶 / 贴底上下夹取、浮窗比屏幕还大夹到左下角、负坐标 / 正坐标副屏、自定义间距）。
- **设置页自动排版**（`Tests/Domain/SettingsFormLayoutTests.swift`，43 项）：空 / 多行分区高度公式、行槽位自顶向下递增与行距、行不越出上下留白、文案换行（行高变高）时后续行与分区整体下移且不重叠、页面高度 / 分区槽位 / 底边距保留。界面侧的行高由 AppKit cell 实测，不依赖此单测覆盖绘制。
- **版本化快照传输层**（`Tests/Domain/VersionedSnapshotStoreTests.swift`，17 项）：`VersionedSnapshotStore` 编码→解码往返、扁平 JSON 带 `version` 不套嵌套层、nil / 非 JSON / 缺字段 / 字段类型不对 / 旧版本 / 未知版本 → nil、UserDefaults 读 / 写 / clear 与 key 隔离。
- **更新器**（`Tests/Domain/UpdateTests.swift`，394 项）：SemVer 解析与比较、appcast 解析（版本 / 下载地址 / SHA-256 / minOS / 更新说明 history / 多源 Gitee + 镜像 + 签名校验）、**下载策略**（生产只允许 https、Debug 覆盖允许回环 http、任何模式拒绝非 http(s)、体积上限按 Content-Length 与累计字节判断且含边界）、**输入上限与验签 fail-closed**（元数据响应上限按 Content-Length 与累计字节、超限报 `responseTooLarge`；`UpdateCodeSignaturePolicy` Team 策略 / requirement 构造拒绝注入非法字符、Release 无 Team 拒绝 ad-hoc；zip 清单大小 / 条目数 / 解压总字节与文件数上限；Gitee API 走 https 且 appcast 仅允许 `gitee.com` 白名单 host / 拒绝 user-info 与非 https）、**更新安装 TOCTOU 加固**（暂存后与旧 App 移走后各验一次签、第二次验签失败回滚前再验备份、备份验签失败保留备份并拒绝回滚）、跨版本更新说明排版、**自动安装与回滚**（换掉旧 App、失败不动旧 App、安装第 4 步失败且回滚失败保留备份并在错误里给出路径、待确认备份不被 60 秒清理、延迟重启按目标版本自动确认、崩溃残留暂存目录清理、`isSameDirectory` 符号链接等价）、App Translocation 安装目标选择、重启识别（bundle id + 可执行路径匹配）、更新提醒偏好、多源下载进度聚合 / 进度上报节流 / 当前下载源提示。
- 覆盖：拖框方向归一化、手柄/内部/外部命中（含 8 点容差与角优先、小 / 细长选区容差按短边 1/4 收窄）、移动与边界夹紧、拉伸与越界翻转、Shift 等比拉伸（四角 / 四边中点 / 翻转 / bounds 夹紧 / 退化 base）、有效选区判定、手柄点位、1x/2x/多屏/越界/非法输入的像素换算、箭头头部几何（±25°、线宽比例、短箭头夹紧、零长度）、标注角/箭头端点手柄命中、方框变形翻转、箭身命中、箭头平移夹紧、HSV→RGB（红/绿/蓝/橙/灰/黑/绕圈）、色盘点→(色相,饱和度)（右/上/左/下/半半径/圆心/圆外夹紧）、明度条位置→明度（含上下夹紧、零高度）。
- **无障碍元素清单**（`AccessibilityItemsTests`，262 项）：选区帮助文案动态取自快捷键事实源、工具栏元素标签 / 工具说明 / 确认动作跟随确认按钮标签、不透明度与文本背景 / 边框 / 阴影按钮标签与选中值、箭头线型 / 箭头方向按钮标签与当前值、元素可用状态与 frame 换算、色盘通道步进、操作反馈播报文案（切工具 / 取色 / OCR / 速查 / 不可用原因）中英与无中文残留；色盘最近用色色块按钮项（HEX 值 / 布局 frame / 套用颜色动作，无色块时为空）。
- **无障碍补充检查**（`AccessibilityAuditTests`，208 项）：Increase Contrast / Reduce Transparency 调色板（实底、边框加粗、按钮 / 次要文字 / 禁用态 / 滑轨 / 焦点环对比度）与面板路径内缩、绘制缓存 key；历史网格 Home/End/PageUp/PageDown 与方向导航；录制控制条键盘焦点顺序 / 按键命令 / 循环；录屏裁剪 `nudging` 夹取与把手几何、VoiceOver 滑块元素；录屏 / 历史 / OCR 浮窗与译文浮窗中英标签（翻译开关说明随开关状态变化、译文文本区 / 方向下拉 / 重试 / 复制译文）与英文无中文残留。
- **`HotKeyConfig`**（`Tests/Domain/HotKeyConfigTests.swift`，71 项）：截图默认 ⌥⌘A、录屏默认 ⌥⌘R、贴图默认 ⌥⌘P、历史截图默认 ⌥⌘H、文字识别默认 ⌥⌘O（5 个槽位独立及默认值）、修饰键显示顺序 ⌃⌥⇧⌘、F 键/方向键的菜单 keyEquivalent 换算、⚠️校验（无修饰/仅 Shift/未知键拒绝）、从 NSEvent 录制（合法/非法）。
- **热键录制互斥 / 注册失败回滚**（`Tests/Domain/HotKeyRecordingTests.swift`，87 项）：`HotKeyRecordingArbiter` 全局唯一当前录制者（单个录制者 begin/end、开始新录制先取消旧录制者且同一时刻只剩一个在录、连续点开多个只留最后一个、被顶替的旧录制者 stale end 不清掉新录制者、重复 begin 不取消自己、被取消后可重新开始、失焦 cancelRecording 后清空且可重复调用、弱引用释放后 active 自动为 nil）；`HotKeyApply` 应用新热键（成功采纳候选且只注册一次、被别的 App 占用时回滚原配置并重新注册旧键且不落盘、原值重录失败不重复注册、配置不合规不调用注册；失败提示 L10n 中英文含快捷键显示串并已替换占位符）。
- **`SelectionShortcuts`**（`Tests/Domain/SelectionShortcutsTests.swift`，509 项）：工具区快捷键唯一事实源——26 条命令（10 工具 + 16 操作，含 `?` 速查 / 上移一层 ⌘] / 下移一层 ⌘[）均有唯一个默认绑定且无重复键位；默认键位对齐 iShot（1/2/3/4/5/6/7/8/9/E、T/O/S/U/↩/⌘C/C/⌘Z/⇧⌘Z/?/ESC，保存只保留单键 U）；1/2/3/4/5/6/7/8/9/E 全部工具键与 ⌘]/⌘[ 层级键断言；修饰键精确匹配与 capsLock / fn / numericPad 忽略；裸 Esc 带 Shift / Option / Command / Control 也匹配取消，取消改键后 Esc 不再取消；NSEvent 匹配路径；显示串 / 键帽拆分（`⇧ ⌘ Z`、`?` 单键帽、两个回车去重为 `↩`、修饰键顺序）；候选键位解析（无修饰键允许 / 方向键拒绝 / 小键盘回车归并）；配置替换 / 冲突检测 / 恢复默认级联；JSON 快照持久化（往返、默认不落盘、损坏 / 版本不符 / 冲突 / 非法键位回退默认、unknown 忽略与缺失补默认）；运行期 `update` 冲突拒绝与落盘、`resetBinding` / `resetAll`；命令可用性（录制选区屏蔽、无有效选区、无撤销 / 重做、层级命令无选中标注 → noSelectedAnnotation）；中英文标题 / 工具说明 / 悬停提示（确认动作跟随存目录 / 复制 / 保存 / 贴图）；遮罩常驻操作提示（未框选 / 已框选 / Shift 多窗口点选 / 录制选区 / 全局 OCR 五种状态的中英文案，键位取当前绑定），且逐条校验英文标题与说明无中文残留、全部命令中英已翻译。
- **`HistoryStack`**（`Tests/Domain/HistoryTests.swift`，27 项）：commit 忽略无变化、多步撤销/重做、撤销后新操作清空 redo、撤到底/重做到底、reset、结构化文档快照。
- **`AnnotationSession` 状态机**（`Tests/Domain/AnnotationSessionTests.swift`，68 项）：属性区显隐规则与粘性展开（点工具后常驻、resetAll 才清）、点工具同键取消/换键清选中并收色盘、画完自动选中且工具保持选中（不退出）、按稳定 id 选中/取消选中（重复点幂等）、多选集合（toggle 加入/移出、单选兼容属性多选时 nil、selectAnnotations / retainSelection / removeFromSelection / setSelectedAnnotations、切工具清空整个集合）、色盘开关与「＋」只收起不重开、`resetAll`。
- **数据模型**（`Tests/Domain/DocumentModelTests.swift`，258 项）：Annotation 稳定 id（拷贝不变、改属性不变、新建不同）与 `==` 忽略 id（颜色按 sRGB 分量比较）、图层顺序调整（上移/下移一层、单标注、连续与不连续多选、边界不动、空选中原样）、不透明度 / 文本装饰 / 线型进入 Annotation 相等与夹取 / 档位 / 百分比换算、线型与箭头端数枚举顺序与默认值、HistoryStack 撤销/重做后 `contains(id:)`、ToolStyleStore 默认值/各工具互不共用/滑块范围夹取/adopt/styleKind 优先级、不透明度与文本装饰 / 线型按工具记录与 adopt、橡皮擦默认大小 24，打码样式默认马赛克 / setRedactionStyle / adopt 跟随选中打码标注样式；默认字体按系统语言挑（zh-Hans→PingFang SC、zh-Hant→PingFang TC、ja/ko/其它）；`CaptureDocument` 编解码（画布 / 选区 / 标注 / 变换往返、标注 9 种形态（含隐私打码 3 样式）+ 颜色 sRGB + 稳定 id、未知版本 / 越界选区 / 零画布 / 路径穿越 / 非 JSON 全部回退 nil；旧 `.mosaic` 文档兼容解码为隐私打码 `.mosaic`）、`OutputTransform` 8 状态 Codable 与越界圈数归一化、`CaptureDocumentDraft.isPristineFullCanvas`、`fullScreenRegion`、`Annotation.mapped(by:)` 9 种形态平移 / 缩放几何映射且线宽 / 颜色 / id / 新样式字段不变、`CrossScreenCombine.viewToCanvasTransform` / `canvasAnnotations`；**Annotation 校验**（非有限坐标 / 负尺寸 / 线宽越界 / 步序号越界 / 点数超限一律拒绝解码，构造处夹取线宽与不透明度）；整图变换进入 AnnotationDocument 快照（变换不同 → 快照不等；撤销重新框选恢复选区 + 标注 + 整图变换）。
- **统一渲染**（`Tests/Domain/AnnotationPainterTests.swift`，44 项）：预览与导出逐像素一致（方框/椭圆/箭头/直线/画笔/文本/马赛克/高斯模糊/纯色色块）、2x 导出 CTM 位置与线宽、马赛克按块取样、纯色色块实心填充与边界不渗色、高斯模糊抹平条纹且边缘不透明、不透明度混合与打码忽略透明度、文本背景 / 边框 / 投影像素断言、实线 / 虚线 / 点线间隙与双向箭头尾部箭头翼像素断言。
- **工具栏布局**（`Tests/Domain/ToolbarLayoutTests.swift`，149 项）：尺寸/两行布局、选区贴底翻到上方、贴右夹回视图、各工具专属按钮（颜色/字体/类型/滑块；打码按马赛克/高斯模糊/纯色色块切换颜色区与大小滑块；橡皮擦只留大小滑块；不透明度按钮与文本背景/边框/阴影开关的显示条件、顺序、命中与宽度 564；箭头 / 直线线型与箭头方向按钮的显示条件、顺序、命中与宽度 492 / 438）、10 个工具整行宽度 / 窄屏收窄、点击命中、交互项命中矩形（悬停说明气泡锚点，含越界下标返回 nil）、滑块加宽命中区、色盘布局、色盘底部最近用色色块行（加高 22 / 色块数与最多 6 个 / 整行居中在色轮下方 / 无最近用色时维持 144×120）。
- **截图输出**（`Tests/Domain/OutputTests.swift`，15 项）：默认文件名（固定时区）、PNG 魔数、原子写文件、写入失败抛 writeFailed、剪贴板 PNG+TIFF、异步剪贴板 `copyToPasteboardAsync`（后台并行编码 PNG+TIFF、回主线程写剪贴板并返回 PNG 供暂存复用）；**临时文件 0600 独占创建与失败 / 成功后残留清理**。
- **`AnnotationTools`**（`Tests/Domain/AnnotationToolsTests.swift`，79 项）：画笔逐段命中（横/竖/单点/空点集/超距）、画笔整体平移与越界夹取、橡皮擦（擦端点删除点、擦中间点拆两段并沿用颜色/线宽、远离原样保留 id、整条擦空、高亮笔拆分、单点碎段丢弃、方框不参与、点到擦除折线距离、多选整组夹取 delta）、不透明度 / 文本装饰相等与辅助（对比色、圆角路径、擦断保留透明度）、线型 / 箭头样式（arrowHeads 单向 / 双向、尾端头部反向、虚线 / 点线长度段）、文本 iShot 式逐行（按 \n 拆行/空行、不自动换行、越长越宽、多行宽=最长行、两行更高）、`boundingRect` 左上锚点固定向右下扩（空文本占位框）、新形态 `Annotation` Equatable（文本字体不同、画笔点不同、马赛克大小不同）。
- **原始分辨率冻结快照**（`Tests/Domain/ScreenSnapshotTests.swift`，60 项）：长边 2100 不降采样（`previewImage` 宽高与原图一致）、预览像素方向与颜色与原图逐像素一致、边界像素取色与原图一致、同像素采样缓存命中与换像素重新取样、跨旧分块边界 / 小区块裁剪方向与像素正确、右下越界夹取与完全越界 / 零尺寸 / null 矩形返回 nil、放大镜 11×11 取样窗、1×1 极小图、**尺寸字节数溢出保护**（`rowByteCount` / `pixelByteCount` 负宽与乘法溢出返回 nil）。
- **截图暂存**（`Tests/Domain/ShelfStoreTests.swift`，260 项）：上限夹取（0→1、31→30）/ 默认 10 / 存取与默认值；空目录 / 缺索引 / 索引损坏回退空；存入写 PNG、元数据（像素/点/时间）、按条目与按 id 读回、pointSize 为 0 兜底像素/2、最新在前；超上限淘汰最旧并删文件（上限 2 / 上限 1）；删除单条与清空同时删文件；默认目录以 `/tShot/shelf` 结尾；`didChangeNotification` 变更通知（存入 / 删除成功 / 清空各发一次，删除不存在条目不发）；可编辑文档持久化：`{id}.doc.json` + `{id}.source.png` 附着 / 读回、全画布无标注时源图引用成品、原地更新（成品替换 + revision +1 + 源图保留 / 成品转存源图）、删除 / 清空 / 超上限连 doc + source 一并清理、损坏文档 / 缺源图 `hasDocument=false`、旧索引缺 `revision` 回退 1；`CaptureDocumentRenderer` 文档渲染（2x 源图裁切像素 / 点尺寸、旋转 90° 宽高互换、完全在画布外 / 源图尺寸不符 → nil）；`CaptureEditorPolicy` 大图阈值（4K / 6400 万像素边界 / 单边 32768 / 零尺寸）；源图容量预算（默认 512 MB、与张数互不覆盖、越界夹取、旧快照默认、清理最旧源图并保护最新 / 指定条目、成品保留降级只读、`canEditDocument` 大图只读）。；**索引抗损坏 / 路径安全**（逐条容错：坏条目只丢自己、好条目保留；`id`/`fileName` 必须是纯文件名（`../`、`/`、`.`、`..`、空全拒），越界 id 的文档 / 源图路径不出目录；负像素 / 负点尺寸 / NaN / ±inf / revision 负数钳制；重复 id 去重保留先出现的；坏索引覆写前另存 `index.corrupt-<ts>.json`（同名加序号）且内容逐字节一致；写索引失败回滚刚写的 PNG 并返回 nil；`Dictionary(uniquingKeysWith:)` 重复 id 不 trap）；**命名上下文持久化**（`ShelfEntry.naming`：`add(image:)` / `add(pngData:)` 存下并在索引读回、`updateDocument` 原地更新保留原上下文、老索引缺字段与坏类型回退 `.empty`）；**保留名 / 容量预算 / 原子更新 / 孤儿回收**（成品名收紧为合法 PNG、跨用途名与重复 `fileName` 丢弃、revision 钳制饱和防溢出、成品 PNG 2 GB 预算淘汰最旧并保护最新 / 指定条目、`updateDocument` 两阶段写盘任一步失败回滚旧成品 / 源图 / 文档 / 索引、`clear` 先备份坏索引并扫清安全暂存文件、`reclaimOrphans` 把旧孤儿移到 `orphans/` 且坏索引跳过；**静默失败不再吞**：`rollbackReplacedFiles` 删新文件 / 还原备份 / 删不掉时记录日志并返回保留的 `.tshot-shelf-bak-*` 备份路径、`remove` / `clear` 删不掉文件返回 false）
- **录屏音频**（`Tests/Capabilities/Recording/RecordingAudioTests.swift`，288 项）：限幅（正负/边界/NaN/无穷）、线性重采样（同采样率原样、空数组、24k→48k 插值、48k→24k 降采样、44.1k 441 帧 → 480 帧常量保持）；`RecordingAudioChunk` 单声道复制双声道、`mix` 等长/不等长补零/正负硬限幅/空块；LPCM 解析（规范 Float32 立体声往返、单声道复制、Int16 立体声/单声道、Float64、非交错 planar、4 声道取前两声道、44.1k 重采样、AAC 非 LPCM 返回 nil、非法 PTS 返回 nil）、封装（空块/非法 PTS 拒绝）；`RecordingAudioMixer`（systemOnly 直通不改样本且忽略麦克风、microphoneOnly 单声道转立体声且忽略系统声、mixed 同 PTS 相加/到达顺序无关/不同 timescale 对齐、双路限幅、长度不等分块补齐、PTS 错位只输出重叠并缓存余下、乱序旧块丢弃、重叠块去重、小间隔补零、大间隔重开、兜底单路输出后与迟到一路混音、完全错开丢落后段、缓存上限丢弃最旧、reset、非法输入丢弃后仍可混音）；`RecordingOptionsStore`（默认关、缺失键/旧数据沿用默认、保存后字面键 `tShot.recording.capturesMicrophone` 读写、全字段往返、关闭回读、独立 suite 隔离与清理）；麦克风权限决策（选项关全部 skip、已授权 capture、未询问 requestAccess、拒绝/受限 skipWithAlert、生效值）、麦克风错误文案；`ScreenRecorder` 麦克风接线（mock 流/麦克风/写入器：全关不创建麦克风、只开麦克风启动+直写+停、双路混音成 1 块并校验样本和与 PTS、麦克风启动失败降级继续录、失败但有系统声音照常直通、未接线降级、流/写入器启动失败回滚并停麦克风、cancel 清理、双路只有系统声音等待不写、非法麦克风样本忽略）；混音器读游标缓冲压缩（6000 帧系统 + 5000 帧麦克风混音后丢弃前缀触发压缩，剩余 1000 帧与迟到麦克风仍逐样本对齐、PTS = 剩余段起点）。
- **录屏能力层**（`Tests/Capabilities/Recording/RecordingTests.swift`，245 项）：系统声音（默认关 / 开启时写入器收到 includesAudio / 音频帧经队列写入并计入结果 / 关闭时 includesAudio=false）、清晰度上限（原画不缩 / 高清 ≤1080 / 标清 ≤720 / 不放大 / 宽度取偶 / 默认值）、计时显示 mm:ss（0/小数/超 99 分/负数）、帧率归一化（0/负/120→60）、选区合法性、sourceRect 相对副屏 + 翻 Y、像素尺寸 ×scale 取偶（奇数/最小值 2×2）、帧间隔与时长（0 帧/时间戳倒退）、默认文件名与输出路径（固定时区确定性）、错误中文文案；`ScreenRecorder` 注入 mock 流 + mock 写入器验证生命周期：正常 start→来帧→stop（帧经队列写入、先停流再 finish）、重复 start/stop 与未录制 stop 报错、无效 region 不碰依赖、写入器/流启动失败回滚状态与清半成品、cancel 清理、options 帧率归一化传递、finish 错误上抛；**生命周期并发加固**（启动中重复 start 报 `alreadyRecording`、启动中 stop/cancel 取消并等待该次 start 回滚且不发布 recording=true、回滚停流/停麦克风/停摄像头/取消写入器且不 finish、回滚后可再次 start、停止中到达的帧不写入收尾文件、deinit 兜底停流并取消写入器）；GIF：写入器工厂按格式选择、采样率传递与越界归一化（999→30 / 默认 15）、GIF 强制关闭系统声音与麦克风且不送音频帧；`GIFVideoWriter` 真实 ImageIO 编码（60 fps 源按 10 fps 采样 10 帧、每帧延迟 0.1s 累计 1s、GIF 魔数 / 帧数 / loop=0 / 无音频、拒绝非 GIF 格式、空录制 `emptyRecording` 不留半成品、cancel 删半成品并重置）；HEIC 暂存上限（默认帧数 / 字节上限为正；超帧数上限或超字节上限后不再接帧、清空暂存，`finish` 抛 `writerFailed` 且不留半成品）；**流失败不静默**（`SCStreamErrorDomain` 已停错误判读：-3808/-3817/-3821 视为已停、-3811 与其它错误域不算；错误描述优先 LocalizedError；`ScreenRecorder.isCancellation` 只认 `notRecording` / 启动被取消；录制中系统停流 → `streamFailureDescription` 记录 + `onStreamFailure` 立刻回调 `.streamFailed`，`stop()` 收尾写入器后抛 `streamFailed`；`stop()` 中停流失败同样收尾后抛错；启动中系统停流 → `start` 抛 `streamFailed` 并回滚取消写入器；空闲时迟到的上报被忽略）。
- **选区体验**（`SelectionSnapTests` 89 / `ColorMagnifierTests` 42 / `SelectionCursorTests` 46 / `SelectionOverlayLayoutTests` 182）：吸附候选边/阈值/点与矩形吸附/拉伸移动夹取；放大镜坐标翻 Y、hex 换算、11×11 取样贴边、面板与信息行布局、靠边翻转；光标形状判定与手柄方向映射；角标避让工具栏；不可用轻提示 toast 顶部居中与超宽夹取；遮罩常驻操作提示底部居中 / 超宽 / 小屏夹回；快捷键速查浮层两列布局（行数 / 不重叠 / 居中 / 小窗口不越界）；工具栏悬停说明气泡布局（贴按钮上方 / 顶部放不下翻下方 / 左右与超宽夹回屏幕）。
- **跨屏合成**（`CrossScreenComposeTests` 102 / `CrossScreenStitchTests` 32）：单屏不变、两屏水平/垂直拼接、三屏与偏移屏、负坐标副屏、1x/2x 混合、部分相交/完全在副屏、无缝取整、标注变换映射；真实像素级拼接验证（Y 方向、接缝、透明缺口）。
- **跨屏截图拼接**（`CrossScreenCombineTests` 65）：两块屏水平 / 垂直排列的拼接几何（顶对齐 / 左对齐、空白透明、左右 / 上下顺序、按屏幕位置 vs 按选择顺序）、1x+2x 混合像素比归一、真实拼图读像素；跨屏偏好（默认关 / 拼成一张 / 按屏幕位置、往返、老快照缺字段回退、未知枚举回退）；跨屏双选区「上次选区」记录往返 / 第二块非法丢弃 / 老记录回退单屏。
- **多窗口截图**（`MultiWindowCaptureTests` 107）：选中集合切换 / 前后层级顺序 / 窗口 + 桌面底板画布；合成方案（画布像素、原位摆放、后→前绘制顺序、屏外部分只取可见、壁纸底板）；单位矩形 → 抓图像素裁剪；独立截图网格平铺（2 窗左右并排 / 3 窗 2 列网格 / 完整屏外窗口 / 桌面壁纸底板 / 空白透明 / 缺抓图留空 / 按屏幕上→下左→右排序）；真实拼图读像素；按实际遮罩出图（选中窗口矩形内保留实际像素 / 窗口外透明 / 桌面底板整屏保留）；出图方式选择条布局与命中；独立截图文档映射（平铺画布点尺寸、窗口视图 → 平铺画布变换、标注归属命中窗口 / 窗口外丢弃、id / 线宽保留、未知窗口与零尺寸拒绝）。
- **贴图透明度 / 摘要**（`PinOpacityTests` 40）：步进夹取（20–100%）、档位标题、UserDefaults 记忆；多贴图摘要与关闭/穿透状态。
- **长截图抓帧**（`LongCaptureCaptureTests` 149）：自适应间隔、**有界帧队列**（容量 / FIFO / 满队列不覆盖不丢旧帧 / 取走后腾位 / removeAll）、固定条带检测（顶部吸顶栏 + 底部底栏 + 向上/双栏组合 + 没在滚/尺寸变化）、固定条带下配准不重影（底栏从长图裁掉、不重复拼入）、向上滚动（吸顶栏留在最顶、新内容插其下、反向忽略）、**暗色稀疏文字页回归**（背景占比 >90% 下连续滚动逐像素一致、无重叠跳屏判失败不硬拼）；**预览布局/自家窗口排除** 88 项（含贴图按钮、悬浮遮罩几何、浮窗 ID 并集排除）。
- **长截图流式抓帧**（`Tests/Capabilities/LongCapture/LongCaptureStreamTests.swift`，219 项）：隐藏调试开关 `LongCaptureStreamFeature`（环境变量 > defaults > 默认 true、空白环境变量回落 defaults）、PTS 环 `StreamFrameRing`（有界 8 帧挤掉最旧 / 入环序号 / `pending` / 中间帧 `intermediates` 时间序 / `dropUpTo` / `removeAll` 保留累计收帧数 / 同 PTS 可区分）、选帧决策 `StreamFramePolicy.decide`（唯一门槛是 1/8 帧高：0 位移跳过、估不出交给会话、负位移按幅度判、**3/4 帧高与整帧都照样处理**（没有「上限保护」分支）、帧高 0 的边界）、补拼决策 `shouldBackfill`（重叠不足 / 置信不足才补，`ambiguous` / `sizeMismatch` 不补，无中间帧不补）、会话诊断 `LongCaptureStats`（拼入 / 失败分类 / 跳过 = 流式收帧 − 选中 / 轮询收帧单记 `polled` 不进跳过 / 夹到 0 / 一行汇总字段齐全，纯流式汇总不出现轮询收帧数）、行 / 列指纹版位移估计（32BGRA 像素区直接抽样、带行填充与紧凑布局一致、非法 bytesPerRow / 宽度拒绝、指纹数组版带符号位移（负 = 向上/向左）与 nil 分支）、列指纹（列号当线号、向右滚为正、按列宽算幅度）、按滚动轴选指纹的 `estimateShift(previous:current:horizontal:)`；**端到端（驱动真实的 `StreamFramePipeline` + `LongCaptureSession`）**：太密的帧跳过不拷像素 → 大跳帧拼不上 → 按时间顺序补拼 2 个中间帧（喂帧顺序 = 大跳帧 → 中间帧 → 重试原帧）→ 重试原帧成功，画布与源内容逐像素一致（无重复 / 无错位）；选帧时算好的位移原样当配准提示复用（不重算）；无中间帧时失败不硬拼（画布一字不动）；暂停丢弃环里旧帧后恢复不把暂停期画面拼进去、位移 0 的帧自己跳过；**静止画面不攥住 SCStream 的采样缓冲**（位移 0 连喂 6 帧 → 环里只留最新两帧、其余立刻放掉，之后画面动了照常选中拼入；4 帧太密只留最新两帧后大跳仍补拼成功、画布逐像素一致）；**横向滚动**（会话锁成 `.right` 后按列指纹选帧：8 / 16 列判为太密跳过、换轴向那一帧当没有基准、大跳 + 中间帧补拼后画布 0..344 列逐像素一致；强制横向下第二帧就被列指纹跳过）；**引用计数 payload 验缓冲真被释放**（`TrackedPayload` 类 init/deinit 计数接进真实 `StreamFramePipeline`：6 帧静止只留最新两帧 → 存活 payload 恰好 2 个、拼完环里 0 个存活、`reset` 后全部释放）；**流停摆看门狗 `StreamWatchdog`**（起流 2 秒无任何 sample 回调判停摆、有回调重新计时、阈值 11.99 / 12.0 与 14.49 / 14.5 边界、`silenceTimeout` / `checkInterval` 常量值）；**回退轮询后的统计口径**（流式收帧 3 / 选中 1 / 跳过 2 + 轮询 5 帧 → 跳过仍是 2、轮询收帧 5 单列、汇总带「轮询收帧 5」）。
- **录屏时间轴 / 暂停**（`RecordingTimelineTests` 65）：暂停跨度扣减、恢复帧 PTS 平移、mock 生命周期（暂停丢帧丢音频、cancel）、写盘队列被慢帧占住时 `pause()` 仍立刻返回（不在主线程 `frameQueue.sync`）且恢复帧时间戳照样扣掉暂停跨度；**录屏音频** `RecordingAudioTests` 288 项（混音、麦克风策略、PCM 编解码）。
- **输出偏好 / 通知 / 快捷键冲突 / 配置健壮性 / 引导诊断**（`OutputPreferencesTests` 82 / `OutputFormatTests` 276 / `ThumbnailNotificationTests` 68 / `HotKeyConflictTests` 69 / `ConfigRobustnessTests` 89 / `LaunchGuideDiagnosticsTests` 114）：确认动作（直存目录 / 复制 / 保存 / 贴图）与自动保存重名后缀（含 9999 个候选全占用返回 nil、不返回已存在名字覆盖）、通知布局与面板样式（含 Reduce Motion 时淡入淡出时长归零、通知「编辑」按钮布局与细节文案让位）、10 槽位冲突检测与提示文案、三处版本化快照损坏/未知版本/越界回退、自启 store、首次引导标记与文案（10 个快捷键行、菜单栏图标可显示 / 设置入口 / 权限授权步骤）、诊断文本（含历史截图 / OCR 快捷键与输出格式 / 录屏输出；**路径脱敏** 空/空白 → `-`、`~` 与 `/Users` `/home` → `~/…`、其它绝对与相对路径 → `…`，整段诊断不泄露用户名与目录名）。
- **输出格式与录屏输出**（`Tests/Domain/OutputFormatTests.swift`，276 项）：`ImageFormat`（PNG/JPEG/HEIC/TIFF 扩展名 / UTType / `supportsQuality` / 去重）、`ImageQuality`（低中高压缩率递增）、`VideoFormat`（MP4 (H.264) / MP4 (HEVC) / GIF / HEIC 的扩展名 / UTType / `supportsAudio` / `supportsSamplingRate` / 去重；HEICS 采样率 1–10 fps 归一化与下拉档位；快照 key `hevc` / `heics` 与 `formatSummary`）、`RecordingSaveBehavior` 三选；中英 `helpText` 全部非空且互不相同（GIF 写明不含声音）、GIF 采样率 `?` 说明中英文、停止确认文案按保存行为 / 格式切换（含 GIF，中英）；输出偏好 v1 快照往返 / 老快照缺格式字段保持 PNG + 高质量 / 未知格式回退；多格式编码真实解码（魔数与宽高）、JPEG / HEIC 低质量体积更小、文件名扩展名跟随格式、按格式写文件与自动保存重名 `-2.jpg`；录屏输出偏好快照往返（GIF + 采样率）/ 缺 key / 损坏 / 非 Data / 未来版本 / 未知枚举 / 缺失或越界采样率（15 默认、0→1、99→30、非标准 12 保留）/ 空白路径回退、`formatSummary`（MP4 / GIF 20 fps / 归一化）、目录解析与 `~` 展开、默认目录及只设 bookmark 判定；`RecordingGeometry` GIF 采样率归一化 / 下拉选项（补非标准当前值、去重）/ 帧延迟量化（10 fps 0.1s、15 fps 0.06/0.07 交替且 15 帧正好 1s、30 fps 0.03/0.04 且 30 帧正好 1s）、默认文件名与输出路径格式参数（含 `.gif`）；`RecordingOutput.save` 直存默认名 / 重名 `-2` / GIF `.gif` 命名与 `-2.gif` / 移动后删临时文件 / 非法目录 `writeFailed`、`copyToPasteboard` 按格式 UTType + MP4 附 `public.movie` / GIF 不附 `public.movie` 与缺文件 `readFailed`；`OutputNotice.saveToDirectory` 标题与文件名、诊断新字段（含 `GIF 15 fps`）。；`RecordingOutput.install` 原子替换（覆盖已存在目标不留临时文件、目标不存在直接 move、父目录不存在抛 `writeFailed` 且源不变；注入 moveItem 失败：目标和源都不被删、0 次 `removeItem`；成功覆盖也 0 次 `removeItem`；注入 replaceItemAt 失败：源搬回提示路径且内容完整、目标已有文件原样、不留隐藏暂存；搬回也失败时错误文案给出真实隐藏暂存路径且文件仍在）；`RecordingOutput.writeToPasteboard`（剪贴板类型表 MP4 = mpeg4Movie + movie / GIF 仅 gif、`clearContents` 返回 0 抛 `writeFailed`、`setData` 返回 false 立即抛错不写后续类型）；诊断路径脱敏后录屏目录显示 `(…)`
- **OCR 能力层**（`Tests/Capabilities/OCR/OCRTests.swift`，175 项）：归一化框 → 选区视图坐标（左下同原点只缩放平移）、归一化框 → 像素矩形（翻 Y）、阅读顺序（两行两列 / 同行左右 / 换行上下 / 空与单行 / 两栏文章按栏读 / 表格仍按行读 / 每栏不足 4 行不拆栏）、结果拼文本、默认选项（默认全部主流识别语言）、`OCRLanguage` 目录 / 归一 / 按系统支持过滤、选项快照保存精度与语言互不覆盖 / 旧快照回退默认、`OCRService` 注入 mock 引擎（成功 / 引擎不可用 / 识别失败透传）、依赖不满足抛 `dependencyRequirementUnmet`、错误描述、运行依赖 `OCRDependency`（库名 / 最低版本 / 版本比较与展示 / 不满足提示文案 / 调用前校验）、进度提示浮窗位置（贴选区上方居中 / 上方放不下翻下方 / 左右夹在屏幕内 / 占满屏尺寸不变）、精度选项存储（默认精确 / 保存快速读回 / 未知值回退精确 / 字符串键互转 / 中文名）；临时工作目录权限 0700、私有文件 0600 且写全内容、`O_EXCL` 已存在文件不覆盖；**RGBA 原始请求边界**（`validatedRawLayout` 合法布局保留行步长与总字节数、零/负尺寸 / 行步长不足 / 单边与字节上界 / 乘法溢出全部拒绝，`loadInputImage` 合法 RGBA 读回、溢出与行步长不足抛错不 trap）；**helper 子进程与直启鉴权**（60 秒超时 / 忽略 SIGTERM 后宽限期 SIGKILL / 启动前与运行中取消 / continuation 只 resume 一次；父进程可执行文件身份、私有目录 0700、请求文件 0600 单链接普通文件、输入须同目录且不超过 256 KB）。
- **翻译方向 / 按行批量回填 / 语种识别**（`Tests/Capabilities/Translation/TranslationTests.swift`，72 项）：语种标识归一（zh-Hans / zh-Hant / zh-TW / en-US / ja / ko / 大小写 / 不支持与空串 → nil）、语种自称、预设方向（10 个、无重复、无同语种互译、含自动方向与中↔英）、方向显示文案（显式 + 自动）、默认方向（中文 → 英文；英文 / 日文 / 韩文 → 简体中文；语种不明按界面语言）、`TranslationAvailability` 的可选 / 需下载语义、方向筛选（全可用保序 / 只留可用 / 默认不可用回退第一个 / 全不支持或缺失 → nil）、`TranslationBatchPlanner`（按行拆分保留空行 / 空白行不送翻译 / 请求 id 带原行号 / 按原行序回填 / 缺失与空译文行回退原文 / 单行 / 空文本）、`NaturalLanguage` 语种识别（空文本 / 空白 → nil，英 / 中 / 日 / 韩）、`TranslationFailure` 文案。
- **样式持久化**（`Tests/Domain/StylePersistenceTests.swift`，582 项）：默认载入=默认值（含不透明度 1 / 文本装饰全关）、改颜色/线宽/不透明度/文本装饰/字体/lastTool 保存后重载一致且其它工具不受影响、快照 JSON 与稳定字符串键（opacity / textBackground / textBorder / textShadow / lineDash / arrowHead）、损坏/缺字段/类型错/未知版本回退默认、老快照缺新字段回退 1 / 全关 / 实线单向、未知线型字符串回退、越界 opacity 夹取、clearPersistence、缺失工具补默认与越界夹取；单条工具记录字段损坏只跳过该工具（回退其默认）、其余样式与顶层字体 / lastTool 照常载入；未知 lastTool 回退默认工具矩形且不影响已存样式 / 字体；最近用色（去重置顶 / 最多 6 条 / 容差同色比较 / 往返与 JSON / 老快照缺字段回退空 / 坏类型不影响样式）、上一色（点当前色换回上一色 / 按工具独立 / 拖动中间帧不记 / 记同色忽略 / 换回后可再切回）。
- **交互 reducer**（`Tests/Domain/SelectionInteractionTests.swift`，115 项）：按下判定优先级（选中标注手柄 > 橡皮擦（选区内优先擦，不被已有标注命中抢走；选区外侧手柄仍拉伸）> 标注边缘命中（iShot 式：方框/文本/马赛克=边框带，箭头/画笔=线身）> 无工具时点框内主体 > 选区手柄（只吃选区外侧/边框线；有标注 / 工具激活时也优先，拉伸选区）> 激活工具 + 选区内（空白或框内）叠加画新的 > 有标注锁定选区 > 选区内部移动 > 重新框选）、边框带/线身/主体命中与手柄命中、工具激活时描边选中切换箭头、框内叠加（马赛克上写文本等）、越界选中下标忽略、双击文本标注的命中（只认文本、重叠取上层、框边容差）、多选命中辅助 annotationIndex（倒序/框内/空白 nil）、悬停光标语义（可抓位置 → 抓手，框内工具激活时 → 箭头）。
- **手势临时状态**（`Tests/Domain/SelectionDragStateTests.swift`，33 项）：`SelectionDragState.Mode` 默认值与相等性（含擦除模式 erasing、关联值手柄不同则不等）、多选拖动 / 橡皮擦快照字段默认空、`isAdjustingSelection` 只在 creating/moving/resizing 为真、值语义（拷贝后互不影响）。
- **选区子状态**（`SelectionTooltipStateTests` 47 / `ColorPickerStateTests` 120 / `TextEditingStateTests` 85 项）：悬停气泡三态机（首现延迟排期 / pending 相同不重排 / 换内容重排 / 到点先校验再上屏 / 已显示立即切换 / 收起 / 过期丢弃）、色盘 HSV（拖色轮与明度条夹取、RGB 换算、VoiceOver 通道步进、值语义）、文本编辑值状态（按内容算框、选区内夹取、结束只清 rect 与 editingID、begin 属性解析含不透明度 / 文本装饰沿用规则）。
- **OCR 选区裁剪**（`Tests/Capabilities/OCR/OCRCropTests.swift`，28 项）：1x / 2x / 非零原点选区 → 图像像素矩形、Y 翻转（视图底边 = 图像最下面几行）、越界夹取、完全在图外 / 宽高不足 1 像素 / 零尺寸 / 空选区 / 视图或图像尺寸为 0 → nil、小数像素取整（1.5x）、`crop` 尺寸与位置（右下角涂绿验证没把 Y 搞反）。
- **长图拼接**（`Tests/Capabilities/LongCapture/StitchTests.swift`，54 项）：合成内容 + 确定性噪声 → 帧间配准算真实位移（发给滚动多少无关）、向下单步/多步累加、向上从顶部拼、水平向右/向左拼、画面没动（unchanged）、滚过头 lowConfidence、帧太小 insufficientOverlap、不相关画面 lowConfidence、尺寸不一致 sizeMismatch、噪声容忍、最大长度上限 limitReached、`PixelBuffer` ⇄ `CGImage` 往返与顶行方向、**整数溢出与非法尺寸边界**（`rowByteCount` / `pixelByteCount` 负值与 `Int.max` 溢出返回 nil、failable `rgba` 构造溢出不 trap、`byteOffset` 越界 / 溢出安全返回 0）。1856×1916 选区每帧配准 ≈ 40–50ms。
- **块级 ZNCC 配准**（`Tests/Capabilities/LongCapture/BlockRegistrationTests.swift`，50 项）：`seamY`/`deltaBottom` 公式与几何校验（跨底边/越界舍弃）、梯度纹理筛选（纯色块剔除）、ZNCC 对整体亮度/对比度不变与反相/无纹理拒绝、dHash 汉明距离与近似静止；降采样粗定位 + 全分辨率精修（ds=2 精确对齐 47）、暗色稀疏文字页连续滚动逐像素一致、顶部窄带失手后整帧兜底精确对齐 100、dx 偏移超标拒绝/放宽后对齐、吸顶栏固定条带不重影、周期重复内容判 `ambiguous` + `hasAlignmentRisk` 标记与唯一纹理恢复清除。
- **长截图会话**（`Tests/Capabilities/LongCapture/LongCaptureSessionTests.swift`，98 项）：首帧建画布、同帧忽略、自动识别并锁定向下 / 向上 / 向右 / 向左四向（向上从顶部拼、向下从底部拼、水平裁掉原画面顶/底固定栏后转置复用纵向管线、原画面左右侧栏按条带排除）、带符号 hint 快路径、反向滚回已拼内容忽略、拼不上的失败计数与成功后清零、锁定方向后失败、非法帧 sizeMismatch、最大长度 limitReached；**滚轮事件方向提示**（`hintDirection` 只记提示不锁方向、提示与内容实际方向不符时帧配准照常锁对、已锁定方向后提示不再改、横向提示 + 右移内容锁向右；`ScrollEventDirectionResolver` 精细滚轮 4 点 / 普通滚轮 1 行阈值、主轴取幅度大的轴、反向抵消、方向去重、`reset` 后可重报、NaN / 无穷脏值忽略）。
- **画布存储（CanvasBuffer）**（`Tests/Capabilities/LongCapture/CanvasBufferTests.swift`，98 项）：mmap 默认后端与内存后端（`TSHOT_CANVAS_RAM=1` 仅 Debug 构建生效，Release 编译剔除、恒走 mmap）等价、基本追加 / `appendDown`（含横向偏移）/ `replace(with:)` 与视图 append、缩略预览与零拷贝 `CGImage` 生命周期、`toPixelBuffer` / `==`（另测纯函数解析 `TSHOT_CANVAS_RAM` 只认 `1`、`forceMemory` 可注入）；**写时复制导出快照**（`makeCGImage` 后再 append / `prepareUpward` memmove / 内存后端 realloc 不改写已导出图，连续两次导出共享只读存储、`PixelBuffer` 导出后改写源数组不影响已导出图）；**边界**（`appendUp` 的 `topBand` 超当前画布高或超 `maxRows` 拒绝且高度不变、`ImageTranspose` 尺寸乘法溢出返回空图不崩溃）。
- **长截图预览布局与悬浮遮罩几何**（`Tests/Capabilities/LongCapture/LongCapturePreviewLayoutTests.swift`，93 项）：面板优先放选区左侧、左边放不下放右侧、两侧都不行夹回屏幕、垂直夹紧、第二块屏坐标、预览图等比缩放/贴顶/贴底/非法输入、面板内部区域不重叠与按钮顺序（完成→保存→取消）+ 常驻两行操作说明区域（宽 240 / 高 28 / 位于状态与按钮行之间，面板高 428、预览视口仍 240）；悬浮遮罩边框/压暗镂空严格落在选区外（2x 屏距边界 2px、分数坐标同样包住），保证自身 overlay 不会被采进长图；自家窗口排除策略 `OwnWindowExclusion`（显式窗口号 / CGWindowList PID 列表 / bundleID 取并集，其它 App 不误排除）。
- **工具栏布局** 新增长截图按钮断言（在撤销左边、点击命中 → `.longCapture`）。
- **状态栏图标开关**（`Tests/Domain/StatusBarVisibilityTests.swift`，8 项）：默认隐藏、打开/关闭读回一致、值变化才发通知、UserDefaults 键名固定、开关文案（设置与首次引导共用）非空。
- **授权后自动继续**（`Tests/Domain/PermissionResumeTests.swift`，39 项）：偏好默认开启 / 版本化快照写读 / 损坏与未知版本回退；等待状态机 arm / 未授权保留 / 授权消费一次 / 取消 / 覆盖 / 超时边界丢弃。
- **状态栏 logo 图标**（`Tests/Domain/StatusBarIconTests.swift`，9 项）：尺寸 18×18、template（随菜单栏深浅色灰色着色）、2x 位图验证「水」「丁」两处有墨且中间留白、`makeImage(size:)` 自定义尺寸仍为 template。
- **本地化 & 悬停说明**（`Tests/Domain/L10nTooltipTests.swift`，132 项）：语言解析（跟随系统简繁中文 / 英 / 日 / 韩 / 法 / 德 / 西 / 葡 / 意 / 俄与回退、显式语言覆盖）、取文案与 `%@` / `%1$@` 占位符替换、9 份译文表完整性（每语言 591 条、非空、占位符数量一致）、新增文案（橡皮擦 / 层级 / 先选中标注 / 不透明度 / 文本背景·边框·阴影 / 线型·箭头方向 / 退出确认与暂存删除失败提示 / 翻译开关与译文浮窗）9 种语言译文、工具栏各按钮与滑块悬停说明（中/英、标题 + 当前快捷键 + 本地化工具说明、确认按钮跟随确认动作、色点越界回退、滑块带当前值）、简洁无障碍标签、语言选项名。
- 输出 `✅ N 项断言全部通过` 即通过（失败会以非 0 退出码结束，可挂 CI / git hook）。

改动 `SelectionView` 的交互或 `ScreenCapturer` 的坐标换算后，先跑这个脚本再提交。

## 开发时建议

- 提交 / push 前可以启用仓库自带的钩子：`bash scripts/install-git-hooks.sh`（启用后 `git push` 前自动跑 `scripts/ci-local.sh`，包含 `xcodebuild test`）
- 纯逻辑改动请先补单测；AppKit 界面部分至少保证 `swiftc -typecheck` 通过
- **新增能力（v1.0.30）**：`WindowCapturePickerTests` 24（鼠标下窗口选取 / 遮挡剔除）、`RecordingTrimTests` 108 + `RecordingTrimExportTests` 80（裁剪区间纯逻辑：单段夹取拖动、多段分割 / 删段 / 拖动微调 / 播放跳过空隙 / 多段文案与帧数；真实 mp4 / HEVC / gif / HEIC 动图导出（HEVC 保留 hvc1 与音轨）、2 秒 GIF 多段拼接与边界帧截断、MP4 多段拼接保留音轨）。
- **录屏叠加增强**（`Tests/Domain/RecordingOverlayTests.swift`，76 项）：键盘按键文字拼装（字母 / 组合键修饰顺序 / 空格 / 回车 / 方向键 / 功能键 / 无字符回退 / 纯修饰键不显示）、淡出曲线与可见条目过滤（过期剔除、最多 4 条）；叠加几何（标注视图坐标 → 输出像素变换、右下角画中画宽高比 / 留白 / 竖构图限高 / 圆角、按键字号夹取 / 胶囊尺寸 / 整排居中不重叠）；音量表（dB 归一化、点亮段数、警示段、上升快回落慢）；`RecordingOverlayState`（标注增删撤销清空、按键、reset）；`RecordingOptionsStore` 新字段往返与老快照回退；`RecordingCompositor` 像素级验证（无叠加原样返回、标注只描边且上下方向正确、摄像头画中画与外部不变、按键胶囊底色、过期按键不合成、像素缓冲池复用连续合成不覆盖仍在使用的上一帧缓冲）；`AccessibilityItemsTests` / `AccessibilityAuditTests` 同步控制条新增「标注 / 按键 / 镜头」开关（3 开关、11 个焦点控件）
- **新增能力（v1.0.32）**：`SelectionNumericEditTests` 73（选区数值编辑解析/夹取/像素换算）、`OutputTransformTests` 81 + `FileNameTemplateTests` 68（整图旋转翻转像素级、模板渲染清洗截断回退、`FileNameContext` JSON 往返 / 缺字段与坏类型回退默认）、`ColorToolsTests` 120（HEX/RGB/HSL、格式/最近取色存储回退、色块行布局）、`WindowCapturePickerTests`、`RecordingTrimTests` + `RecordingTrimExportTests`。
