# tShot

纯原生、超轻量的 macOS 截图工具：Swift + AppKit + ScreenCaptureKit，无第三方依赖。

## 功能

- **⌥⌘A 全局热键**（或点菜单栏相机图标 →「截图」）唤起；**快捷键可配置**：状态栏菜单「设置…」（⌘,）里有**两个录制框**——截图快捷键（默认 **⌥⌘A**）和录屏快捷键（默认 **⌥⌘R**），各自录制/恢复默认/持久化，立即重新注册；**菜单「截图」「录制屏幕…」右侧显示的就是各自当前实际生效的快捷键**
- **选区录屏（MP4）**：按录制热键 **⌥⌘R**（或菜单「录制屏幕…」）→ 复用截图那套选区遮罩（冻结屏、拖选/移动/八向拉伸、ESC/右键取消、**不显示标注工具栏**，底部提示「回车开始录制 · ESC 取消」）→ 选区旁悬浮控制条 **「● 开始录制」/ 直接回车开始**（也可点 ✕ 取消）→ 录制中**全程悬浮录屏区红框**（3px 红边 + 深色外描边，点击穿透、不会被录进视频）和悬浮控制条（红点 + 计时 mm:ss +「■ 停止」） → 停止后弹保存面板存 **mp4**（默认桌面 `tShot yyyy-MM-dd HH.mm.ss.mp4`）；**只录选区**（不做全屏录制）；ScreenCaptureKit H.264，自动排除自家窗口（遮罩/控制条/红框不会录进去）；**录屏选项**在设置里：**帧率** 10/15/24/30/60 fps（默认 15）、**显示光标**（默认开）；无声音（`RecordingOptions.capturesAudio` 字段已留，后续接）
- 全屏遮罩：先把屏幕「冻结」成一张截图再铺满显示，鼠标/键盘完全锁在遮罩里
- 拖拽框选；**选区可整体拖动**（内部按住拖）、**八向手柄拉伸**（四角+四边中点）、**选区外按下重新框选**
- **五种标注工具**：选区出来后工具栏第一行图标 `[□ 方框][↗ 箭头][〜 画笔][T 文本][▦ 马赛克]`；点了工具（或选中已画标注）才在**下方展开第二行属性区**，且**点过工具后属性区保持展开**（粘性，撤销/重做/取消选中都不收起，只有重新框选才重置；既无工具也无选中时，属性区显示/编辑“上次用的工具”那套）；**选中工具后画完标注工具不退出**（再点工具按钮才取消）；**一旦画了标注，大选区锁定**：不能再拖动/拉伸/重新框选，方向键也不挪选区（撤销到无标注后解锁）
  - **方框 / 箭头 / 画笔**：预设 5 色（红/黄/绿/蓝/白）+ **自定义 HSV 色盘**（圆盘色相-饱和度 + 明度条，任意 RGB 色）+ **大小滑块**（线宽 1–20 点）；画笔是一笔自由曲线（按点采样，拖动即画）
  - **文本框（iShot 式）**：选中文本工具后**点一下就直接出现输入框**（不用拖框；NSTextView，支持中文输入法）→ 输入时**随字数向右扩展**、**回车换行就向下扩展**（**不再自动换行**）；**输入时不画背景**，只有一圈**同色的细边框**，落成后只显示文字；按 **Esc** 或点外面收下文字落成标注（空文本丢弃）；**双击已有文本标注可重新进入原位编辑**（预填原文、沿用它的字体/字号/颜色；改成空白则删掉该文本）；文本自动尺寸（**没有四角手柄**），拖主体/边框带移动；可配 **字号（滑块 8–72）/ 颜色 / 字体**（字体按钮显示当前字体的**本地化名**，如「苹方-简」；菜单按系统语言显示家族名）；**默认字体跟随系统语言**（中文→苹方，日→Hiragino，韩→Apple SD Gothic Neo）；预览与最终合成图共用同一套逐行渲染
  - **模糊（马赛克）**：拖一块区域 → 按格子大小像素化（缩小取样 + 最近邻放大）；可配 **大小**（格子尺寸滑块 4–40 点，实时重建）和 **类型**（属性区「马赛克」按钮弹出类型菜单，目前只有马赛克；马赛克区域不显示颜色圆点）
  - **各工具属性互相独立**：方框 / 箭头 / 画笔 / 文本 / 马赛克各自记自己的颜色、大小等，切到哪类标注就显示哪套
