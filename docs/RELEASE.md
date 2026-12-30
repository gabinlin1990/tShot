# 发布与更新

> 返回 [README](../README.md) · 其他文档：[开发指南](DEVELOPMENT.md) · [测试](TESTING.md)
> 发版流程与发版说明规范见项目 skill：[`.opencode/skills/release/SKILL.md`](../.opencode/skills/release/SKILL.md)

## 0) 发版说明（唯一出处）

用户看到的所有更新说明（GitHub Release 正文、App 内更新弹窗、`appcast.json` 的 `notes` / `history`）都来自
`docs/RELEASE_NOTES.md`；技术明细只写 `CHANGELOG.md`，**不进**发版说明。

- 在 `## [Unreleased]` 下按 `### 功能` / `### 修复` / `### 优化` 分类写（没有内容的小节直接省略）
- 只写产品层面、用户能感知的变化，不写类名 / 函数 / 根因 / 测试断言 / 构建号等实现细节
- 每条一句话、尽量 ≤ 40 字

## 1) 一键发版（推荐）

```bash
bash scripts/release.sh --dry-run   # 先预览：版本号、提交标题、发版说明、步骤
bash scripts/release.sh             # 默认 patch 递增；新功能可 --bump minor 或 --version x.y.z
```

脚本按顺序完成：

1. 前置检查（工作区干净、在 `main`、tag 未占用、`CHANGELOG.md` / `docs/RELEASE_NOTES.md` 均有 `[Unreleased]`；配置了 Gitee 时还检查令牌 / Gitee 仓库 / tag 与 Release 未占用）
2. 校验发版说明结构（只允许 `功能 / 修复 / 优化`，且每类有内容）
3. 跑 `scripts/test.sh --check-docs`（跑全部断言，并校验 `docs/TESTING.md` 的测试组 / 断言计数与实际一致；不一致直接中止发版）
4. 更新版本号（`MARKETING_VERSION`）与构建号（`CURRENT_PROJECT_VERSION` +1）
5. 把 `CHANGELOG.md` 与 `docs/RELEASE_NOTES.md` 的 `[Unreleased]` 归档为 `## [x.y.z] - 日期`（顶部保留新的空 `[Unreleased]` 供下次填写）
6. 调 `scripts/make-release.sh --notes-file ...` 打包 Release zip 并生成 `appcast.json`
7. 提交 `release: vX.Y.Z（简述）`、打 tag `vX.Y.Z`、`git push`、`gh release create` 上传 zip 与 `appcast.json`
8. 若配置了 `GITEE_REPO`：同步 `git push` 分支与 tag 到 Gitee，并创建同 tag / 标题 / 发版说明的 Gitee Release、上传同样的资产

常用选项：`--skip-test`、`--skip-publish`（只本地打包 / 提交 / 打 tag）、`--title`、`--config`、`--yes`。

### 通用脚本 + 项目配置

- `scripts/release.sh` 是**通用发版流程**（版本号递增、说明校验、归档、提交、tag、推送、GitHub Release），不绑死本项目。
- 项目差异都在 `scripts/release.conf`：项目名 / 仓库 / 分支 / 版本文件与字段 / CHANGELOG 与发版说明路径 / 校验与打包命令 / 发布资产。
- 换项目（或仓库结构变化）只改配置；`--config <file>` 可切换另一份配置。

### Gitee 镜像发布（可选）

配置里 `GITEE_REPO` 非空时，`release.sh` 会同步镜像到 Gitee（本项目为 `gabinlin/tShop`）：

- `git push git@gitee.com:<GITEE_REPO>.git <branch>` + tag
- 调 Gitee OpenAPI v5 创建该 tag 的 Release（标题 / 发版说明与 GitHub Release 相同），并上传 `RELEASE_ASSETS` 里的 zip 与 `appcast.json`
- 配置项：`GITEE_REPO` / `GITEE_PUSH_URL`（默认 `git@gitee.com:<GITEE_REPO>.git`）/ `GITEE_API_BASE`（默认 `https://gitee.com/api/v5`）

首次使用需要准备 Gitee 私人令牌（勾选 `projects` 读写仓库权限），保存到下面任一处（**不要提交进仓库**）：

