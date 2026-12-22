# 发布与更新

> 返回 [README](../README.md) · 其他文档：[开发指南](DEVELOPMENT.md) · [测试](TESTING.md)

## 1) 打 Release 包

```bash
# 先改版本号：tShot.xcodeproj/project.xcproj 里的 MARKETING_VERSION（如 1.0.0 → 1.0.1）
bash scripts/make-release.sh "这一版的更新说明"
```

脚本会输出：
- `build/release/tShot-<版本>.zip`（Release 通用二进制 arm64 + x86_64；没配证书时用 ad-hoc 签名，沙盒 entitlements 已签进去）
- `build/release/appcast.json`（`version` / `minOS` / `zipURL` / `sha256` / `notes`，自建更新器读取）
- 下一步的 `gh release create` 命令提示

> 没在 `tShot.entitlements` 之外的构建：`make-release.sh` 用 `CODE_SIGN_IDENTITY="-"`（ad-hoc），不要改成 `CODE_SIGNING_ALLOWED=NO`，否则沙盒 entitlements 不入包。

## 2) 上传 GitHub Releases

```bash
git tag v1.0.1 && git push origin v1.0.1
gh release create v1.0.1 build/release/tShot-1.0.1.zip build/release/appcast.json \
  --title "v1.0.1" --notes "这一版的更新说明"
```

或在网页 Releases → Draft a new release → 选 tag → 上传 `tShot-<版本>.zip` 与 `appcast.json` → Publish。
**注意** `appcast.json` 必须在 Release 资产里（更新器地址是 `releases/latest/download/appcast.json`，`raw.githubusercontent.com` 在国内不可靠）。

## 3) 自建更新器（App 内）

- 更新源：`https://github.com/gabinlin1990/tShot/releases/latest/download/appcast.json`（`UpdateController.appcastURL`）
- 启动后延迟 5 秒自动检查（24 小时内只查一次、失败静默）；状态栏菜单「检查更新…」强制检查
- 发现新版：弹窗显示更新说明 →「下载并安装」→ 下载 zip → SHA-256 校验 → `ditto` 解压 → bundle id 校验 →
  **自动安装**（`UpdateInstall` 把新 App 换到当前 App 位置、旧 App 备份进临时目录）→ 重启新版本
  - 沙盒下写不了 App 所在目录：**第一次**更新会弹一次 `NSOpenPanel` 请用户选一下 App 所在文件夹（通常是「应用程序」），
    授权存成 security-scoped bookmark（`tShot.update.installFolderBookmark`），之后更新直接一键装完重启，不再问
  - 用户取消授权 / 目录不可写 / 替换失败 → 退回手动流程：Finder 里显示新 App，用户拖进「应用程序」覆盖
  - 旧 App 备份（`tShot-update-backup-*`）下次启动时清理（早于 60 秒的）；解压临时目录 `tShot-update-<uuid>` 装完即删
  - **quarantine**：沙盒里 URLSession 下载的 zip 会被系统打上 `com.apple.quarantine`，解压后 `.app` 也带着 → 启动会被 Gatekeeper 拦成「打不开」。解压校验完立刻用 `UpdateInstall.stripQuarantine(from:)` 递归清掉（包内容已由 appcast.json 的 SHA-256 校验）
  - **App Translocation**：从下载目录 / 磁盘映像直接双击 tShot 时，系统会把它挂到只读的 `/private/var/folders/.../AppTranslocation/<uuid>/d/tShot.app`，原位替换不了。`UpdateInstall.installTarget(runningApp:applicationsFolder:)` 识别到移植副本（路径带 `/AppTranslocation/`）时改为替换「应用程序」里的同名 App（存在且 bundle id 一致）；找不到就退回手动安装并提示把 tShot 拖进「应用程序」
  - 相关代码：`tShot/Domain/UpdateInstall.swift`、单测 `Tests/Domain/UpdateTests.swift`（假 App bundle 实测替换 / 暂存清理 / 备份清理 / quarantine 清理）
- 任何失败都提供「打开发布页」降级入口；沙盒下需要 `com.apple.security.network.client`（已加在 `tShot.entitlements`，只用于更新检查 / 下载）
- 相关代码：`tShot/Domain/SemVer.swift`、`tShot/Domain/UpdateFeed.swift`、`tShot/Flows/UpdateController.swift`；单测 `Tests/Domain/UpdateTests.swift`

### 本地调试更新器

1. 在 `build/release/` 里放一个假的新版本 `appcast.json`（version 大于当前版本，`zipURL` 指向本地 HTTP 服务上的 zip，`sha256` 用 `shasum -a 256` 算），
2. `cd build/release && python3 -m http.server 8000`，
3. 启动 Debug 版时用覆盖参数指向本地源（不用改代码）：
   `tShot.app/Contents/MacOS/tShot -TSHOTAppcastURL http://127.0.0.1:8000/appcast.json`
   （`TSHOTReleasesPageURL` 可覆盖「打开发布页」的地址；生产环境不传就走 GitHub Releases）

## 4) 用户安装（未签名直装包）

当前没有付费开发者账号，zip 是 ad-hoc 签名：用户解压后首次打开可能被 Gatekeeper 拦，
需要「右键 → 打开」或在 系统设置 → 隐私与安全性 里点「仍要打开」。README / Release Notes 里注明即可。
之后如果买了 Apple Developer Program：用 Developer ID 签名 + 公证（notarize + staple），
或直接改走 App Store（详见 [DEVELOPMENT.md](DEVELOPMENT.md) 待办）。