- **标注可再编辑**：画完自动选中（焦点留在刚画的标注上）；之后点任意标注可重新选中——拖主体移动，拖方框四角改大小/坐标，**拖箭头尖端像钟针一样转指向**（同时可改长度）、拖尾端改起点；选中时改颜色/线宽直接作用于它（并记为该类型工具的当前属性）；回车时把标注合成进截图
- **回车** / 工具栏 **✓** 确认 → 选区截图直接进入剪贴板（PNG + TIFF）；工具栏 **⤓ 下载图标** 弹出系统保存窗口（NSSavePanel）把最终图（含标注）存到自选位置（默认文件名 `tShot yyyy-MM-dd HH.mm.ss.png`、桌面）；**ESC / 右键**取消
- **方向键**平移当前焦点：选中标注时移动标注（方框/箭头都行），否则移动选区；按住 **Shift** 一次 10 点
- **工具样式会记住**：每个工具的颜色 / 大小（线宽/字号/格子大小）、文本字体、上次用的工具都存 UserDefaults，重启后仍生效；设置窗口「恢复默认工具样式」一键回默认
- **选区文字识别（OCR）**：框好选区后点工具栏右侧的 **文字识别按钮**（`text.viewfinder` 图标，在长截图按钮左边），或按 **`t`** 键 → 选区上方立刻出现「正在识别文字…」转圈提示 → 用本地 Vision 识别选区内文字 → 收提示、弹出结果浮窗（只读、可选中，**「复制」**一键进剪贴板，**「关闭」/ Esc** 关窗，关窗后键盘还给遮罩）；没识别到文字 / 识别失败会用系统提示说明原因，选区无效时只会响一声；**识别精度可配置**（精确 / 快速）——设置窗口「文字识别（OCR）精度」下拉，或在截图工具栏**右键 OCR 按钮**弹菜单切换，存 UserDefaults 下次仍生效（快速档结果窗标题会标「快速档」）
- **撤销 / 重做（PS 式历史）**：每一步一快照，**只包含文档内容（选区 + 标注）**——新建标注、移动/拉伸选区或标注、改颜色/线宽、方向键微调都可撤销/重做；**工具栏/交互状态（当前工具、选中标注、颜色线宽、色盘开关）独立于历史，撤销/重做不回滚它们**；工具栏 **↶ / ↷** 按钮或 **⌘Z / ⇧⌘Z**（不可用时按钮变暗；撤销后做新操作会清空重做栈；重新框选清空历史）
- **长截图**：拖出选区后点工具栏的 **长截图按钮（scroll 图标，在撤销左边）** 进入长截图模式：遮罩退场、焦点还给原 App，你在选区内自己滚动；工具**定时抓选区画面 → 自动识别滚动方向（上/下/左/右）→ 帧间配准算出真实位移 → 累进拼接**，左侧悬浮面板实时显示拼接预览、已拼尺寸、方向与警告；点**完成**写剪贴板（同 ✓）、**保存…** 走 NSSavePanel 存 PNG（同 ⤓）、**取消**退出。出图走长图能力层（`Capabilities/LongCapture`）
- 多屏支持（每块屏各一个遮罩窗口）
- 像素精确：按「图像像素 ÷ 屏幕点」实际比例换算，兼容 1x / 2x 屏和缩放模式

## 环境要求

- macOS 14+
- Xcode（当前开发环境：macOS 27.3 / Xcode 27.3 / Swift 6.4）
- 打开 `tShot.xcodeproj` → ⌘R 运行（临时建议装完整 Xcode 以便断点调试；编译可用 Command Line Tools 配合 xcodebuild）

## 首次运行：屏幕录制权限

macOS 的 TCC 要求用户手动授权，只需一次：

1. 运行后按 **⌥⌘A** 或点菜单栏图标 →「截图」
2. 弹出「需要“屏幕录制”权限」→ 点「打开系统设置」
3. **系统设置 → 隐私与安全性 → 屏幕录制** → 勾选 **tShot**
   - 列表里没有的话，点 `+` 手动选 `tShot.app`：Xcode 调试版在
     `~/Library/Developer/Xcode/DerivedData/tShot-*/Build/Products/Debug/tShot.app`
4. 授权后系统可能要求「退出并重新打开」→ 在 Xcode 里停止（⌘.）再 ⌘R

> 调试版使用自动签名（ad-hoc），每次重新构建后系统有时会要求重新授权，属正常。
> 想固定签名身份可以建一个自签名证书（钥匙串访问 → 证书助理），以后就不反复弹了。

## 使用