```bash
# 方式一：写文件（推荐，发版脚本自动读取）
mkdir -p ~/.config/tshot
printf '%s' '<你的 Gitee 私人令牌>' > ~/.config/tshot/gitee-token
chmod 600 ~/.config/tshot/gitee-token

# 方式二：环境变量（也可用 GITEE_TOKEN_FILE 指定别的令牌文件）
export GITEE_TOKEN='<你的 Gitee 私人令牌>'
```

同时本机需要能通过 SSH 推 `git@gitee.com:<GITEE_REPO>.git`（`git ls-remote` 可通）。脚本给 Gitee 镜像单独用 `GITEE_SSH_COMMAND`（默认 `ssh`），不会被仓库本地为 GitHub 配置的 `core.sshCommand` 影响；需要指定 key 时设 `GITEE_SSH_COMMAND='ssh -i ~/.ssh/xxx'`。

令牌处理：`release.sh` 不把令牌放进 `curl` 命令行参数（避免 `ps` 可见），而是写入 `umask 077` 创建的 0600 临时文件，由 `curl --data-urlencode "access_token@<文件>"` / `-F "access_token=<<文件>"` 从文件读取，`EXIT` trap 兜底删除（请求失败路径也立即清理）；令牌文件权限过宽（group / other 有权限位）时脚本会警告并提示 `chmod 600`，不自动改用户文件权限。

说明：Gitee 是**代码 + Release 资产镜像**，同时也是 App 内的第二个更新源：`appcast.json` 的 `zipURL` 仍指 GitHub 主源，`zipMirrors` 指向 Gitee 同版本 zip；Gitee latest Release API 公开仓库免令牌可读。Gitee 发布失败时脚本会报错退出，GitHub Release 不受影响，可照提示手动补传。

### appcast 签名私钥（防中间人）

更新器对每个更新源的 `appcast.json` 做 Ed25519 验签，公钥固定在 App 里（`UpdateConfig.publicKeyBase64`，`tShot/Domain/UpdateConfig.swift`；验签在 AppUpdater 包的 `AppcastVerifier`）：只改 `zipURL` / `sha256` 而不动签名、或替换成伪造 appcast，都会验签失败并被拒绝。仅靠 HTTPS + appcast 里的 sha256 不够——中间人若能替换 appcast 就能同时改包地址和校验和。

- 私钥默认 `~/.config/tshot/appcast-signing-key`（`TSHOT_APPCAST_SIGNING_KEY` 可覆盖），不进仓库
- 首次生成一次（Xcode 自带 swift / CryptoKit，无第三方依赖）：

```bash
swift scripts/appcast-sign.swift generate-key "$HOME/.config/tshot/appcast-signing-key"
# stdout 打印公钥（base64），填进 tShot/Domain/UpdateConfig.swift 的 publicKeyBase64
```

- **私钥务必备份**；换了私钥必须同步更新内置公钥，已安装的旧版客户端只认旧公钥（要先把新公钥随一次正常更新送出去）
- `scripts/make-release.sh` 找不到私钥会直接失败，不会产出未签名的 `appcast.json`

### 本项目打包脚本

`scripts/make-release.sh` 负责 tShot 特有的构建与 appcast：

```bash
bash scripts/make-release.sh --notes-file <当前版本说明.md>
# 兼容旧用法：bash scripts/make-release.sh "这一版的更新说明"
```

输出：
- `build/release/tShot-<版本>.zip`（Release 通用二进制 arm64 + x86_64；Apple Development 签名保留 TCC 授权；已关闭基础 entitlements 注入去掉 `get-task-allow` 并启用 Hardened Runtime，打包脚本断言签名 flags 带 runtime 且无 `get-task-allow`；设 `TSHOT_ADHOC=1` 退回 ad-hoc）
- `build/release/appcast.json`（`version` / `minOS` / `zipURL` / `zipMirrors` / `sha256` / `notes` / `history` / `signature`；`zipMirrors` 在配置了 `GITEE_REPO` 时写入 Gitee 同版本 zip 地址，`history` 从 `docs/RELEASE_NOTES.md` 已归档版本生成，`signature` 由私钥签名）

## 2) 手动发版（备用 / 网页上传）

```bash
git tag v1.0.1 && git push origin v1.0.1
gh release create v1.0.1 build/release/tShot-1.0.1.zip build/release/appcast.json \
  --title "v1.0.1" --notes-file <发版说明文件>
```

