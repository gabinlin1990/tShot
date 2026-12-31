<p align="center">
  <img src="docs/images/app-icon-128.png" width="96" height="96" alt="tShot icon">
</p>

# tShot

<sub>[简体中文](README.md) | [English](README.en.md)</sub>

[![CI](https://github.com/gabinlin1990/tShot/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/gabinlin1990/tShot/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![Latest release](https://img.shields.io/github/v/release/gabinlin1990/tShot?label=release)](https://github.com/gabinlin1990/tShot/releases)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-lightgrey.svg)

轻量原生的 macOS 截图 / 录屏工具。Swift + AppKit + ScreenCaptureKit，零第三方依赖。
核心功能全部在本机完成，**不上传截图 / 录屏 / 文本，不收集遥测，不需要账号**；只有「检查 / 下载更新」由 App 主动联网（详见下方[联网与隐私](#联网与隐私)）。

![tShot 界面示意（非实机截图）](docs/images/overview.svg)

## 安装与首次打开

需要 macOS 14 及以上。

### 一行命令安装（推荐，direct 版）

```bash
curl -fsSL https://github.com/gabinlin1990/tShot/releases/latest/download/install.sh | bash
```

脚本从 GitHub Releases 下载最新 direct 版 `tShot-<版本>.zip`（GitHub 不通会自动改走 Gitee 镜像），用脚本内嵌的 SHA-256 核对 zip，解压后放进「应用程序」（`/Applications` 不可写时改装 `~/Applications`），清掉隔离属性并打开 tShot——**不需要再手动「右键 → 打开」**。想先看脚本内容再跑：

```bash
curl -fsSL https://github.com/gabinlin1990/tShot/releases/latest/download/install.sh -o install.sh
less install.sh && bash install.sh
```

它只装 **direct** 版（不带沙盒、保留应用内更新）；之后的新版本在 tShot 里点「检查更新…」原地覆盖安装即可，不用再跑脚本。常用参数：`--dry-run`（只下载校验、不改安装目录）、`--install-dir <目录>`、`--local-zip <已下载的 zip>`、`--version`。脚本模板在 [scripts/install.sh](scripts/install.sh)。

### 手动下载（zip）

也可以从 [GitHub Releases](https://github.com/gabinlin1990/tShot/releases) 或 [Gitee Releases](https://gitee.com/gabinlin/tShop/releases) 下载最新版本 `tShot-<版本>.zip`（两边发布相同资产，应用内检查更新也会自动选可用源；Release 资产里也有同一个 `install.sh`，可下载后本地 `bash install.sh`），或看下面的「自行编译」。

> **两个变体**：仓库同一套代码 / 同一个 bundle id（`io.github.gabinlin1990.tshot`）出两个变体——**direct**（上表 GitHub / Gitee 发布的就是它：非沙盒直发，保留应用内检查更新）和 **store**（为 App Store 准备的沙盒版：不带更新器、无网络权限，目前尚未上架）。两者不要装在同一台机器上。打包方式见 [docs/RELEASE.md](docs/RELEASE.md)，差异细节见 [docs/SANDBOX.md](docs/SANDBOX.md)。

手动安装（下载 zip 后）的首次打开步骤：

1. 解压 zip，把 `tShot.app` 拖进「应用程序」文件夹。
2. 在「应用程序」里双击 `tShot.app`。若系统提示「无法验证开发者」或打不开，在 `tShot.app` 上**右键 → 打开**并确认「打开」；或到 **系统设置 → 隐私与安全性** 点「仍要打开」。
3. 打开后不会出现 Dock 图标，而是弹出首次引导窗（列出 10 个快捷键，并写明菜单栏图标可显示 / 设置在哪 / 权限怎么给：可直接勾选「在状态栏显示 tShot 图标」、点「打开设置…」或「打开系统设置」；之后可从菜单「显示引导」再次打开）。主状态栏图标默认隐藏，也可在 **设置（⌘,）→ 通用 → 状态栏** 打开。
4. 按 **⌃A** 发起第一次截图，按提示点「打开系统设置」；在 **系统设置 → 隐私与安全性 → 屏幕录制** 勾选 **tShot**（列表里没有就点 `+` 从「应用程序」添加），然后**退出并重新打开 tShot**。
5. 其他权限按需申请：录旁白时申请**麦克风**；录屏画中画时申请**摄像头**；开录屏按键显示 / 点击光圈时可能需要**输入监控**。完整权限速查见 [docs/USAGE.md](docs/USAGE.md#权限速查)。

## 联网与隐私

### 不上传任何用户数据

- **完全本机完成**：截图、标注、OCR（文字 / 二维码）、取色、贴图、历史暂存、长截图、录屏都在本机处理
- **不做服务端上传**：没有账号、遥测统计、广告、崩溃上报或第三方 SDK；不会把截图、录屏、OCR 文本或任何使用数据发到任何服务器
- **本地存储**：配置在 `UserDefaults`，截图暂存在 `Application Support/tShot/shelf`，只保存在本机

### App 自己需要联网的功能（只读取公开信息，不上传）

| 功能 | 触发方式 | 联网做什么 |
|---|---|---|
| 检查更新 | 启动后延迟自动检查（24 小时最多一次）或菜单「检查更新…」 | HTTPS 读取 GitHub / Gitee 的公开 Release 信息（`appcast.json`，含版本号、校验和与更新说明） |
| 下载更新 | 用户在更新弹窗点「下载并安装」后 | 从 GitHub 或 Gitee 下载同版本安装包 zip，再本地做 SHA-256 与签名校验；**不点下载不会下载安装包** |

这两个功能断网或访问不通时不影响其他功能（自动检查失败会静默跳过）。
「更新信息」使用内置公钥做 Ed25519 验签，防中间人替换更新源或篡改安装包。

**store 变体（App Store 版）没有任何联网功能**：打包时更新器整体不参与编译，entitlements 也不带 `network.client`，上面的检查 / 下载更新入口在 store 版里不存在；direct 变体才保留这些功能。

### 需要下载资源、但不是 tShot 上传的功能

- **OCR 结果翻译**（macOS 15+）：翻译走 macOS 系统的设备端翻译模型；若对应语言包尚未安装，系统会弹窗并由 macOS 自行下载语言资源（这一次需要联网，由系统负责）。tShot 不接任何上传接口，也不会把待翻译文本发到自己的服务。
- 除上述内容外，tShot 不发起其它网络请求。

## 怎么用

| 快捷键 | 作用 |
|---|---|
| **⌃A** | 截图（选区遮罩） |
| **⌃F** | 全屏截图（不进遮罩） |
| **⌃N** | 窗口截图（鼠标下最前面的窗口） |
| **⌃W** | 选区录屏 |
| **⌃V** | 全屏录屏（不进遮罩，直接录鼠标所在屏） |
| **⌃Y** | 窗口录屏（不进遮罩，直接录鼠标下最前面的窗口） |
| **⌃L** | 全局取色 |
| **⌃O** | 文字 / 二维码识别（框选即识别） |
| **⌃P** | 把最近一张截图贴到屏幕上 |
| **⌃H** | 历史截图 |

> 上面是默认方案「轻快两键」= **⌃ + 字母**（截图 / 录屏 / OCR 对齐 iShot 的默认键位）。设置 → 快捷键 顶部可在「轻快两键」/「稳妥三键」（原来的 ⌥⌘ 一套，更不易和其它 App 撞键）之间一键切换，也能把当前整套键位「存为我的方案…」。

截图流程：按 ⌃A → 拖框选区（或单击高亮的窗口）→ 工具栏标注 → 回车确认（默认复制到剪贴板，可在设置改为直接保存到目录 / 自行选择保存路径… / 贴到屏幕上）。

想一次截多个窗口：按 ⌃A 进遮罩后**按住 Shift**，依次点要截的窗口（蓝框选中；点桌面空白处可把壁纸当底板），**松开 Shift** 定稿后再标注 / 回车确认——只保留选中窗口、原位原层级，被挡住的窗口也能截全。

双屏用户：**设置 → 截图 →「跨屏截图」**（默认关）。关闭时拖框松手时按住 **⌘** 可保留另一块屏，开启后松手自动保留；然后到另一块屏再拖一个选区，回车确认——默认按屏幕位置拼成一张图，也可设为「分别当两次截图」。

- 标注工具：`1` 方框、`2` 椭圆、`3` 直线、`4` 箭头、`5` 画笔、`6` 马赛克 / 隐私打码、`7` 文本、`8` 序号、`9` 高亮笔、`E` 橡皮擦
- 选区快捷键：`↩` 确认、`U` 保存为文件、`C` 取色、`O` 识别文字、`S` 长截图、`T` 贴图、`R` / `H` / `V` 旋转 / 水平翻转 / 垂直翻转、`⌘]` / `⌘[` 图层上移 / 下移、`⌘C` 强制复制、`⌘Z` / `⇧⌘Z` 撤销 / 重做、`?` 快捷键速查、`ESC` 取消
- 忘了键位就在遮罩上按 `?`；10 个全局热键和选区工具键都能在「设置」里改（全局热键还支持整套方案切换 / 另存 / 冲突体检）
- 长截图支持**上下左右四向滚动**：进入长截图模式后自己在选区内向任意方向滚，左侧面板实时预览并自动拼接；向上滚动时吸顶栏仍在长图最顶、新内容插在其下方；横向滚动时帧转置复用纵向管线（原画面顶/底固定栏不拼入，左右侧栏按条带处理，导出转回原方向）；反向滚回已拼过的内容会忽略不重复拼
- 录屏流程：按 ⌃W → 框选区域 → 控制条现选帧率（10–60 fps）/ 清晰度（原画 / 1080p / 720p）/ 倒计时 / 光标 / 系统声音 / 麦克风 / 实时标注 / 按键显示 / 摄像头画中画（本机没检测到摄像头时「镜头」开关置灰并提示，每次进入录屏选区重新检测）→ 回车或点「开始录制」；录制中可在状态栏暂停或停止，保存前支持多段裁剪 / 剪掉中段 / 拼接；全屏 / 窗口录屏用 ⌃V / ⌃Y 直达（沿用上次控制条选项，开了倒计时先倒数）。GIF / HEIC 动图不含声音

完整操作表见 [docs/USAGE.md](docs/USAGE.md)。

## 功能

- **截图**：原始分辨率冻结屏遮罩、窗口高亮 / 单击选窗、**多窗口截图（按住 Shift 点选多个窗口 / 桌面底板）**、吸附与八向拉伸、跨屏选区、选区数值微调、全屏 / 窗口截图直达、延时截图（3 / 5 / 10 秒）、重复上次选区、整图旋转 / 翻转、截图含鼠标指针开关、文件名模板
- **水印**（按图独立保存，带水印库）：文字（支持 `{date}` / `{time}` 占位符、字体、字号、颜色、描边、透明度、角度）或图片（选图后按内容哈希存进 app 自己的资产库，重复导入自动去重），平铺（水平 / 垂直间距、交错）或单条（九宫格锚点 + 偏移）；永远画在所有标注之上，预览与导出（复制 / 保存 / 贴图 / 历史缩略图）一致；水印库支持存 / 选 / 删，新图默认无水印
- **标注**：方框、椭圆、直线、箭头、画笔、高亮笔、文本、序号、隐私打码（马赛克 / 高斯模糊 / 纯色色块）、橡皮擦；支持多选 / 批量移动删除复制、图层上移下移（⌘] / ⌘[）、标注不透明度、文本背景 / 边框 / 阴影、箭头 / 直线实线·虚线·点线与双向箭头；自定义 HSV 色盘与预设色、线宽 / 字号 / 字体、选中后移动 / 拉伸 / 旋转箭头 / 双击再编辑、撤销重做
- **长截图**（手动滚动、支持上下左右四向；可识别固定底栏 / 吸顶栏 / 侧栏）、**贴图**（钉在屏幕上：缩放、不透明度、鼠标穿透；⌃P 贴最近一张）、**历史截图**（缩略图网格，空格用系统 Quick Look 预览；支持重新编辑标注 / 裁剪、直接 OCR，截后通知可一键「编辑」）
- **OCR**：本地 Vision，离线识别文字，支持 20 种主流识别语言（默认全选，可在设置「OCR」里按需勾选），顺带识别二维码 / 条码，可切换精确 / 快速档；结果浮窗支持系统离线翻译（macOS 15+，方向可选，译文在旁边的浮窗里显示，主面板始终只显示原文）
- **取色**：全局取色（⌃L）与遮罩内取色（`C`）；色值格式 HEX / RGB / HSL，最近取色色块行点选即复制
- **录屏**：选区录屏 + 全屏 / 窗口录屏直达（⌃V / ⌃Y）；输出 MP4（H.264 / HEVC）或 GIF / HEIC 动图（后两者无声音）；可同时录系统声音与麦克风（可选麦克风设备、音量表，自动混成一条音轨）；支持实时标注、按键显示、摄像头画中画；帧率 / 清晰度 / 倒计时 / 光标开关、暂停 / 继续、录后预览、多段裁剪 / 剪掉中段 / 拼接
- **自动化与集成**：快捷指令 App Intents（截图 / 文字识别 / 取色 / 贴图 / 历史等动作）与 `tshot://` URL Scheme；10 个全局热键均可修改（内置「轻快两键 / 稳妥三键」两套方案 + 自存方案）
- **输出与界面**：确认动作可设（复制到剪贴板 / 直接保存到目录 / 自行选择保存路径… / 贴图）；图片格式 PNG / JPEG / HEIC / TIFF + 质量；界面 11 种语言（简体中文 / 繁體中文 / English / 日本語 / 한국어 / Français / Deutsch / Español / Português / Italiano / Русский）、开机自启、状态栏图标可隐藏、尊重「减弱动态效果」/ 增强对比度 / 降低透明度、VoiceOver 与键盘焦点支持

更多细节与已知限制见 [docs/FEATURES.md](docs/FEATURES.md)。

## 自行编译

```bash
git clone git@github.com:gabinlin1990/tShot.git
cd tShot
open tShot.xcodeproj    # Xcode 里 ⌘R
bash scripts/test.sh    # 或者不打开 Xcode，命令行跑测试
```

自行编译需要 **Xcode 27 及以上**（工程使用 Xcode 新格式 `project.xcproj`，旧版 Xcode 打不开），详见 [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)。

## 文档

| 文档 | 内容 |
|---|---|
| [docs/USAGE.md](docs/USAGE.md) | 完整操作表、首次授权 |
| [docs/FEATURES.md](docs/FEATURES.md) | 功能细节与已知限制 |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | 架构与截图流程 |
| [docs/MEMORY.md](docs/MEMORY.md) | 内存地板线、测量口径、可释放性编码规范 |
| [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) | 代码约定、扩展指南、开发与发布 |
| [docs/TESTING.md](docs/TESTING.md) | 测试方式 |
| [docs/SANDBOX.md](docs/SANDBOX.md) | 双变体（direct / store）与 App Sandbox |
| [docs/RELEASE.md](docs/RELEASE.md) | 打包发布与自动更新 |
| [CHANGELOG.md](CHANGELOG.md) · [CONTRIBUTING.md](CONTRIBUTING.md) · [SECURITY.md](SECURITY.md) | 变更 / 贡献 / 安全 |
| [Issues](https://github.com/gabinlin1990/tShot/issues/new/choose) | 反馈问题 / 功能建议（有模板） |

> 问题反馈统一走 [GitHub Issues](https://github.com/gabinlin1990/tShot/issues)；[Gitee 仓库](https://gitee.com/gabinlin/tShop) 只做镜像（代码、tag 与 Release 同步），Gitee 上的 issue / PR 不保证被看到。

## 许可证

[Apache License 2.0](LICENSE) © 2026 linjiabin
