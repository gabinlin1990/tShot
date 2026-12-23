# tShot

轻量原生的 macOS 截图 / 录屏工具。Swift + AppKit + ScreenCaptureKit，零第三方依赖、完全离线、不收集任何数据。

## 安装

需要 macOS 14 及以上。

从 [Releases](https://github.com/gabinlin1990/tShot/releases) 下载最新版本，或看下面的「自行编译」。

首次使用要授权：**系统设置 → 隐私与安全性 → 屏幕录制 → 勾选 tShot**，然后重启一次 app。

## 怎么用

| 快捷键 | 作用 |
|---|---|
| **⌥⌘A** | 截图 |
| **⌥⌘R** | 录屏 |
| **⌥⌘P** | 把最近一张截图贴到屏幕上 |
| **⌥⌘H** | 历史截图 |
| **⌥⌘O** | 文字识别 |

截图流程：按 ⌥⌘A → 拖框选区 → 工具栏标注 → 回车确认。

- 标注工具：`1` 方框、`4` 箭头、`5` 画笔、`6` 马赛克、`7` 文本
- 选区快捷键：`C` 取色、`T` 贴图、`O` 识别文字、`S` 长截图、`U` 保存为文件、`⌘C` 复制、`⌘Z` 或 `⇧⌘Z` 撤销重做
- 忘了键位就在遮罩上按 `?`，`ESC` 取消
- 热键都能在「设置 → 快捷键」里改

完整操作表见 [docs/USAGE.md](docs/USAGE.md)。

## 功能

- **截图**：全局热键、冻结屏遮罩、窗口高亮、跨屏选区、八向拉伸
- **标注**：方框、箭头、画笔、文本、马赛克，可再编辑、撤销重做
- **长截图**、**贴图**（钉在屏幕上）、**历史截图**
- **OCR**：本地 Vision，离线识别文字，顺带识别二维码 / 条码
- **延时截图**（3/5/10 秒倒计时）、**重复上次选区**
- **录屏**：选区录屏，可录系统声音和麦克风，输出 MP4 或 GIF
- 输出行为自定（直接保存、复制到剪贴板、或选保存路径）、格式与质量、中英界面、开机自启

更多细节见 [docs/FEATURES.md](docs/FEATURES.md)。

## 自行编译

```bash
git clone git@github.com:gabinlin1990/tShot.git
cd tShot
open tShot.xcodeproj    # Xcode 里 ⌘R
bash scripts/test.sh    # 或者不打开 Xcode，命令行跑测试
```

## 文档

| 文档 | 内容 |
|---|---|
| [docs/USAGE.md](docs/USAGE.md) | 完整操作表、首次授权 |
| [docs/FEATURES.md](docs/FEATURES.md) | 功能细节与已知限制 |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | 架构与截图流程 |
| [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) | 代码约定、扩展指南、开发与发布 |
| [docs/TESTING.md](docs/TESTING.md) | 测试方式 |
| [docs/SANDBOX.md](docs/SANDBOX.md) | App Sandbox 适配 |
| [docs/RELEASE.md](docs/RELEASE.md) | 打包发布与自动更新 |
| [CHANGELOG.md](CHANGELOG.md) · [CONTRIBUTING.md](CONTRIBUTING.md) · [SECURITY.md](SECURITY.md) | 变更 / 贡献 / 安全 |

## 许可证

[Apache License 2.0](LICENSE) © 2026 linjiabin
