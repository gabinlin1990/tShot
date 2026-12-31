---
name: release
description: tShot 发版 / 发布新版本流程。用户说发版、发布、release、打 tag、上 GitHub Releases / Gitee Releases、写更新说明时使用。发版说明必须从产品层面写（功能 / 修复 / 优化），不写技术细节；用 scripts/release.sh 一条命令完成校验、打包、提交、推送与 GitHub Release（+ 可选 Gitee 镜像 Release）。
---

# tShot 发版（release）

## 唯一出处（别造第二份）

| 内容 | 出处 |
|---|---|
| 用户可见发版说明 | `docs/RELEASE_NOTES.md`（按 `功能 / 修复 / 优化` 分类，`[Unreleased]` 为待发布版本） |
| 开发者技术明细 | `CHANGELOG.md`（类名、根因、单测、路径等都只写这里） |
| 版本号 / 分支 / 打包与发布命令 | `scripts/release.conf` |
| 发版流程脚本 | `scripts/release.sh`（通用流程） + `scripts/make-release.sh`（本项目打包 / appcast） |
| Gitee 镜像配置 | `scripts/release.conf`（`GITEE_REPO` 留空则只发 GitHub；令牌放 `GITEE_TOKEN` 或 `~/.config/tshot/gitee-token`） |
| appcast 签名私钥 | `~/.config/tshot/appcast-signing-key`（`TSHOT_APPCAST_SIGNING_KEY` 可覆盖；公钥固定在 `UpdateSignature.pinnedPublicKeyBase64`，私钥务必备份、不进仓库） |

GitHub Release / Gitee Release 正文、App 内更新弹窗、appcast `history` 都来自 `docs/RELEASE_NOTES.md`，不要从 `CHANGELOG.md` 复制技术条目。

## 发版说明写法（硬性）

- **只写产品层面**：用户能感知到什么变化、解决了什么麻烦、哪里更顺手。
- **禁止技术细节**：不写类名 / 函数 / 文件路径 / 参数 / 根因 / 测试与断言数 / 重构措辞 / 构建号；不粘贴 CHANGELOG 条目。
- **固定三类**（顺序不变，没有内容的小节直接省略）：
  - `### 功能`：新增的能力 / 入口 / 交互
  - `### 修复`：之前用不了、用错、不好用的问题不再出现
  - `### 优化`：性能、手感、布局、文案等体验提升
- 每条一句话，尽量 ≤ 40 字，动词开头；必要时补一句用户能感知的效果。
- 每个版本至少一条说明。

正例 / 反例：

- ❌ `NSScrollView.verticalLineScroll 从 10pt 提到 57pt，新增 60fps 指数缓动`
- ✅ `发现新版本时，更新说明滚动更顺滑，妙控鼠标 / 触控板体验更好`
- ❌ `SelectionGeometry.resized 增加 proportional / bounds，补 13 项断言`
- ✅ `拉伸选区时按住 Shift 可锁定宽高比`

## 发版步骤

1. 确认待发内容已合入 `main`、工作区干净，且 `CHANGELOG.md` 的 `[Unreleased]` 有本次变更。
2. 把本次变更**重写**成产品层面的说明，写到 `docs/RELEASE_NOTES.md` 的 `## [Unreleased]` 下（只从 `功能 / 修复 / 优化` 里选有内容的小节）。
3. 先跑预览，核对版本号、标题与发版说明：

   ```bash
   bash scripts/release.sh --dry-run
   ```

4. 确认无误后执行一键发版（默认 patch 递增，新功能版本可按需 `--bump minor`）：

   ```bash
   bash scripts/release.sh
   ```

   脚本会依次：校验发版说明 → 跑 `scripts/test.sh --check-docs`（断言全绿并校验 `docs/TESTING.md` 测试组 / 断言计数，过时则中止）→ 写版本号 / 构建号 → 把 `CHANGELOG.md` 与 `docs/RELEASE_NOTES.md` 的 `[Unreleased]` 归档成 `## [x.y.z] - 日期`（顶部保留空 `[Unreleased]`）→ `make-release.sh` 打包 zip + appcast → 提交 `release: vX.Y.Z（简述）` → 打 tag `vX.Y.Z` → 推送 → `gh release create` 上传 zip 与 `appcast.json` →（配置了 `GITEE_REPO` 时）推送 Gitee 分支/tag、创建 Gitee Release 并上传同样资产。

## 注意

- 不要手动改 `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` 或手敲 `gh release create`——交给 `scripts/release.sh`，避免版本号、CHANGELOG、appcast、Release 资产不一致。
- 只想本地打包不发布：`bash scripts/release.sh --skip-publish`（或单独跑 `bash scripts/make-release.sh` 后手动上传）。
- 双变体：默认（`--variant direct` / 不传）走 GitHub + Gitee Release + appcast（非沙盒直发）；`--variant store` 是 App Store 沙盒版（去掉更新器、无 `network.client`），只本地打包 `build/store-release/tShot-<版本>-store.zip`，`release.sh --variant store` 会自动强制 `--skip-publish`，不推 GitHub / Gitee。App Store 上传见 `docs/RELEASE.md`（TODO，走 Xcode archive/export 或 Transporter）。
- 发版前如需检查 `gh` 登录态：`gh auth status`。
- Gitee 镜像已在本项目配置（`GITEE_REPO="gabinlin/tShop"`），发版前确认令牌可用：`GITEE_TOKEN` 或 `~/.config/tshot/gitee-token`（令牌需勾选 `projects` 读写仓库权限），且 `git ls-remote git@gitee.com:gabinlin/tShop.git` 可通。
- 发版前确认 appcast 签名私钥存在：`~/.config/tshot/appcast-signing-key`（`TSHOT_APPCAST_SIGNING_KEY` 可覆盖；缺失时 `make-release.sh` 会失败，不会产出未签名 appcast）；私钥不进仓库、务必备份。
- 脚本报「发版说明偏技术」是在提醒重写成产品表述，不要为了绕过而删掉真正的变更。