或在网页 Releases → Draft a new release → 选 tag → 上传 `tShot-<版本>.zip` 与 `appcast.json` → Publish。
**注意** `appcast.json` 必须在 Release 资产里（更新器地址是 `releases/latest/download/appcast.json`，`raw.githubusercontent.com` 在国内不可靠）。
手动流程需自己保证版本号、`CHANGELOG.md`、`docs/RELEASE_NOTES.md` 已一致归档；优先用 `scripts/release.sh`。

> 没在 `tShot.entitlements` 之外的构建：`make-release.sh` 用 ad-hoc 时 `CODE_SIGN_IDENTITY="-"`，不要改成 `CODE_SIGNING_ALLOWED=NO`，否则沙盒 entitlements 不入包。

## 3) 自建更新器（AppUpdater 包，GitHub / Gitee 多源）

更新逻辑（appcast 解析与 Ed25519 验签、多源竞速、多镜像下载 + SHA-256、zip 清单检查、ditto 解压与代码签名校验、原位替换安装 / 备份 / 回滚、提醒偏好、全部面板 / 弹窗 / 设置区组件）已抽成独立 SwiftPM 包 **AppUpdater**（`https://github.com/gabinlin1990/AppUpdater`，Apache-2.0，零第三方依赖，当前 `0.1.0`）；tShot 的 Xcode 工程按 GitHub URL 依赖它（`up-to-next-major-version: 0.1.0`，`tShot.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` 锁定修订）。tShot 侧只剩：

- `tShot/Domain/UpdateConfig.swift`：宿主配置（appName / bundle id / 签名域标签 `tShot-appcast-v1` / 公钥 / Team `47P7D42GZW` / 更新源地址 / UserDefaults 键 `tShot.update.*` / 1.5 秒延迟 / DEBUG 覆盖键）
- `tShot/Domain/UpdateTexts.swift` + `tShot/App/UpdateSupport.swift`：62 条文案的（中文, English）模板按当前语言经 `L10n` 解析填进包的 `UpdaterStrings`（繁體 / 日 / 韓 / 法 / 德 / 西 / 葡 / 意 / 俄 走 `L10nCatalog`，9 语言不丢）；构造 `AppUpdaterConfiguration` 并持有 `UpdaterController`（语言切换后下次取用时按新语言重建）
- 单测：`Tests/Domain/UpdateSupportTests.swift`（配置 / 与发版脚本一致 / 9 语言文案覆盖）；包自身的 69 个 XCTest 在 AppUpdater 仓库（`swift test`）

- 更新源（唯一出处 `UpdateConfig`，每次检查并发拉两源）：
  - GitHub：`https://github.com/gabinlin1990/tShot/releases/latest/download/appcast.json`
  - Gitee：`https://gitee.com/api/v5/repos/gabinlin/tShop/releases/latest`（公开仓库免令牌，实测 HTTP 200）→ 从 `assets` 找 `appcast.json` 的 `browser_download_url`
  - 每个 appcast 先用内置 Ed25519 公钥验签；**首源即出**（`UpdateSourceRace`）：并发查两源，第一个验签通过的 feed 立即弹窗，不等慢源；其余源继续后台查，迟到结果再判——更高版本补提示、同版本合并下载镜像、同版本 `sha256` / `minOS` 不一致只记日志（已采用的那份验签通过，仍可用）；全部失败才算检查失败（错误优先 `signatureInvalid`）
  - 下载：并发尝试 `zipURL` + `zipMirrors`（GitHub / Gitee 同版本 zip），失败的候选自动剔除并切到其它源，第一个 SHA-256 校验通过的胜出；进度面板显示阶段 / 进度条 / 已下载字节 / 取消，左下角提示「下载源：GitHub / Gitee」（切源时同步刷新），日志（`Update` category）记录当前下载源、候选失败来源与校验通过来自哪个源；全部失败时提示已尝试的下载源
  - 发布页跟随先到的成功源；调试覆盖 `TSHOTReleasesPageURL` 可固定（仅 Debug 构建读取，Release 编译剔除）
