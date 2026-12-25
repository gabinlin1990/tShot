# 参与贡献

感谢愿意一起改进 tShot！提 issue 或 PR 之前请先看下面几条。

## 提交 Issue

- 先搜一下是否已有相同问题；描述里带上：macOS 版本、芯片（Apple Silicon / Intel）、复现步骤、期望行为、实际行为（有截图/录屏更好）
- 涉及权限的问题请说明「系统设置 → 隐私与安全性 → 屏幕录制」里的勾选状态

## 提 PR

1. Fork 并基于 `main` 开分支（`feat/xxx`、`fix/xxx`）
2. 先读 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) 与 [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)（纯逻辑放 `tShot/Domain/`、界面文案用 L10n、持久化用版本化快照、不引入第三方依赖）
3. 跑测试：`bash scripts/test.sh`（或 `bash scripts/ci-local.sh` 跑本地 CI 含 `xcodebuild test`；`bash scripts/install-git-hooks.sh` 后由 pre-push 自动跑）；改了测试组请同步 `Tests/Support/main.swift` 与 `Tests/Support/tShotHarnessTests.swift`
4. 提交信息说明「改了什么 / 为什么」；涉及界面改动的请附截图或说明手动验证步骤
5. 一次 PR 聚焦一件事，方便 review

## 行为准则

友善、就事论事；对事不对人。不接受骚扰、歧视或人身攻击。