| 操作 | 效果 |
|---|---|
| 当前热键（默认 **⌥⌘A**）/ 菜单栏图标 → 截图 | 唤起遮罩（屏幕冻结）；菜单里「截图」右侧显示的是当前生效热键 |
| 菜单「设置…」（⌘,） | 打开设置窗口：**截图快捷键 / 录屏快捷键**各一个录制框，点框 → 按新组合键（需含 ⌘/⌥/⌃，Esc 取消）→ 立即生效并保存；各自「恢复默认」回 ⌥⌘A / ⌥⌘R；「录屏选项」调帧率（10/15/24/30/60 fps）与显示光标；「恢复默认工具样式」清掉记住的颜色/大小/字体 |
| **⌥⌘R** / 菜单「录制屏幕…」 | 开始选区录屏：拖选区域（可移动/拉伸调整）→ 控制条点「● 开始录制」或按**回车**开始；**ESC / 右键 / ✕** 取消；已停着选区时按回车=开始录制当前选区 |
| 录制中：红框 + 悬浮控制条 | 录屏区四周全程悬浮红框标出录制范围（点击穿透）；控制条显示计时与「■ 停止」 |
| 录制中控制条「■ 停止」 | 结束录制（红框/控制条收起）→ 保存面板选位置存 `.mp4`（取消保存则删除临时文件） |
| 截图与录屏互斥 | 选区/录屏流程进行中时，另一边的热键/菜单入口不响应 |
| 在遮罩上拖拽 | 框出选区 |
| 选区**内部**按住拖 | 移动选区（尺寸不变，不许移出屏幕） |
| 拖**八个手柄**（四角 + 四边中点） | 拉伸选区；拖过对边会自动翻转 |
| 在选区**外**按下拖 | 重新框选（旧标注清空） |
| 点工具栏 **方框 / 箭头 / 画笔 / 文本 / 马赛克** | 进入对应工具：方框=拖矩形；箭头=从按下点指向松开点；**画笔=一笔自由曲线**（按住拖动）；**文本=点一下该处直接出现输入框**（不用拖框；随字数向右扩、回车换行向下扩，不自动换行；Esc 或点外面收下，空文本丢弃）；**马赛克=拖一块区域做像素化**。**属性区（颜色 / 字体 / 类型 / 大小 / 色盘）此时才出现**；**画完一个标注工具仍保持选中**，可在别处继续拖画下一个；再点一次工具按钮才取消 |
| **工具激活时按下**（iShot 式） | 看按在哪：**按在已有标注的「边」上 → 选中并拖动它**（方框/文本/马赛克=边框带约 4–6 点；箭头/画笔=整条线身；工具不退出，可连续切换不同箭头）→ 可连续选中切换；**按在框内部或选区内空白 → 按当前工具叠加画新的**（比如在马赛克上写文本、在方框里再套方框）；按选中标注的手柄 → 拉手柄改大小/指向；按选区外 → 大选区锁定，无反应 |
| 点任意已画标注 | 没选工具时点框内也算；工具激活时按**边框带/线身**（框内留给叠加画）。选中后有方框/文本/马赛克四角小方块、箭头两端圆点（画笔没有手柄），可继续编辑 |
| 拖**选中标注的手柄** | 方框/文本/马赛克改大小（文本改框宽会重新换行；马赛克改区域）；箭头拖尖端=转弯指向并改长度、拖尾端=改起点；**手柄优先于画**（工具激活时也能拉刚画的标注） |
| 文本编辑框（NSTextView） | 无背景、同色细边框；输入中文/英文；**不自动换行**，随字数向右扩、回车换行向下扩（框自动变大）；**Esc** 或点外面结束并落成标注；空文本不生成 |
| **双击文本标注** | 重新进入原位编辑：预填原文、沿用该标注的字体/字号/颜色（光标在末尾）；Esc / 点外面收下（记一步撤销历史）；改成空白则删掉这个文本标注；工具激活时也能双击 |
| 有标注时拖选区 / 拉选区手柄 / 选区外拖 / 方向键（未选中标注） | **大选区已锁定，全部拦截**（撤销到没有标注后解锁，才能移动/拉伸/重新框选选区） |
| 鼠标悬停在可抓位置 | 光标变成**张开抓手**（标注边缘/线身、选中标注的手柄、没工具时的框内主体）；按住拖动时变**闭手**，松手按落点恢复 |
| 拖**已有标注**（边框带/线身；没工具时框内也行）/ 方向键 | 选中并移动标注（限制在选区内；画笔按整条路径平移）；Shift+方向键一次 10 点 |
| 拖**方框四角手柄** | 改方框大小/坐标（拖过对边自动翻转） |
| 拖**箭头尖端圆点** | 像钟表指针一样绕着尾端转指向（同时可改长度）；拖尾端改起点 |
| 第二行属性区（随当前工具变化） | 方框/箭头/画笔/文本：**颜色圆点 + ＋ 色盘**；文本多一个**字体按钮**（弹系统字体家族菜单，按系统语言显示本地化家族名如「苹方-简」）；马赛克只有**「马赛克」类型按钮**；滑块按工具含义：**线宽 1–20（方框/箭头/画笔）、字号 8–72（文本）、格子大小 4–40（马赛克）**，右侧显示数值；选中标注时立即改它并实时重绘（文本重排、马赛克重算），否则改当前工具的默认；换工具或选中另一种标注时，属性区跟着切到它自己那套 |
| 点选区内空白（未选工具） | 取消选中标注（有标注时大选区仍锁定） |
| **回车** / 点工具栏 **✓**（最右） | 把选区截图（含方框/箭头标注）写入剪贴板 → 到微信/备忘录/预览里 ⌘V 直接粘贴，并关闭遮罩 |
| 点工具栏 **↶ / ↷** 或 **⌘Z / ⇧⌘Z** | 撤销 / 重做上一步（每步快照只含选区+标注；工具栏状态不动；新框选会重置历史） |
| 点工具栏 **scroll 图标**（↶ 左边） | 进入**长截图模式**：遮罩退场、焦点还给原 App；在选区内正常滚动页面，会自动识别方向并拼接，左侧悬浮面板实时预览；面板上 **完成**=复制到剪贴板、**保存…**=选位置存 PNG、**取消**=退出 |
| 点工具栏 **⤓ 保存图标**（紧挨 ✓ 左边） | 弹出系统保存窗口（NSSavePanel）：选位置/文件名（默认桌面 + `tShot yyyy-MM-dd HH.mm.ss.png`）→ 保存后关遮罩；**取消** 则恢复遮罩继续编辑 |
| **方向键**（Shift = 10 点/步） | 平移当前焦点：选中了标注 → 移动该标注；否则 → 移动选区（方框/箭头都支持，夹在边界内） |
| **ESC** / 右键 | 取消并退出遮罩 |
| 点工具栏**文字识别按钮**（`text.viewfinder` 图标）/ 按 **`t`**（选区有效时） | 识别选区内文字（本地 Vision，离线、无需额外权限）→ 结果浮窗（只读可选中）：**「复制」**（或 ⌘C）把文本写进剪贴板（按钮短暂变「已复制」）、**「关闭」**（或 Esc）关窗，关窗后键盘还给遮罩；没识别到文字 / 识别失败弹提示；正在原地编辑文本或选区无效时不识别（无效选区只响一声） |