- 启动后延迟 1.5 秒自动检查（24 小时内只查一次、失败静默）；状态栏菜单「检查更新…」强制检查，检查期间居中显示「正在检查更新…」轻提示（延迟 0.15 秒再出，结果 / 报错即收起）
- 发现新版：弹窗显示更新说明 →「下载并安装」→ 下载 zip → SHA-256 校验 → `ditto` 解压 → bundle id 校验 →
  **自动安装**（`UpdateInstaller` 把新 App 换到当前 App 位置、旧 App 备份进临时目录）→ 重启新版本
  - 沙盒下写不了 App 所在目录：**第一次**更新会弹一次 `NSOpenPanel` 请用户选一下 App 所在文件夹（通常是「应用程序」），
    授权存成 security-scoped bookmark（`tShot.update.installFolderBookmark`），之后更新直接一键装完重启，不再问
  - 用户取消授权 / 目录不可写 / 替换失败 → 退回手动流程：Finder 里显示新 App，用户拖进「应用程序」覆盖
  - 旧 App 备份（`tShot-update-backup-*`）下次启动时清理（早于 60 秒的）；解压临时目录 `tShot-update-<uuid>` 装完即删
  - **quarantine**：沙盒里 URLSession 下载的 zip 会被系统打上 `com.apple.quarantine`，解压后 `.app` 也带着 → 启动会被 Gatekeeper 拦成「打不开」。解压校验完立刻用 `UpdateInstaller.stripQuarantine(from:)` 递归清掉（包内容已由 appcast.json 的 SHA-256 校验）
  - **App Translocation**：从下载目录 / 磁盘映像直接双击 tShot 时，系统会把它挂到只读的 `/private/var/folders/.../AppTranslocation/<uuid>/d/tShot.app`，原位替换不了。`UpdateInstaller.installTarget(runningApp:applicationsFolder:)` 识别到移植副本（路径带 `/AppTranslocation/`）时改为替换「应用程序」里的同名 App（存在且 bundle id 一致）；找不到就退回手动安装并提示把 tShot 拖进「应用程序」
- 任何失败都提供「打开发布页」降级入口；沙盒下需要 `com.apple.security.network.client`（已加在 `tShot.entitlements`，只用于更新检查 / 下载）
- 发版脚本 / 测试注意：`scripts/test.sh` 的 typecheck 需要 AppUpdater 包模块，首次或依赖变化时会调用 `xcodebuild -resolvePackageDependencies`（联网拉包，之后缓存到 `build/.build-tests/spm`）；`make-release.sh` / `release.sh` 的 `xcodebuild` 构建同样会解析这个 Swift Package 依赖（离线机器需先联网解析一次，`Package.resolved` 已入库锁定 0.1.0）
- 相关代码：`tShot/Domain/UpdateConfig.swift`、`tShot/Domain/UpdateTexts.swift`、`tShot/App/UpdateSupport.swift`；单测 `Tests/Domain/UpdateSupportTests.swift`（包内单测见 AppUpdater 仓库）

### 本地调试更新器

1. 在 `build/release/` 里放一个假的新版本 `appcast.json`（version 大于当前版本，`zipURL` 指向本地 HTTP 服务上的 zip，`sha256` 用 `shasum -a 256` 算），
2. `cd build/release && python3 -m http.server 8000`，
3. 启动 Debug 版时用覆盖参数指向本地源（不用改代码）：
   `tShot.app/Contents/MacOS/tShot -TSHOTAppcastURL http://127.0.0.1:8000/appcast.json`
   （覆盖模式下只查这一个源、不查 Gitee、不要求签名，便于本地造 feed；`TSHOTAppcastURL` / `TSHOTReleasesPageURL` 仅 Debug 构建读取、Release 编译剔除，Debug 下也只接受回环地址 `127.0.0.1` / `localhost` / `::1`；生产环境不传就走 GitHub + Gitee 双源）

## 4) 用户安装

发布包使用 Apple Development 证书签名（已启用 Hardened Runtime、无 `get-task-allow`；仍未公证），同一签名身份下的更新会保留「屏幕录制」等 TCC 授权。
用户从 Releases 下载 zip 解压后，把 `tShot.app` 拖进「应用程序」；首次打开如果被 Gatekeeper 拦下，
在 Finder 里「右键 → 打开」或在系统设置 → 隐私与安全性里点「仍要打开」确认一次即可。