换热键：状态栏菜单 →「设置…」里直接录制；截图默认 `HotKeyConfig.defaultValue`（⌥⌘A）、录屏默认 `HotKeyConfig.recordingDefaultValue`（⌥⌘R），按 `HotKeySlot`（capture / recording）分别存 UserDefaults。

## 代码结构

```
tShot/
├── main.swift                # NSApplication 入口（.accessory：无 Dock 图标）
├── AppDelegate.swift         # 状态栏菜单、热键接线、设置窗口（只做接线）
├── CaptureFlowController.swift # 截图流程编排：权限检查 → 逐屏冻结 → 铺遮罩 → 剪贴板 / 保存面板 / 取消恢复
├── HotKeyConfig.swift        # 热键配置：键码表、显示串（⌥⌘A）、菜单 keyEquivalent 换算、录制解析、UserDefaults 持久化
├── HotKeyCenter.swift        # Carbon RegisterEventHotKey 全局热键（不需要辅助功能权限）；支持换键/临时停用
├── SettingsWindowController.swift # 设置窗口：截图/录屏两个快捷键录制框（本地事件监听、Esc 取消、恢复默认）+ 恢复默认工具样式
├── RecordingFlowController.swift # 选区录屏流程：入口 → 权限 → 冻结屏+遮罩选区（SelectionView 录制选区模式）→ 控制条 → ScreenRecorder.live() → 保存面板
├── RecordingControlPanel.swift   # 录制控制条（无边框悬浮面板）：就绪「● 开始录制 / ✕」/ 录制中「红点+计时 mm:ss+■ 停止」
├── RecordingFramePanel.swift     # 录制中选区的悬浮红框（点击穿透、screenSaver+1 层级、不录进视频）
├── RecordingOptionsStore.swift   # 录屏选项持久化（帧率 / 显示光标，UserDefaults）
├── MaskWindow.swift          # 无边框、不透明、level = .screenSaver 的遮罩窗口
├── SelectionView.swift       # 选区视图本体：状态属性 + 冻结画面/压暗/手柄/尺寸绘制 + 坐标夹取
├── SelectionView+Styling.swift     # 工具栏/色盘联动、属性同步、撤销重做（beginEdit/endEdit/performEdit）
├── SelectionView+Interaction.swift # 鼠标/键盘事件：选区与标注的交互分发（含 `t` → 选区文字识别）
├── SelectionView+Annotations.swift # 标注草稿/编辑、字体菜单、文本原位编辑（TextEditorView）
├── SelectionToolbarLayout.swift  # 工具栏/色盘纯布局：按钮矩形、贴选区上下翻转、夹回视图、点击命中、滑块加宽命中区（可单测）
├── SelectionToolbarPainter.swift # 工具栏/色盘绘制（纯 UI 装饰，不进导出图）：图标、色盘圆盘缓存、滑块
├── ScreenshotOutput.swift    # 截图输出：PNG 编码、默认文件名、原子写文件、剪贴板（PNG+TIFF）（可单测）
├── ScreenCapturer.swift      # ScreenCaptureKit：抓整屏 / 按选区裁剪
├── SelectionGeometry.swift   # 选区纯几何：建框、命中、移动、拉伸、有效性（可单测）
├── CaptureGeometry.swift     # 屏幕坐标 → 像素矩形换算（可单测）
├── Annotation.swift          # 标注数据：稳定 id + 方框 / 箭头 / 画笔(points) / 文本(rect,text,fontFamily) / 马赛克(rect) + 颜色 + 大小（lineWidth 语义随形态：线宽/字号/格子大小；== 只比内容不比 id）
├── AnnotationDocument.swift  # 文档内容（选区 + 标注）= 撤销/重做快照单元；按 id 查找标注（纯 Swift，可单测）
├── ToolStyleStore.swift      # 每工具各自属性（颜色 + 线宽/字号/格子大小）+ 文本字体 + 上次用的工具；滑块范围、属性归属规则；UserDefaults 版本化持久化（损坏回退默认）（可单测）
├── SelectionInteraction.swift # 选区/标注交互的纯决策：鼠标按下走哪种模式（手柄/画新的/拖动标注/锁定/移动拉伸选区/重框），优先级可单测
├── AnnotationSession.swift   # 标注交互状态机：工具 / 选中标注 id / 色盘开关、属性区显隐规则（纯 Swift，可单测）
├── HistoryStack.swift        # 通用撤销/重做历史栈（纯 Swift，可单测）
├── AnnotationGeometry.swift  # 标注坐标/点换算、箭头头部、手柄命中与变形、画笔逐段命中与平移夹取、HSV→RGB（纯函数，可单测）
├── AnnotationPainter.swift   # 标注的唯一绘制实现（视图坐标，随 CTM 缩放）；屏幕预览与导出共用同一份，保证所见即所得
├── AnnotationRenderer.swift  # 导出：把「视图坐标」经 CTM 映射到输出像素，交给 AnnotationPainter 烧录进裁剪后的截图
├── TextBoxRenderer.swift     # 文本框渲染：按框宽自动换行（CoreText），由 AnnotationPainter 统一调用
├── LongCaptureController.swift   # 长截图模式编排：选区边框/压暗悬浮窗（穿透鼠标）+ 抓帧循环 + 会话驱动 + 完成/保存/取消 + 焦点还给原 App
├── LongCapturePreviewPanel.swift # 长截图左侧悬浮预览面板：自绘方向/预览/状态/警告 + 完成·保存·取消按钮（非激活面板）
├── LongCapturePreviewLayout.swift # 预览面板纯布局：放左侧/右侧兜底/夹回屏幕、预览图贴顶或贴底绘制矩形、面板内部区域（可单测）
├── ScreenPermission.swift    # 屏幕录制权限检查 / 申请 / 打开系统设置
├── NSScreen+Display.swift    # NSScreen → CGDirectDisplayID
├── Capabilities/Recording/   # 录屏能力层（已备好，尚未接 UI）
│   ├── RecordingModels.swift # RecordingRegion / RecordingOptions / RecordingResult / RecordingError（纯数据，不出现 SC/AV 类型）
│   ├── RecordingGeometry.swift   # 帧率归一化、选区合法性、sourceRect 翻 Y、像素尺寸×scale 取偶、帧间隔/时长、计时格式 mm:ss、默认文件名（纯函数，可单测）
│   ├── VideoFrameWriting.swift   # 视频帧写入协议（CMSampleBuffer → 文件）
│   ├── AssetWriterVideoWriter.swift # AVFoundation H.264/.mp4 流式写入（首帧 PTS 开会话、背压掉帧、空录制清理）
│   ├── ScreenStreaming.swift     # 屏幕帧流协议（区域 → 持续出帧）
│   ├── ScreenCaptureKitStream.swift # ScreenCaptureKit SCStream 实现（只取 complete 帧、排除自家窗口）
│   ├── ScreenRecorder.swift      # 能力层入口：start/stop/cancel 生命周期 + 帧写入串行队列（可单测）
│   └── ScreenRecorder+Live.swift # static live() = ScreenCaptureKitStream + AssetWriterVideoWriter
├── Capabilities/OCR/         # OCR 能力层（选区内文字识别：按 `t` 触发）
    ├── OCRModels.swift       # OCRTextLine / OCRResult / OCROptions / OCRError（纯数据，不出现 Vision 类型）
    ├── OCRGeometry.swift     # 归一化框 → 选区视图/像素坐标、阅读顺序排序（纯函数，可单测）
    ├── OCRRecognizing.swift  # 能力接口协议（换引擎只换实现）
    ├── VisionOCRRecognizer.swift # Vision VNRecognizeTextRequest 实现（本地离线、无需权限）
    ├── OCRService.swift      # 能力入口（默认 Vision，可注入 mock/别的引擎）
    ├── OCRCrop.swift         # 选区裁剪纯几何：视图坐标（左下原点、点）→ 图像像素（左上原点、整像素、夹取）（可单测）
    ├── OCRResultPanelController.swift # 识别结果浮窗：只读可选中 NSTextView + 「复制」/「关闭」/Esc；层级高于遮罩（可单测不了，走 typecheck）
    ├── OCRSelectionService.swift # 胶水层：裁剪 → 显示进度提示 → OCRService.live 识别 → 收提示 + 结果浮窗 / 错误文案；运行中忽略重复触发；关窗后把 key window 还给遮罩
    ├── OCRProgressHUD.swift  # 「正在识别文字…」转圈小浮窗：贴选区上方（放不下翻下方），高于遮罩、不抢键盘、不拦鼠标
    └── OCROptionsStore.swift # 精度档位持久化（精确/快速）：设置窗口下拉与 OCR 按钮右键菜单读写，缺失/未知值回退精确（可单测）
└── Capabilities/LongCapture/ # 长图能力层（纯 Swift/CoreGraphics，可单测；界面侧由 LongCaptureController 驱动）
    ├── LongCaptureModels.swift   # ScrollDirection / StitchConfig / StitchAlignment / StitchFailure / StitchOutcome
    ├── PixelBuffer.swift         # RGBA8 像素缓冲 + CGImage 互转（第 0 行是顶部）
    ├── ScrollStitch.swift        # 核心：重叠配准算真实位移 + 把新帧拼进长图（四方向，纯函数，可单测）
    ├── LongImageStitcher.swift   # 有状态封装：按顺序喂帧，第一帧建画布，自动配准拼接
    └── LongCaptureSession.swift  # 长截图会话状态机：自动探测并锁定方向、累进拼接、失败计数、长度上限（可单测）
Tests/
├── GeometryTests.swift       # 几何纯函数断言
└── main.swift                # 测试入口
scripts/test.sh               # 一键跑单测（swiftc 编译 + 运行）
```

## 截图流程

```
⌥⌘A / 菜单「截图」
  → 权限检查（无权限则引导去系统设置）
  → ScreenCapturer.captureFullScreen：逐屏抓一张冻结截图（此时还没弹遮罩）
  → 激活 App，presentMask：每块屏建一个 MaskWindow，contentView = SelectionView(截图)
  → 用户拖选 / 移动 / 拉伸 → 回车
  → 视图坐标 → 窗口坐标 → 全局屏幕坐标（convert → convertToScreen）
  → ScreenCapturer.crop：CaptureGeometry.pixelRect 把屏幕坐标换算成像素矩形，从冻结图裁出
  → AnnotationRenderer.render：把标注（方框 / 箭头，AnnotationGeometry 换算到裁剪图像素）画进裁剪图
  → 写剪贴板（NSPasteboard：PNG + TIFF）
```

## 设计要点（踩过的坑）

- **为什么「先截图、后遮罩」**：遮罩窗口是不透明的，里面画的是一张冻结截图。底下没有任何真实窗口，鼠标点哪儿都只会落到自己的 SelectionView 上，物理上不可能点到下层 App；同时也避免了「隐藏遮罩→等 90ms→再抓屏」这种把遮罩拍进去/时机不稳的问题。
- **遮罩为什么能盖住菜单栏和 Dock**：`NSWindow.level = .screenSaver`（1000），高于菜单栏(24)、Dock(20)；`collectionBehavior` 加上 `.canJoinAllSpaces / .fullScreenAuxiliary`。
- **无边框窗口怎么收键盘**：`canBecomeKey` 重写为 `true`；视图 `acceptsFirstResponder` + `acceptsFirstMouse`；`makeFirstResponder(view)`。否则 ESC/回车收不到，第一下点击也会被吞。
- **为什么还要 `NSApp.activate(ignoringOtherApps: true)`**：macOS 14+ 新的 `NSApp.activate()` 在热键唤起这种后台时机**不生效**（实测 `isActive` 仍为 false），键盘事件还会发给原来的 App；旧 API 实测有效。只在前台才激活，避免对系统玻璃窗口（`_NSGlassEffectWindow`）调 makeKeyWindow 刷警告。
- **两套坐标系**：选区是 Cocoa 屏幕坐标（主屏左下为原点、单位点）；`CGImage.cropping` 是左上原点、像素。`CaptureGeometry` 负责翻转 Y 并乘「图像像素 ÷ 屏幕点」的比例。
- **偶奇填充**：`NSBezierPath` 偶奇规则（大矩形 + 选区小矩形）＝选区外压暗、选区保持原亮度，不需要透明洞。

## 测试

```bash
bash scripts/test.sh
```

- 脚本开头先对 App 全部源码 `swiftc -typecheck`（防止「单测全绿但 App 编不过」），再用 `swiftc` 把纯逻辑源码与 `Tests/*.swift` 编成一个命令行测试程序，不需要启动 App，也不需要屏幕录制权限。当前共 938 项断言。
- 覆盖：拖框方向归一化、手柄/内部/外部命中（含 8 点容差与角优先）、移动与边界夹紧、拉伸与越界翻转、有效选区判定、手柄点位、1x/2x/多屏/越界/非法输入的像素换算、箭头头部几何（±25°、线宽比例、短箭头夹紧、零长度）、标注角/箭头端点手柄命中、方框变形翻转、箭身命中、箭头平移夹紧、HSV→RGB（红/绿/蓝/橙/灰/黑/绕圈）、色盘点→(色相,饱和度)（右/上/左/下/半半径/圆心/圆外夹紧）、明度条位置→明度（含上下夹紧、零高度）。
- **`HotKeyConfig`**（`Tests/HotKeyConfigTests.swift`，29 项）：截图默认 ⌥⌘A、录屏默认 ⌥⌘R（两个槽位独立及默认值）、修饰键显示顺序 ⌃⌥⇧⌘、F 键/方向键的菜单 keyEquivalent 换算、⚠️校验（无修饰/仅 Shift/未知键拒绝）、从 NSEvent 录制（合法/非法）。
- **`HistoryStack`**（`Tests/HistoryTests.swift`，27 项）：commit 忽略无变化、多步撤销/重做、撤销后新操作清空 redo、撤到底/重做到底、reset、结构化文档快照。
- **`AnnotationSession` 状态机**（`Tests/AnnotationSessionTests.swift`，51 项）：属性区显隐规则与粘性展开（点工具后常驻、resetAll 才清）、点工具同键取消/换键清选中并收色盘、画完自动选中且工具保持选中（不退出）、按稳定 id 选中/取消选中（重复点幂等）、色盘开关与「＋」只收起不重开、`resetAll`。
- **数据模型**（`Tests/DocumentModelTests.swift`，62 项）：Annotation 稳定 id（拷贝不变、改属性不变、新建不同）与 `==` 忽略 id、AnnotationDocument 按 id 查找同名标注与删除后下标变化、HistoryStack 撤销/重做后 `contains(id:)`、ToolStyleStore 默认值/各工具互不共用/滑块范围夹取/adopt/styleKind 优先级。；默认字体按系统语言挑（zh-Hans→PingFang SC、zh-Hant→PingFang TC、ja/ko/其它）。
- **统一渲染**（`Tests/AnnotationPainterTests.swift`，8 项）：预览与导出逐像素一致（方框/箭头/画笔/文本/马赛克）、2x 导出 CTM 位置与线宽、马赛克按块取样。
- **工具栏布局**（`Tests/ToolbarLayoutTests.swift`，63 项）：尺寸/两行布局、选区贴底翻到上方、贴右夹回视图、各工具专属按钮（颜色/字体/类型/滑块）、点击命中、滑块加宽命中区、色盘布局。
- **截图输出**（`Tests/OutputTests.swift`，8 项）：默认文件名（固定时区）、PNG 魔数、原子写文件、写入失败抛 writeFailed、剪贴板 PNG+TIFF。
- **`AnnotationTools`**（`Tests/AnnotationToolsTests.swift`，31 项）：画笔逐段命中（横/竖/单点/空点集/超距）、画笔整体平移与越界夹取、文本 iShot 式逐行（按 \n 拆行/空行、不自动换行、越长越宽、多行宽=最长行、两行更高）、`boundingRect` 左上锚点固定向右下扩（空文本占位框）、新形态 `Annotation` Equatable（文本字体不同、画笔点不同、马赛克大小不同）。
- **录屏能力层**（`Tests/RecordingTests.swift`，78 项）：计时显示 mm:ss（0/小数/超 99 分/负数）、帧率归一化（0/负/120→60）、选区合法性、sourceRect 相对副屏 + 翻 Y、像素尺寸 ×scale 取偶（奇数/最小值 2×2）、帧间隔与时长（0 帧/时间戳倒退）、默认文件名与输出路径（固定时区确定性）、错误中文文案；`ScreenRecorder` 注入 mock 流 + mock 写入器验证生命周期：正常 start→来帧→stop（帧经队列写入、先停流再 finish）、重复 start/stop 与未录制 stop 报错、无效 region 不碰依赖、写入器/流启动失败回滚状态与清半成品、cancel 清理、options 帧率归一化传递、finish 错误上抛。
- **OCR 能力层**（`Tests/OCRTests.swift`，58 项）：归一化框 → 选区视图坐标（左下同原点只缩放平移）、归一化框 → 像素矩形（翻 Y）、阅读顺序（两行两列 / 同行左右 / 换行上下 / 空与单行）、结果拼文本、默认选项、`OCRService` 注入 mock 引擎（成功 / 引擎不可用 / 识别失败透传）、错误描述、进度提示浮窗位置（贴选区上方居中 / 上方放不下翻下方 / 左右夹在屏幕内 / 占满屏尺寸不变）、精度选项存储（默认精确 / 保存快速读回 / 未知值回退精确 / 字符串键互转 / 中文名）。
- **样式持久化**（`Tests/StylePersistenceTests.swift`，180 项）：默认载入=默认值、改颜色/线宽/字体/lastTool 保存后重载一致且其它工具不受影响、快照 JSON 与稳定字符串键、损坏/缺字段/类型错/未知版本回退默认、clearPersistence、缺失工具补默认与越界夹取。
- **交互 reducer**（`Tests/SelectionInteractionTests.swift`，64 项）：按下判定优先级（选中标注手柄 > 标注边缘命中（iShot 式：方框/文本/马赛克=边框带，箭头/画笔=线身）> 无工具时点框内主体 > 激活工具 + 选区内（空白或框内）叠加画新的 > 有标注锁定选区 > 选区手柄/内部 > 重新框选）、边框带/线身/主体命中与手柄命中、工具激活时描边选中切换箭头、框内叠加（马赛克上写文本等）、越界选中下标忽略、双击文本标注的命中（只认文本、重叠取上层、框边容差）、悬停光标语义（可抓位置 → 抓手，框内工具激活时 → 箭头）。
- **OCR 选区裁剪**（`Tests/OCRCropTests.swift`，28 项）：1x / 2x / 非零原点选区 → 图像像素矩形、Y 翻转（视图底边 = 图像最下面几行）、越界夹取、完全在图外 / 宽高不足 1 像素 / 零尺寸 / 空选区 / 视图或图像尺寸为 0 → nil、小数像素取整（1.5x）、`crop` 尺寸与位置（右下角涂绿验证没把 Y 搞反）。
- **长图拼接**（`Tests/StitchTests.swift`，46 项）：合成内容 + 确定性噪声 → 帧间配准算真实位移（发给滚动多少无关）、向下单步/多步累加、向上从顶部拼、水平向右/向左拼、画面没动（unchanged）、滚过头 lowConfidence、帧太小 insufficientOverlap、不相关画面 lowConfidence、尺寸不一致 sizeMismatch、噪声容忍、最大长度上限 limitReached、`PixelBuffer` ⇄ `CGImage` 往返与顶行方向。1440x900 帧拼一次 ≈ 32ms，2880x1800 ≈ 92ms。
- **长截图会话**（`Tests/LongCaptureSessionTests.swift`，35 项）：首帧建画布、同帧忽略、自动识别并锁定方向（向下/向上/向右）、锁定后继续拼、拼不上的失败计数与成功后清零、锁定方向后失败、非法帧 sizeMismatch、最大长度 limitReached。
- **长截图预览布局**（`Tests/LongCapturePreviewLayoutTests.swift`，57 项）：面板优先放选区左侧、左边放不下放右侧、两侧都不行夹回屏幕、垂直夹紧、第二块屏坐标、预览图等比缩放/贴顶/贴底/非法输入、面板内部区域不重叠与按钮顺序（完成→保存→取消）。
- **工具栏布局** 新增长截图按钮断言（在撤销左边、点击命中 → `.longCapture`）。
- 输出 `✅ N 项断言全部通过` 即通过（失败会以非 0 退出码结束，可挂 CI / git hook）。

改动 `SelectionView` 的交互或 `ScreenCapturer` 的坐标换算后，先跑这个脚本再提交。

## 已知限制 / 待办

- 标注没有删除/多选、序号工具；改选区大小/位置或重新框选时旧标注会清空
- OCR（按 `t`）目前只有「识别 → 浮窗复制」这一段：不在遮罩上画识别框（`OCRGeometry.viewRect` 已备好但还没用），识别结果也不进撤销/重做历史；识别中再按 `t` 会被忽略
- 未支持：跨屏选区、自动保存文件、窗口吸附高亮、缩略预览浮窗、光标形状提示、开机自启
- 长截图：需要用户在选区内自己滚动（不做模拟滚动）；抓帧有间隔（约 90ms 一次 + 抓帧耗时），**滚太快可能有一帧拼不上**，预览面板会提示「滚慢一点」——此时未拼上的部分不会入图（回滚重滚可继续，或取消重来）；吸顶栏/悬浮按钮等固定元素、纯色页面会影响配准；长截图模式下没有全局键盘快捷键（焦点还给原 App 了），请用预览面板上的「完成 / 保存… / 取消」按钮；长截图不支持标注，出图是纯长图
- 调试构建（ad-hoc 签名）重新编译后 TCC 可能要求重新授权
