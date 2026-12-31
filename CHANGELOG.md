# Changelog

本项目遵循语义化版本（[SemVer](https://semver.org/lang/zh-CN/)）。日期为 Asia/Shanghai。

## [Unreleased]

## [1.0.86] - 2026-12-31

### 修复（direct 首次启动迁移：合并后的 `shelf/index.json` 按 `createdAt` 降序（最新在前），旧目标条目不再排第 0 被当成最新）

- **根因（文件:行）**：`#133` 的 `SandboxMigration.planShelfIndexMerge`（`tShot/Domain/SandboxMigration.swift:502`）合并 shelf 索引时「目标（旧非沙盒）条目在前 + 容器缺的条目按原顺序追加到末尾」，但 `ShelfStore` 约定 `entries().first` 是最新（`add` 新条目 `insert(at: 0)`、超 `maxCount`（默认 10）从末尾淘汰、`pruneFinalsIfNeeded` 保护 `items.first?.entryID`、`AppDelegate+Pins.swift:178` 的 `tshot://pin-latest`（⌃P）与历史窗默认选中都取 `entries().first`）。`#142` 真机验收（`~/alma/scratch/verify-f0608b3/REPORT.md` §3.1）实际合并结果：旧非沙盒 1 条（12-21）+ 容器 6 条（12-31）= 7 条，旧的 12-21 条目排第 0 → `tshot://pin-latest` 贴出最旧那张；超 10 条后旧条目反被当最新保护、容器里的新图先被淘汰。`watermarks/library.json` 无时间戳字段（`WatermarkLibraryEntry` 只有 `id` / `name` / `watermark`），不参与排序，仍保留目标原顺序 + 容器缺的按原顺序追加。
- **修法**：`planShelfIndexMerge` 去重（目标优先、重复 id / fileName 大小写不敏感以目标为准、坏条目只丢自己、幽灵条目不追加）逻辑不变，合并结果编码前按 `createdAt` **降序**排序（最新在前）；同一 `createdAt` 用合并前下标做二级比较保持稳定（目标在前、容器按原顺序，不依赖 `sort` 稳定性）。`added == 0` 仍返回 `unchanged`（不写盘、字节不变，幂等）；`added > 0` 才有新顺序写回；`indexEntriesMerged` 统计 / 日志口径 / 解析失败保守保留全部不变。顶部注释与函数文档同步。
- **测试**：`Tests/Domain/SandboxMigrationTests.swift` 207 → 230 项（+23）：既有合并用例期望改为 createdAt 降序（同时间戳仍目标在前）；集成 13a 改成真机时间（旧 12-21 + 容器 12-31）→ 合并 4 条为 `[最新容器…, 旧]`、`ShelfStore.entries().first` = 最新容器条目、幂等字节不变且顺序不变；新增第 15 组：目标旧 + 容器新（容器乱序）→ 最新在前旧排最后、目标新 + 容器旧 → 目标保持第 0、交叉时间打散合并、同 `createdAt` 稳定目标在前、同刻混合更晚的跳最前、**超上限淘汰**（容器 10 条新 + 目标 1 条旧 = 11 条写进 `ShelfStore` → `entries().first` = C10、`add(pngData:…, maxCount: 10)` 新图插最前、淘汰最旧的 `OLD-EV` 与 `C1`、最新 `C10` 保留、被淘汰条目文件删除）。全量 101 组 / 14098 → 14121 项，`bash scripts/test.sh --check-docs` 全绿。**未做真机 / GUI**：只改纯逻辑 + 单测 + Debug 编译，真机重跑 `#142` 迁移验证待解锁 / 本线程未做（不装包、不动 `/Applications`）。
### 修复（direct 一行安装脚本 `install.sh` 兼容守护层 watchdog：结束旧 tShot 前 bootout LaunchAgent，结束/替换前清掉 running 标记）

- **背景**：守护层（watchdog，direct 变体；全局规范「主进程异常退出自恢复」）主进程运行时写 `running` 标记（JSON 带 pid），正常退出（⌘Q / `applicationWillTerminate`）时删；异常退出（崩溃 / `kill -9` / SIGTERM 不走清理路径）标记残留 → 守护 agent 宽限期（3s）后拉起。但 `install.sh` 覆盖安装用 `pkill -x tShot`（SIGTERM）结束旧 app，旧 app 走不到正常退出清理 → 标记残留 → 守护会在替换 `/Applications/tShot.app` 时把旧/新 app 拉起来（tShot 的 watchdog 尚未实现，先把约定定死供下一版沿用；tRequest 已实现同构约定，问题在那边真机确认）。
- **约定（将来 tShot 的 `WatchdogStore` 必须沿用，与 tRequest `WatchdogStore` 同构）**：
  - running 标记路径（direct 非沙盒）：`~/Library/Application Support/tShot/watchdog/running.json`；JSON 至少含 `"pid": <number>`（tRequest 同款字段还有 `schemaVersion` / `startedAt` / `version`，容错解码）；主进程启动时写（0600、原子），正常退出删（只删自己的：`removeMarkerIfOwned(by: ownPid)` 语义）。
  - LaunchAgent 标签：`io.github.gabinlin1990.tshot.watchdog`（= `<bundleid>.watchdog`，同 tRequest 的 `<bundleid>.watchdog`；bundle 内 `Contents/Library/LaunchAgents/<label>.plist`，将来用 `SMAppService.agent(plistName:)` 登记，环境变量注入 agent 模式，`KeepAlive` + `ThrottleInterval`；宽限期 3s、3 次/60s 退避上限、`--watchdog-relaunch` 参数不清零计数等细节照全局规范 / tRequest）。
  - **衔接**：`install.sh` 在标准安装位置（`/Applications`、`~/Applications`）覆盖安装时先 `launchctl bootout gui/$(id -u)/io.github.gabinlin1990.tshot.watchdog`（失败 / 没登记静默忽略）→ 再 `osascript quit` / `pkill` 结束旧 app → 清 running 标记 → 替换；**新版启动后由 watchdog 实现自己重新登记 agent**（`SMAppService.agent.register`，版本 / 二进制指纹变化时先注销再登记，与 tRequest 相同）。自定义 `--install-dir` 不动 LaunchAgent / running 标记 / 正在运行的 tShot。
- **`scripts/install.sh` 改动（模板；备份 / 回滚 / 签名校验 / 去隔离 / `open -g` 逻辑不变）**：
  - 新增常量 `TSHOT_WATCHDOG_LABEL="${TSHOT_BUNDLE_ID}.watchdog"`。
  - `stop_watchdog_agent`：`launchctl bootout "gui/${uid}/${TSHOT_WATCHDOG_LABEL}"`（`>/dev/null 2>&1`，成功才打印「已停止守护层 LaunchAgent」；没登记 / 已卸载 / 被拒 / 没有 `launchctl` 都静默返回、不中断）。在 `quit_running_app` 最开头调用——早于探测 / 结束旧 tShot（否则 agent 可能在 pkill 与替换之间把 app 拉起）。
  - `quit_running_app`：先记录旧 pid（`pgrep -x tShot`，可多个）→ 原流程 `osascript quit` 等 2s、未退 `pkill -x tShot` 等 3s；旧进程结束（或本来没在跑）之后、备份 / 替换之前调用 `cleanup_watchdog_running_marker <旧 pid...>`。
  - `cleanup_watchdog_running_marker` / `read_watchdog_marker_pid`（只用 macOS 自带 `/usr/bin/plutil -extract pid raw -o - <file>` + `/bin/ps`，不依赖 jq / python；路径引号，HOME 可带空格）：标记里的 pid 属于本次被结束的旧 pid → 删 `running.json`（不依赖进程表）；否则 pid 已不存在（`ps -p` 查不到，陈旧标记）→ 删；pid 属于别的活进程（如已就位的新版 / pid 1）→ 不删；文件不存在 → 什么都不做；JSON 损坏 / 没有 pid / pid 非正整数 → 保留不动并提示（不报错、不中断安装）。只删 `running.json` 一个文件，不碰 `watchdog/` 里其它状态（`state.json` 崩溃计数等）。`--dry-run` 不碰标记。
  - 替换仍是同卷原子：旧 `tShot.app` `mv` 到临时备份 → 新版 `ditto` 到安装目录里的 `.tShot.app.installing.$$` → `mv` 改名就位（同卷 rename，不会出现替换到一半）；失败删 staging 并 `restore_old`（已有，本次未改，只加测试断言）。
- **测试**（`Tests/Domain/InstallScriptTests.swift` 107 → 169 项，+62）：模板新增静态断言（running.json 路径 / `cleanup_watchdog_running_marker` / `/usr/bin/plutil -extract pid raw` / 不依赖 jq、python / label = `<bundleid>.watchdog` / `launchctl bootout "gui/${uid}/${TSHOT_WATCHDOG_LABEL}"` / `stop_watchdog_agent` / 清标记在备份段落之前 / 同卷 staging → `mv` → `restore_old` 顺序）；行为用例（临时 HOME 故意带空格 + `--install-dir $HOME/Applications` 触发标准位置分支 + PATH 注入假 `pgrep` / `pkill` / `osascript` / `launchctl`，不碰真实 tShot / `/Applications` / 真实 LaunchAgent）：A 旧 app 被 pkill 结束 + 标记 pid = 旧 pid → 删标记、`state.json` 保留、依赖调用顺序 `launchctl bootout gui/<uid>/io.github.gabinlin1990.tshot.watchdog` → osascript → pkill、输出顺序 停守护层 → 清标记 → 备份旧版、无 `.installing` 残留、装好新版；B 无进程 + 陈旧标记（pid 已死）→ 删、不调 pkill；C 标记 pid=1（别的活进程）→ 不删、内容原样；D JSON 损坏 → 不删、提示、安装继续；E 合法 JSON 无 pid → 不删；F 正常退出（app 自己删标记）→ 无清理提示、不调 pkill；G 无标记（全新安装）→ 不创建标记 / 不建 watchdog 目录；H 格式化（带空白 / 换行）JSON 也能解析，陈旧标记照样删；I `--dry-run` 不动标记；J 多个旧 pid，标记命中其一即删；K `launchctl bootout` 失败（退出 113）→ 不报错、不谎报已停止、不中断安装、标记照清；L 自定义 `--install-dir` → 不调 launchctl / osascript / pkill、不动标记。并入 main 后全量 101 组 / 14183 项（= main 14121 + 本分支 +62；分支基线 101 组 / 14160 项，原 101 组 / 14098 项），`bash scripts/test.sh --check-docs` 全绿；`bash -n scripts/install.sh` 通过；Debug xcodebuild BUILD SUCCEEDED。
- **文档**：`docs/RELEASE.md` §4 一行安装脚本步骤补 bootout / 清 running 标记 / 同卷原子替换说明；`docs/TESTING.md` 总数与 InstallScriptTests 条目更新。
- **未验**：真实 tShot watchdog 尚未实现（bootout 的 label 目前本机不存在，真机上 `launchctl bootout` 为 best-effort 失败路径；未装真实 LaunchAgent 验证 bootout 生效 / 新版重新登记）；未真机装 `/Applications`、未发版、未 push。只做了单测（假工具注入）与静态断言。
### 新增（direct 版一行 curl 安装脚本 `install.sh`：首装免 Gatekeeper 拦截；接入发版资产）

- **背景**：direct 包只有 Apple Development 签名、未公证，浏览器下载的 zip 带 `com.apple.quarantine` → 首次打开会被 Gatekeeper 拦一次；curl 下载的脚本与 zip 不带隔离属性。首次安装方式选「curl 安装脚本挂 GitHub」（不做 brew tap）。
- **模板 `scripts/install.sh` + 渲染器 `scripts/render-install.sh <version> <zip-sha256> <out>`**：模板内嵌两个占位符（`TSHOT_VERSION="@@TSHOT_VERSION@@"` / `TSHOT_SHA256="@@TSHOT_SHA256@@"`），发版时替换成真实版本号与 zip 的 SHA-256 → `build/release/install.sh`（0755）。渲染器校验版本号 `x.y.z` / 64 位十六进制 SHA-256（大写规范成小写）、不覆盖模板、替换后断言无残留占位符 + 内嵌两行逐字匹配 + `bash -n`，原子落位（tmp + mv）；模板直接跑或 `--version` 报「这是源码模板」非 0 退出。
- **脚本行为（`set -euo pipefail`，仅 macOS；非 Darwin 报错退出）**：
  - 下载：`curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15` 取 `https://github.com/gabinlin1990/tShot/releases/download/v<版本>/tShot-<版本>.zip`，失败回退 Gitee 镜像 `https://gitee.com/gabinlin/tShop/releases/download/v<版本>/tShot-<版本>.zip`；`--local-zip PATH` 用本地 zip（仍校验 SHA-256）、`TSHOT_ZIP_URL` 只试指定地址；下到 `mktemp -d`（`trap cleanup EXIT` 清理；还原旧版失败时保留临时目录并打印路径）。
  - 校验：`shasum -a 256` 对比内嵌 `TSHOT_SHA256`，不一致报错（带期望 / 实际）退出，不动安装目录；`ditto -x -k` 解压到临时目录，`defaults read` 检查 `tShot.app` 的 `CFBundleIdentifier` = `io.github.gabinlin1990.tshot`、`CFBundleShortVersionString` = 内嵌版本。
  - 安装目录：默认 `/Applications`（不可写回退 `~/Applications` 并 `mkdir -p`）；`--install-dir DIR` / `TSHOT_INSTALL_DIR` 显式指定（不可写直接报错，不回退）。
  - 正在运行：只在标准位置（`/Applications`、`~/Applications`）时处理——检测到 `tShot` 进程先 `osascript -e 'tell application "tShot" to quit'` 最多等 2s，仍未退出 `pkill -x tShot` 再等 3s，仍在运行则报错退出；自定义 `--install-dir` 不打断正在运行的 tShot；osascript / pkill 失败不中断。
  - 替换：旧 `tShot.app` `mv` 到临时备份 → 新版 `ditto` 到 `<安装目录>/.tShot.app.installing.$$` 再 `mv` 就位（同卷 rename）；任一步失败删临时并还原旧版（还原失败保留备份并提示）。
  - 收尾：`xattr -dr com.apple.quarantine`（`|| true`）；核对装上后的版本（不一致只警告）；`codesign --verify --deep --strict` 失败只警告，通过则比对 `TeamIdentifier` 与 `47P7D42GZW`（不符警告）；`open -g` 启动（`--no-open` 不启动）；中英双语提示。
  - 参数：`--version`（打印内嵌版本 / SHA-256 / GitHub 与 Gitee 地址）、`--dry-run`（下载 + 校验 + 解压检查，不创建 / 改动安装目录）、`--local-zip`、`--install-dir`、`--no-open`、`-h/--help`；未知参数报错退出。
- **发版接线**：`scripts/make-release.sh --variant direct` 在算完 zip SHA 后调 `render-install.sh "$VER" "$SHA" build/release/install.sh`，并再断言可执行 / 内嵌 `TSHOT_VERSION="${VER}"` 与 `TSHOT_SHA256="${SHA}"` / `bash -n`（渲染在 store 分支 `exit 0` 之后，store 走不到）；store 分支断言 `build/store-release/install.sh` 不存在。`scripts/release.conf` direct 的 `RELEASE_ASSETS` 加 `build/release/install.sh`（GitHub / Gitee Release 上传同一份资产；store 资产不含它）。`scripts/release.sh` 打包后、提交打 tag 之前校验 `install.sh` 资产：可执行、`bash -n`、内嵌版本号 = `NEXT_VERSION`、内嵌 SHA-256 = 资产里 zip 的实际 SHA-256；store 资产里出现 install.sh 直接判配置错误；失败 `rollback_docs` 还原版本号与文档后中止。
- **文档**：`README.md` / `README.en.md` 新增「一行命令安装（推荐，direct 版）」区块（`curl -fsSL https://github.com/gabinlin1990/tShot/releases/latest/download/install.sh | bash`、先看脚本再跑、只装 direct 版、之后 App 内检查更新、常用参数），原「首次打开步骤」标为手动下载路径；`docs/RELEASE.md`（双变体表产物列、一键发版步骤、make-release 输出、手动发版补传三个文件、§4 新增 install.sh 章节含未验项）；`docs/ARCHITECTURE.md` scripts/ 一行。
- **测试**：新增 `Tests/Domain/InstallScriptTests.swift`（107 项）：模板静态断言、渲染器（拒绝坏版本 / 坏 SHA、生成物内嵌值 / 可执行 / 无占位符 / `--version` 输出、模板不被改动）、用临时目录里的假 `tShot.app` zip 实跑生成的 install.sh（`--dry-run` 不创建安装目录、SHA-256 不匹配失败且不动旧版、版本不一致 / bundle id 不对失败、覆盖安装、装上的 app 无 quarantine、安装目录不可写旧版原样保留、`TSHOT_ZIP_URL=file://` 下载路径、下载失败 / 未知参数 / 缺参数报错）、发版脚本接线（make-release / release.conf / release.sh）与 README / RELEASE 断言；不碰真实 `/Applications`、不启动任何 app。全量 101 组 / 14098 项，`bash scripts/test.sh --check-docs` 全绿。
- **未验（待真机）**：真实 GitHub Release 的 `releases/latest/download/install.sh` 路径与 Gitee 回退（真实网络）、`curl … | bash` 管道形态、真 `/Applications` 首次安装后首次打开 / TCC / 之后自更新衔接（本线程只在临时目录用假 zip 实测；未装到 /Applications、未启动 GUI、未发版、未 push）。

### 修复（direct 首次启动迁移：目标已有旧非沙盒 `shelf/index.json` 时被整份跳过 → 容器里 3 条暂存「文件复制了但索引丢了」；改为索引条目合并）

- **根因（文件:行）**：`tShot/Domain/SandboxMigration.swift` `migrateData` 的「目标已有 → 不覆盖（新数据优先）」分支对**所有**文件一视同仁——目标已存在 `~/Library/Application Support/tShot/shelf/index.json`（真机验收 #132 报告 §3.1：本机 12-28 留过的旧非沙盒目录，含 1 条）时直接 `keptExisting += 1; continue`。于是容器里的 `shelf/index.json`（3 条）没复制，而容器的 3 组数据文件（`png` / `doc.json` / `source.png`）又照常补齐到目标 → 新 3 条不在索引里，历史窗（`ShelfStore.entries()`）只看到旧 1 条；同样的隐患也存在于 `watermarks/library.json`（容器里的水印库条目 / 资产）。
- **修法（索引文件目标已存在时做条目合并，数据文件仍只补缺不覆盖）**：
  - 新增常量 `shelfIndexRelativePath = "shelf/index.json"`、`watermarkLibraryRelativePath = "watermarks/library.json"`（与 `ShelfStore` / `WatermarkLibrary` 的落盘路径一致）；`migrateDataWithSummary` 里目标已存在且是这两份索引时记进 `pendingIndexMerges`（`SandboxMigration.swift:360`），等**全部文件复制完且无失败**后再合并（有文件复制失败时目标索引保持原样，下次重试一起补）。
  - 纯逻辑合并（可单测）：`planShelfIndexMerge`（`:502`，JSON 数组 `[ShelfEntry]`）与 `planWatermarkLibraryMerge`（`:543`，版本化信封 `{version: 1, entries: [...]}`）——**保留目标现有条目及其顺序**，把容器索引里目标没有的条目**按原顺序追加**到末尾；重复 id 以目标为准（shelf 另按 `fileName` 大小写不敏感判重，与 `ShelfStore.loadIndex` 同口径；水印库按 `UUID` id）；容器条目引用的成品 PNG / 水印资产不在目标目录 → 不追加（不造幽灵条目）；逐条容错（一条坏条目只丢它自己，`ShelfEntry` / `WatermarkLibraryEntry` 自身的宽松解码）。
  - 合并结果写回：`performIndexMerge`（`:589`）有新条目才写（没有新增就字节不动，幂等），`Data.write(options: .atomic)` 原子写（临时文件 + rename）——写失败 / 读容器索引失败 → 计入失败（`deferred`、不写完成标记、下次重试、原目标索引原样不动）；容器或目标索引解析不了（非 JSON / 不是数组 / 版本不认 / 不是信封）→ 保守保留目标原样、不算失败，备注写进 `Report.indexMerge.shelfNote / watermarkNote`。
  - `Report` 新增 `indexMerge: IndexMergeSummary`（两份索引各追加 / 跳过条数 + 备注；`logDescription` 追加「索引合并：shelf 索引 +N 条…」）；数据完成标记 `.sandbox-migration-v1` 多一行 `indexEntriesMerged=<合计追加条数>`。
- **测试**：`Tests/Domain/SandboxMigrationTests.swift` 113 → 207 项（+94）：纯逻辑合并（旧 1 + 新 3 → 旧在前 / 新按序 / 字段原样；重复 id、撞 fileName、缺文件不追加；全重复 → `unchanged`；目标内重复 id 先去重；容器夹坏条目只丢那条；容器不是 JSON / 对象 / 目标不是 JSON → `unreadable`；水印库信封同理 + 图片水印资产缺失跳过）；集成（目标 1 条旧 + 容器 3 条新 + 水印库同场景 → 合并 4 条、`ShelfStore.entries()` / `WatermarkLibrary.entries()` 读回 4 条、目标已有 png 不被覆盖、标记 `indexEntriesMerged=6`、日志带「索引合并」「+3」、无 `.migrating-` 残留、旧容器不动；删标记再跑幂等：不新增 / 跳过 3 / 目标索引字节不变 / 仍 4 条；目标无 index 照旧整份复制且字节一致；目标 shelf 目录 `chmod 0555` → 写失败原 index 字节不变、不写标记、`deferred`，恢复权限后重试合并成功；目标索引坏 / 容器索引坏 → 保留目标原样、不算失败、其它文件照迁）。全量 100 组 / 13897 → 13991 项，`bash scripts/test.sh --check-docs` 全绿。**未做真机 / GUI**：真机「旧非沙盒 `shelf/index.json` 1 条 + 旧容器 3 条」的实际启动合并（`#132` 场景）与历史窗显示 4 条待解锁后复验，本线程只单测 + 编译。

### 新增（双变体：direct 非沙盒直发 / store App Store 沙盒）

- **两个变体、单仓单 target、同一个 bundle id**：`tShot/Domain/AppVariant.swift`（`current` 由编译条件 `TSHOT_STORE` 决定；`isStore` / `isDirect` / `updaterEnabled(for:)` 纯逻辑；两个 entitlements 路径常量）。工程默认不变（Debug / `xcodebuild test` / `test.sh`：`tShot.entitlements` + `ENABLE_APP_SANDBOX=YES`、不注入 `TSHOT_STORE`）。
- **entitlements 两套**：`tShot.entitlements`（store / 工程默认）去掉 `com.apple.security.network.client`（store 版无联网功能），保留 app-sandbox / user-selected.read-write / bookmarks.app-scope / downloads.read-write / audio-input / camera；新增 `Config/tShot.direct.entitlements`（空 dict：无 app-sandbox，无沙盒专属 file / network / device 键；Hardened Runtime 仍由工程 Release 的 `ENABLE_HARDENED_RUNTIME=YES` + 签名负责）。
- **store 打包剥离更新器（仅 `-D TSHOT_STORE` 编译条件）**：`tShot/App/UpdateSupport.swift`、`tShot/Domain/UpdateConfig.swift`、`tShot/Domain/UpdateTexts.swift` 整文件包在 `#if !TSHOT_STORE`（store 不 import AppUpdater、不产出 appcast / 更新源字符串）；入口全部条件编译——`AppDelegate`（`updateItem` 属性 / 菜单项 / 启动 1.5s 自动检查）、`AppDelegate+Menu`（「检查更新…」标题与 `menuCheckForUpdates`）、`SettingsWindowController+Pages`（通用页「更新」分区，`generalSections` 改 `var sections` + `#if !TSHOT_STORE` append）、`SettingsWindowController`（`onCheckForUpdates` / `updateReminderCheckbox` / `updateReminderToggled` / `windowDidBecomeKey` 同步 / `checkForUpdatesFromSettings`）、`UIHelper`（`onCheckForUpdates` 接线）、`UIHelperMessages`（`.checkForUpdates` 事件）、`AppDelegate+UIHelper`（`.checkForUpdates` 处理）。direct 行为与 feed 不变。
- **单实例保护改本地实现**：新增 `tShot/Domain/SingleInstanceGuard.swift`（`otherInstancePIDs`，与 AppUpdaterCore 的 `UpdateInstaller.otherInstancePIDs` 同语义）；`AppDelegate.terminateOtherInstances()` 改用它，`AppDelegate` 不再 `import AppUpdaterCore`（两个变体都不依赖更新器包做单例保护）。
- **发版脚本变体支持**：`scripts/make-release.sh --variant direct|store`（或环境变量 `VARIANT`，默认 direct）——direct 构建覆盖 `ENABLE_APP_SANDBOX=NO` + `CODE_SIGN_ENTITLEMENTS=<绝对路径>/Config/tShot.direct.entitlements`（命令行设置会漏到 SwiftPM 包目标，所以必须传绝对路径）、产物与 appcast / GitHub+Gitee 说明照旧，新增断言「direct 无 app-sandbox」；store 用默认沙盒 + `tShot.entitlements` + `SWIFT_ACTIVE_COMPILATION_CONDITIONS=TSHOT_STORE`、默认签名 Apple Distribution（`TSHOT_STORE_SIGN_IDENTITY` 可覆盖、`TSHOT_ADHOC=1` 可本地验签）、产出 `build/store-release/tShot-<版本>-store.zip` 不生成 appcast，断言 app-sandbox 有 / network.client 无 / 无 get-task-allow / Hardened Runtime / 二进制无 `UpdateSupport|UpdateConfig|UpdateTexts` 符号且无 `tShot-appcast-v1|gabinlin1990/tShot/releases|gitee.com/api/v5` 字符串。`scripts/release.conf` 按 `VARIANT` 切 `BUILD_CMD` / `RELEASE_ASSETS`；`scripts/release.sh` 加 `--variant`（export `VARIANT`，store 强制 `SKIP_PUBLISH=1`，dry-run 显示变体）；`.opencode/skills/release/SKILL.md` 同步说明。
- **Info.plist 文件夹用途说明**：`Config/Info.plist` 新增 `NSDesktopFolderUsageDescription` / `NSDocumentsFolderUsageDescription` / `NSDownloadsFolderUsageDescription`（direct 非沙盒默认保存到桌面 / 选文稿、下载目录会弹系统授权），11 个 `.lproj/InfoPlist.strings`（de/en/es/fr/it/ja/ko/pt-BR/ru/zh-Hans/zh-Hant）同步 3 条本地化；其余键两变体共用（bundle id 走 `$(PRODUCT_BUNDLE_IDENTIFIER)`、无 `LSUIElement`、accessory 策略不变）。
- **测试**：新增 `Tests/Domain/AppVariantTests.swift`（103 项：变体纯逻辑 / 两套 entitlements / Info.plist + 11 lproj / 脚本变体开关与断言 / `SingleInstanceGuard` / 源码 `#if !TSHOT_STORE` 裁剪扫描）；`UpdateSupportTests` 62 → 65 项（direct 默认变体 / direct entitlements / release.conf direct 发布线）；`scripts/test.sh` 对 direct 与 `-D TSHOT_STORE` 两套编译条件各跑一遍 `swiftc -typecheck`，并登记新测试与 `SingleInstanceGuard.swift`。全量 99 组 / 13674 项（原 98 组 / 13568 项）；并入 main（含双变体 B 与两条录屏分支 #128/#129）后 100 组 / 13897 项，`bash scripts/test.sh --check-docs` 全绿。
- **文档**：`docs/SANDBOX.md` 改写为双变体对照表 + store 无 network.client + direct 非沙盒说明；`docs/RELEASE.md` 新增双变体章节（含 store App Store archive/export TODO）、make-release 产物与断言说明；`docs/DEVELOPMENT.md`（变体构建 / 命令行设置漏包目标注意 / 待办清单）；`README.md` + `README.en.md`（双变体说明与 store 无联网）；`docs/TESTING.md` 计数与测试组说明；`.opencode/skills/release/SKILL.md`。
- **未验点**：未做真机 / 未启动 GUI（不出图、不点设置窗 / 菜单）；两个 Release 构建均为命令行直签/本地验签（direct = Apple Development 实签，store = `TSHOT_ADHOC=1` ad-hoc 验签，未用 Apple Distribution 证书、未 archive/上传 App Store）；AppUpdater 包目标在 store 构建中仍会被 SwiftPM 编译并链接进二进制（无活跃入口，脚本已断言无更新器自有符号 / appcast 字符串，也未删包依赖）；brew cask 未做。

### 新增（双变体 B：direct 非沙盒首次启动从旧 App Sandbox 容器一次性复制偏好 / 数据；书签与 security-scoped 访问按 isSandboxed 分叉）

- **背景**：单仓同 bundle id `io.github.gabinlin1990.tshot` 出两个变体（direct 非沙盒 / store 沙盒；A 线程负责 entitlements / 构建变体 / 更新器开关 / 脚本）。direct 版同一 bundle id 但不在容器里跑，`UserDefaults.standard` 与 `Application Support/tShot` 都落在非沙盒位置；老沙盒用户升 direct 版要「不丢东西」→ 首次启动把旧容器数据一次性复制过来。本线程负责数据迁移 + 书签 / 路径分叉 + 测试。
- **迁移（新增 `Domain/SandboxMigration.swift`）**：
  - 只在「非沙盒（`OutputPreferencesStore.isSandboxed()` 为 false）」+「旧容器 `~/Library/Containers/io.github.gabinlin1990.tshot/Data` 存在」+「未迁移」时运行；沙盒运行（store 版）永远不跑；全新安装没有旧容器不跑。
  - 偏好：读旧容器 `Library/Preferences/io.github.gabinlin1990.tshot.plist`，只取 `tShot.*` 前缀键，**只补缺、保留目标已有值**（不覆盖新数据）；写完成标记 `tShot.sandboxMigration.v1`（目标 UserDefaults）。读取失败（TCC 拒绝 / 权限不足 / 解析失败）安静放弃、不写标记，下次启动再试。
  - 数据：整棵 `Library/Application Support/tShot/`（`shelf/`、`watermarks/`、`font-cache.json` 等，与 `ShelfStore` / `WatermarkAssetStore` / `FontCatalogCache` 默认路径一致）复制到非沙盒 `~/Library/Application Support/tShot/`；**目标已有文件不覆盖**；单文件先复制到目标目录里的临时名（`.原名.migrating-<uuid>`）再 `moveItem` 到最终名（不留半成品），失败删临时文件且不写标记、下次重试；符号链接不复制；只复制不删旧容器（可回退）；成功写标记文件 `.sandbox-migration-v1`；幂等（两个完成标记独立，任一在就跳过该阶段）。
  - 调用点：`App/main.swift` 在 `AppDelegate()` 构造之前 `SandboxMigration.runAtLaunch()` —— 比 `applicationDidFinishLaunching` 更早：`AppDelegate` 的存储属性初始化（`HotKeyConfig.load` 等）在构造时就读用户偏好，晚于构造会把旧值读丢；也早于任何 `ShelfStore` / 字体缓存 / 通知读取。结果只走 `os.Logger`（category `SandboxMigration`），不弹窗、不阻塞启动。
  - 可注入：`SandboxMigration.Configuration`（旧容器 Data 目录 / 目标目录 / `UserDefaults` suite / `FileManager` / 沙盒标志）。
- **书签 / security-scoped 访问按 isSandboxed 分叉（`Domain/OutputPreferencesStore.swift`）**：
  - `bookmarkCreationOptions(environment:)`：沙盒 `[.withSecurityScope]`、非沙盒 `[]`（普通 bookmark）；`makeDirectoryBookmark` / `resolveBookmark` / `resolvedDirectory` / `refreshedBookmark` / `refreshedPreferencesIfBookmarkStale` 都加可选 `environment`（默认 `ProcessInfo.processInfo.environment`）。
  - 非沙盒解析 bookmark 先用普通 `[]`，失败再退回 `.withSecurityScope`（兼容从旧沙盒容器迁过来的 security-scoped bookmark）；都失败由 `resolvedDirectory` 退回已保存的 `autoSaveDirectoryPath`（不落回默认目录）。
  - 新增 `ScopedResourceAccess`（`url` + `pairsStop`；`shouldProceed(didAccess:isSandboxed:)` 恒 true；`end()` 只在 start 成功时配对 stop），替换四处 `let didAccess = …; defer { if didAccess { … } }`：`Domain/ScreenshotOutput.swift` 后台自动保存、`Flows/CaptureFlowController.swift` 直存默认目录、`Flows/RecordingFlowController+Preview.swift` 录屏直存、`App/AppDelegate+Pins.swift` 贴图从文件打开。非沙盒 `startAccessingSecurityScopedResource()` 返回 false 是常态：不阻断读写，真没权限交给实际 I/O 抛错（错误提示不变）。
  - 默认保存目录核对：沙盒 `~/Downloads`（取不到回退容器 `Documents`）、非沙盒 `~/Desktop` —— 原逻辑已按 `isSandboxed`，未改。
- **测试**：新增 `Tests/Domain/SandboxMigrationTests.swift` 113 项（11 组场景：常量路径 / 沙盒不迁移 / 无容器不迁移 / 完整迁移（偏好 6 键 + 数据 6 文件含子目录 + 两标记 + 旧容器不删）/ 幂等 / 保留目标已有 / 偏好读失败与数据读失败（`chmod 000` 模拟 TCC）安静放弃并重试 / 单文件失败清理临时文件并重试 / `noSource` / 符号链接不复制 / 日志摘要）；`OutputPreferencesTests` 82 → 99（+17：书签 options 分叉、非沙盒普通 bookmark 建解与优先于路径、坏 / 迁过来的书签退回路径或默认桌面、`ScopedResourceAccess` 四组合 + 真实目录读写 + `end()` no-op）；全量 98 组 / 13568 → 99 组 / 13698 项（并入 main 含双变体 A 与两条录屏分支后 100 组 / 13897 项），`bash scripts/test.sh --check-docs` 全绿；`Tests/Support/main.swift`、`Tests/Support/tShotHarnessTests.swift`、`scripts/test.sh`、`tShot.xcodeproj/project.xcproj` 登记新测试与 `SandboxMigration.swift`。**未做真机 / GUI**：非沙盒签名 App 读 `~/Library/Containers/...` 是否被 TCC 拦（被拦则记日志放弃、下次再试）、非沙盒普通 bookmark 在签名 App 里重启后解析，只走纯逻辑单测与命令行（非沙盒进程）验证。

### 修复（录屏开「按键显示」但未授权输入监控：点权限提示后报「录屏进程意外退出：录屏子进程退出（退出码 0）」+ 全部 helper 退出语义排查）

- **根因（文件:行 / 流程）**：`Flows/RecordingFlowController.swift` `startRecording` 在 `options.displaysKeystrokes && !isInputMonitoringAuthorized` 时先 `helper?.closeControl()` 再弹 `RecordingKeystrokeMonitor.presentAuthorizationNoticeOnce()` 的模态 `NSAlert`。helper 侧原 `Capabilities/Recording/RecordHelper.swift` `closeControlPanel()` 收起控制条后调用 `scheduleIdleExitIfNeeded()` → 1.5 秒后 `exit(0)`。用户在权限提示上停留超过 1.5 秒（或点「打开系统设置」）helper 就空闲自退；主进程 `RecordHelperClient` 仍持有它，`handleProcessExit()` 无在途请求、无 UI，不会通知上层，但把 `failureError = RecordingError.helperUnavailable("录屏子进程退出（退出码 0）")` 记下。提示关闭后 `beginCapture()` 对同一个已退出的客户端调用 `start()` → 立即抛该 `failureError` → `showError` 弹「录屏失败：录屏进程意外退出：录屏子进程退出（退出码 0）」。同类竞态也覆盖麦克风 / 摄像头权限提示与异步权限请求（同样是 closeControl 后停留）。
- **helper 生命周期**：`RecordHelper.swift` `closeControlPanel()` 不再排空闲退出（收起控制条 ≠ 流程结束，主进程随后还要发倒计时 / 红框 / start；helper 只在主进程关 stdin（EOF）/ `shutdown` 命令 / 录后预览关闭后的空闲退出时退出）。
- **退出语义分类（`RecordHelperMessages.swift` + `UI/RecordHelperClient.swift`）**：新增纯逻辑 `RecordHelperExitHandling`（`.ignore` / `.releaseClientQuietly` / `.unexpected`）与 `RecordHelperSessionState.exitHandling(closedByUs:hasActiveUI:terminationStatus:terminatedBySignal:)`——① 我们主动关的 stdin 且无在途请求 → 忽略；② 未在录、无在途请求、无 UI 挂着、退出码 0 且非信号 → 安静放掉客户端（`ui.reset()` + `onHelperClosed`，不写 `failureError`、不弹意外退出，流程 `helper = nil` 下次需要时重新拉起）；③ 录制中 / start·stop 在途 / 还有 UI 挂着 / 非 0 退出码 / 被信号终止 → 才按「意外退出」报错并清空在途请求。
- **按键显示权限流程（`Capabilities/Recording/RecordingModels.swift` + `Flows/RecordingFlowController.swift` + `+Alerts.swift` + `UI/RecordingKeystrokeMonitor.swift`）**：新增纯决策 `KeystrokeRecordingPolicy`——选项关 → 不碰权限；开了且已授权 → 照常显示；开了但未授权 → 提示一次（每进程一次）且本次录制继续、只把 `displaysKeystrokes` 关掉（其它选项原样保留），并用 `AutomationToastPresenter` 轻提示「输入监控未开启，本次录制不显示按键」；提示框文案改为「本次录制会关闭按键显示（画面和声音照常录制）」，点「打开系统设置」/「继续录制」都继续录，不再把 helper 弄死或报失败；`presentAuthorizationNoticeOnce()` 返回是否打开了设置页。新增 1 条译文（轻提示）+ 改写 1 条提示译文 → 9 份 `L10nCatalog*` 1116 → 1117 条（与摄像头置灰分支合并后每语言 1118 条）。
- **同类排查（全部 helper 子进程客户端，逐项）**：
  - `RecordHelperClient`（录屏）：上面已修（唯一确认的「退出码 0 被当意外退出」）。
  - `LiveTextHelperClient` + `Flows/LiveTextFlowController.swift`（选字）：helper 正常退出（Esc / 复制后 / 隐藏）本来就靠 `sawAnyEvent` 不报错；补 `wasStoppedByUs`（`stop()`/`terminate()` 主动关 stdin）/ `exitStatus` / `exitedBySignal` 与纯决策 `LiveTextLaunchFailurePolicy`（放进 `Domain/LiveTextHelperMessages.swift`）：主进程主动停掉导致的 EOF 退出不再被当「选字进程意外退出」；没吐事件就非 0 / 崩溃仍报。
  - `LongCaptureHelperClient` + `LongCaptureController`（长截图）：已有 `LongCaptureHelperLifecycle` 以 `finish()` 的 `markFinished()` 为准，正常收尾后 helper 退出（stop 后 0.2s 自退或 EOF）不报错；运行中（尚未收尾）退出（无论退出码）按「长截图拼接进程意外退出」报——符合语义，未改。
  - `ExportHelperClient`（GIF / HEIC 导出）：一次性导出必须拿到 `completed` / `failed` 终态事件；取消先判 `stopReason` 返回 `CancellationError`，没吐终态就退出（包括 exit 0 静默退出）按「导出子进程出错」算失败——**exit 0 在这里确实应视为意外**（传输中途 EOF / 没有结果），符合要求，未改；已有 ExportHelperTests 覆盖 exit 3 / 无终态 / 取消 / SIGKILL。
  - `PinHelperClient`（贴图）：`onExit` 只是清理镜像 / 摘引用并在下次贴图重新拉起（`PinHelper` 只在 pins 为空 0.3s 后 `exit(0)`），不读退出码也不弹任何「意外退出」错误；不存在 exit 0 误报，未改。
  - `UIHelperClient`（设置 / 历史 / 引导 / OCR 结果）：`handleTermination` 只清理这一代进程引用 + `onExit`（重置窗口镜像、录制热键暂停期间退出自动恢复热键），空闲退出 3s 仅在所有窗口关闭后触发，不按退出码报错；不存在 exit 0 误报，未改。
  - OCR helper（`Capabilities/OCR/VisionOCRRecognizer.swift` 内部 `HelperProcessController` / `StagedHelperController`）：取消 / 超时先判 `stopReason` 返回取消 / 超时；exit 0 但无输出、只回快速档缺精确档均按识别失败（不是「意外退出」文案），有输出即按结果解析——exit 0 无输出确实没有结果，算失败合理，未改。
- **测试**：`RecordingTests` 311 → 322（`KeystrokeRecordingPolicy` 全矩阵 + `resolvedOptions` 只关按键显示）；`RecordHelperTests` 251 → 281（`exitHandling` 全分支 + 假 helper 集成：空闲 exit 0 → `onHelperClosed` 一次且无 `onUnexpectedUIExit`、控制条仍挂着 exit 0 → 报意外、start 在途 exit 0 → `start` 抛 `helperUnavailable`、空闲 exit 7 / SIGTERM → 下次 `start` 抛带原因的 `helperUnavailable`）；`LiveTextTests` 377 → 393（`wasStoppedByUs` / `exitStatus` / `exitedBySignal` + `LiveTextLaunchFailurePolicy` 全分支 + 非 0 无事件退出）；`L10nTooltipTests` / `DestructiveStyleTests` / `ExportDecorationTests` 1116 → 1117（合并后 1118）。合入 main 后全量 100 组 / 13897 项（本分支单独 98 组 / 13616 项），`bash scripts/test.sh --check-docs` 全绿；`docs/TESTING.md` 同步。未做真机（本机输入监控未授权，正好可按 REPORT 步骤验：勾显示按键录 2s → 提示 → 继续录制不报错、能出视频）。

### 改进（录屏选项：没检测到摄像头时「镜头」开关置灰 + 每次进入录屏选区重新探测）

- **背景**：用户反馈「没有摄像头的时候能不能直接把摄像头选项置灰；每次进入录屏选区之后重新检测」。之前控制条上的「镜头」开关始终可点，本机没摄像头时仍能打开，要到点了「开始录制」后才由 `resolveCameraOption` 降级并提示。
- **纯决策**（`Capabilities/Recording/CameraPolicy.swift` 新增 `CameraOptionPresentation` / `RecordingCameraOption` / `RecordingCameraAvailabilityModel`）：有摄像头 → 开关可点、按用户偏好显示开 / 关；没摄像头 → `isEnabled=false`（置灰）、显示为关、`effectiveShowsCamera=false`（本次录制不叠画中画且不请求摄像头权限），但 `preferredShowsCamera` 原样保留 —— 不把保存的偏好改成 false，下次插上摄像头再打开仍按原偏好恢复。`effectiveOptions(from:cameraAvailable:)` 给出本次有效选项；`optionsToPersistOnStart(startOptions:savedPreference:)` 让「开始录制」存盘时保留上次偏好（只丢本次降级）；`RecordingCameraAvailabilityModel` 每次打开（`willShow`）现探一次、已打开时重复 showReady（拖选区重新贴放）不重探、`didClose()` 后再打开重探，探针可注入可计次。
- **设备探测**（`Capabilities/Recording/CameraCapture.swift` `RecordingCameraProbe.isCameraAvailable()`）：除原有 `AVCaptureDevice.default(for: .video)` / 内置广角外，macOS 14+ 再查 `DiscoverySession`（`[.external, .continuityCamera]`）覆盖外接 / 接力摄像头；只做设备枚举，不看也不请求权限，不弹系统摄像头授权框。
- **控制条 UI**（`UI/RecordingControlPanel.swift`）：构造可注入摄像头探针（默认 `RecordingCameraProbe.isCameraAvailable`）；`showReady` 每次打开就绪控制条（进入录屏选区后首次出现 / 重新打开录屏选项）调 `cameraAvailability.willShow()` 重新探测，`showCountdown` / `showRecording` / `close` 调 `didClose()`；`currentOptions` 返回**本次有效选项**（没摄像头时 `showsCamera=false`），面板内部 `options` 保留用户偏好、`onOptionsChange` 照旧上报偏好（别的开关切换不会把镜头偏好冲掉）。镜头胶囊在 `cameraOption.isEnabled == false` 时用 `palette.disabledFillColor` + `palette.textDisabled` 画成禁用态、不响应悬停高亮、点击 / VoiceOver 按下直接忽略；悬停 tooltip 改显示「未检测到摄像头」；键盘焦点（`Domain/RecordingControlLayout.swift` `RecordingControlKeyboard.activeButtons(for:cameraEnabled:)`）在置灰时跳过「镜头」。`Domain/AccessibilityItems.swift`：`recordingItems(..., cameraAvailable:)` 把镜头项 `isEnabled=false`、按关朗读、help = `AccessibilityLabels.recordingCameraUnavailableHelp()`（悬停 tooltip 与 VoiceOver help 共用一条文案）。
- **流程层**（`Flows/RecordingFlowController.swift` `onControlStart`）：存盘改走 `RecordingCameraOption.optionsToPersistOnStart`，本次照控制条有效值开录（没摄像头 → `showsCamera=false` → `resolveCameraOption` 直接 `.skip`，不再等开录后才发现 / 更不会请求权限），保存的偏好不被改成 false。
- **本地化**：新增 1 条文案「未检测到摄像头 / No camera detected」→ 9 份 `L10nCatalog*` 1116 → 1117 条（每语言；与按键权限分支合并后 1118 条），`L10nTooltipTests` / `DestructiveStyleTests` / `ExportDecorationTests` 计数同步。
- **测试**：`RecordingTests` 311 → 333（呈现矩阵 4、本次有效选项与存盘偏好保留、`RecordingCameraAvailabilityModel` 打开重探 / 已打开不重探 / 收起后重探 / 摄像头消失立刻置灰；与按键权限分支合并后 344）；`AccessibilityItemsTests` 278 → 290（没摄像头镜头项 AX 禁用 / 标签 / help、有摄像头正常、中英文案）；`AccessibilityAuditTests` 217 → 225（镜头置灰时焦点顺序跳过镜头及循环）；`L10nTooltipTests` 179 → 182（新文案 9 语言译文 + 中英取值）；合入 main 后全量 100 组 / 13897 项（本分支单独 98 组 / 13613 项），`bash scripts/test.sh --check-docs` 全绿。未做真机 / 不启动 GUI：控制条置灰外观、悬停 tooltip、点击忽略、V 与 helper 进程里的实际探测只编译 + 纯逻辑单测覆盖（本机无摄像头正好可人工验灰显 / 每次重探；插虚拟摄像头后重开控制条恢复可选待真机验）。

## [1.0.85] - 2026-12-31

### 修复（静态扫描批次 A：数据安全 / 临时文件 / 主线程 I/O / 符号链接 / 工程登记 / 编译与测试警告）

- **B1 · 覆盖保存写失败且还原也失败时不再删掉原文件备份**（`Domain/ScreenshotOutput.swift` `installDirect`）：照 `RecordingOutput.install` 的 `keepBackup` 做法 —— 回滚 `moveItem(备份 → 目标)` 失败时保留备份（`defer` 不再无条件删），错误文案复用既有「还原原文件失败（%@），原文件备份保留在：%@」并给出真实备份路径；`fileManager` / `chunkWriter` 可注入。单测：注入写到一半失败 + 还原 moveItem 失败 → 备份仍在容器临时目录、内容是旧文件、错误文案带路径、半成品已删；还原成功 → 旧文件还原、备份删除无残留。
- **B2 · 选字请求写入失败不再泄漏私有工作目录**（新增 `Domain/LiveTextRequestWorkDirectory.swift`（`LiveTextRequestFiles` 扩展，不动请求文件读写本身）+ `Flows/LiveTextFlowController.swift`）：新增 `createWorkDirectoryAndWriteRequest`（建 0700 目录 + 写请求，写请求抛错时删掉刚建的目录），`start()` 改走它；`makeDirectory` / `write` 可注入。新文件登记到 `scripts/test.sh` 与 `tShot.xcodeproj/project.xcproj`（`tShotTests/compile-sources`）。单测覆盖失败删目录 / 建目录失败不写 / 成功保留。
- **B3 · 启动 / 退出清理覆盖选字与 OCR 私有工作目录**（`Domain/RecordingOutput.swift` `PrivateTemporaryFiles` + `App/AppDelegate.swift`）：新增 `workDirectoryPrefixes`（`tshot-livetext-` / `tshot-ocr-`，确认 OCR 实际前缀为 `tshot-ocr-<UUID>`）；`cleanupStale` 现在也删超过 24 小时、前缀后为合法 UUID、且本身是普通目录（不是符号链接 / 文件）的工作目录（递归删我们创建的临时文件），不跟链、不匹配的非 UUID 目录与同前缀普通文件不动；退出时 `cleanupWorkDirectories(olderThan: 0)` 只清工作目录，**不**清 `tshot-backup-*` / `tshot-replace-*`（还原失败时有意保留的备份不能误删）。
- **R1 · 编辑窗 / 录屏预览的主线程同步编码写盘 / 剪贴板搬后台**：
  - `Domain/ScreenshotOutput.swift` 新增 `writeAsync` / `autoSaveAsync`（后台队列做导出装饰 + 编码 + 写盘 / security-scoped 访问）；`Domain/ShelfStore.swift` 新增 `updateDocumentAsync`（PNG 编码 + 两阶段写盘在后台，索引读改写仍由 `writeLock` 串行化）；`Domain/RecordingOutput.swift` 新增 `copyToPasteboardAsync`（文件读取 / 内存映射在后台，写剪贴板回主线程）。
  - `Flows/DocumentEditFlowController.swift`：`handleSave` / `handleConfirm` / `handleCopy` / `handlePin` / `autoSave` / `performSaveToDirectoryOutput` / 贴图会话 `handlePinSave` / `handlePinCopy` 全部改成后台编码写盘 → 主线程收尾（关闭窗口、`notify`、错误提示顺序与旧同步版一致）；加 `isPerformingOutput` 挡住异步期间重复确认 / 保存 / 贴图 / 复制；`closeEditorIfCurrent` 只关仍是原来那个编辑窗（期间用户取消 / 换窗不误关）；`ShelfStore` 更新失败提示 / 写失败不更新暂存等原有分支保留。
  - `Flows/RecordingFlowController+Preview.swift` + `RecordingFlowController.swift`：`showPreview` / `copyToClipboard` 改 `@MainActor async`，`await self.showPreview(...)` 期间 `isFinishing` 保持为 true（顺序 / 失败保留临时文件 + 报错 / 成功删临时文件 + 轻提示不变）。
- **建议项**：
  - `ScreenshotOutput.installDirect` 与 `RecordingOutput.install` 覆写目标前 `lstat` 拒绝符号链接、`open` 加 `O_NOFOLLOW`（不跟链、不读也不改链接指向的文件；单测覆盖）。
  - `ScreenshotOutput.writeToPasteboard` 检查 `clearContents()` / `setData` 返回值，失败抛 `OutputError.writeFailed`（复用既有「无法清空剪贴板」「无法写入剪贴板（%@）」文案，不静默报「已复制」）；`copyToPasteboardAsync` / 同步版都会抛错；`clear` / `write` 可注入单测。
  - `ScreenshotOutput.setPasteboardData` 的 `unsafeBitCast` 保留：仓库无 ObjC / 桥接头文件，Swift `Data` 参数会把 `NSData` 桥接成新的包装对象（无法保证零拷贝，会退回每张 4K 截图 ~12MB 拷贝 + 内存不回落的问题）；保持现状并记录原因。
  - `scripts/release.sh`：`gitee_check` 临时文件改由 `GITEE_CHECK_TMP` 跟踪并纳入 EXIT trap 清理（`bash -n` 通过）。
  - `tShot.xcodeproj/project.xcproj`：补登记 `tShot/Capabilities/Recording/CameraPolicy.swift`（修复 `xcodebuild build-for-testing` / `analyze` / Xcode ⌘U 找不到 `CameraRecordingPolicy` 等 19 条编译错）与新增的 `tShot/Domain/LiveTextRequestWorkDirectory.swift` 到 `tShotTests/compile-sources`。
  - 编译 warning 清零：`ScreenshotOutput.copyToPasteboardAsync` 用 `EncodedPayloads` Sendable 盒（不再在 `@Sendable` 闭包捕获裸 `NSData` / 元组）；`ScreenRegionStreamCapturer` 启动看门狗的 `sampleQueue.async` 改用 `WeakSendableBox`；`LiveTextHelper` 本地键盘监听返回 `NSEvent?` 用 `LiveTextEventBox` 跨 `MainActor.assumeIsolated`；删掉未使用的 `index`（`CaptureFlowController`）与 `schemePopup`（`SettingsWindowController+Pages`）。
  - 测试 warning：`RecordHelperTests` / `HelperWriteChannelTests` 异步上下文里的 `NSLock.lock/unlock` 改 `withLock`；`ExportColorSpaceTests` / `ExportDecorationTests` 的 `withUnsafeMutableBytes` 返回值 `_ =`。
- **测试**：`OutputTests` 24 → 44、`OutputFormatTests` 295 → 321、`LiveTextTests` 367 → 377（含批次 B 的 TOCTOU 3 项）、`ShelfStoreTests` 291 → 296；全量 98 组 / 13423 → 13481 项（并入 main 与批次 B 合并后 98 组 / 13568 项），`bash scripts/test.sh --check-docs` 全绿。`docs/TESTING.md` 同步。未实机（禁 GUI）：DocumentEditFlowController / RecordingFlowController+Preview 的异步 UI 收尾路径只编译 + 逻辑层验证，无真机拖拽 / 保存操作验证。

### 修复（静态扫描批次 B：热键暂停恢复与回滚提示、摄像头会话串行化、贴图方向键余量、选字请求 fd、录帧面板定时器）

- **背景**：用户对两轮只读静态扫描（技能向 / 工具向，main 23b0c97）说「都改」；本批负责健壮性 / 并发 / 安全细节（批次 B，另一批 A 负责输出回滚 / 启动清理 / 主线程 I/O / release.sh / xcproj 等）。
- **贴图方向键余量（B4）**：`PinMoveAccumulator.reset()` 之前全仓无调用——鼠标拖动 / 四角缩放 / 滚轮缩放 / 旋转翻转 / 换屏 clamp / 移动弹层拖动柄都会把窗口整点重设，残留的半格余量让下一次方向键一步多移 1pt。现在 `PinWindowController.geometryDidChange()`、`replaceImage`、⌥ 拖动、胶囊拖动柄都 reset 余量；方向键自己的 `moveWindow` 仍走累加器（连续两次 ↑ 才凑 1pt 的语义保持）。单测 `PinControlTests` +6。
- **ui-helper 暂停期间退出导致全局热键永久停用（R1）**：新增纯状态机 `HotKeySuspensionState`（`Domain/HotKeyApply.swift`）——helper 录新快捷键时 `setHotKeysSuspended(true/false)` 只在状态真正变化时 suspend / register（不重复注册不自撞）；helper 在暂停期间崩溃 / 被杀时 `AppDelegate+UIHelper.onExit` 调 `recoverHotKeysAfterUIHelperExit()` 自动恢复全部 10 个热键并记日志；没在录时退出返回 `.none`，正常退出路径不变。单测覆盖暂停→退出→恢复→再次暂停/恢复全序列。
- **热键回滚注册结果不再被 `_ =` 忽略（R2）**：`HotKeyApply.Outcome` 记 `rollbackResult` / `rollbackFailed`；`HotKeyCenter.update` 返回完整 Outcome 并在回滚失败时记错误日志；`HotKeySchemeApply.Outcome` 记 `rollbackFailedSlots` + `rollbackFailureDetail`（列出未恢复槽位与旧键）。失败时状态带上 `rollbackFailed`：主进程 `HotKeyApply.failureMessage(for:rollbackFailed:)` 改说「原快捷键也未能重新注册，请重启 tShot 或重设」，`UIHelperReply` / `UIHelperMessage` 线上新增可选 `rollbackFailed`；设置页单槽改键原样显示回滚失败文案（不再谎称已恢复），方案切换失败弹窗追加「原快捷键未能恢复」清单。新增 2 条文案 → 9 份 `L10nCatalog*` 1114 → 1116 条。
- **HotKeyCenter 回调校验 signature**：Carbon `kEventHotKeyPressed` 回调改走 `HotKeyEventMatch.matches(signature:id:expectedSignature:expectedID:)`（signature + id 都一致才认领，防其它来源 / 同 id 热键事件串号）；单测覆盖同签名不同 id、同 id 不同签名。
- **摄像头并发 / 竞态（R2 工具向）**：新增纯逻辑 `CameraCaptureLifecycle` 状态机（idle / starting / running / failed）；`AVCaptureCameraCapture` 的生命周期驱动它，并把全部 `AVCaptureSession` 变更（配置、`startRunning`、`stopRunning`、teardown、观察者注册/摘除）串到专用串行队列 `sessionQueue`，`stop()` 与运行期失败收尾不再并发拆同一个会话、teardown 仅一次；观察者在 `startRunning` 之前注册，`startRunning` 返回后统一判定——启动期间到达的失败由 `start()` 抛出（降级照旧），运行中失败只回调一次 `onFailure`，不再出现「onFailure 已发但 start 返回成功」。不改 #111 的无摄像头 / 不可用优雅降级行为。单测 `RecordingTests` +26。
- **选字请求校验—使用 TOCTOU**：`LiveTextRequestFiles.openValidatedRequest(atPath:)` 现在校验时 `open` 工作目录（O_NOFOLLOW|O_DIRECTORY）+ `openat` 打开请求与输入文件（O_NOFOLLOW）并保留已 fstat 校验的输入 fd；`ValidatedLiveTextRequest.loadImage()` 直接用同一个 fd（rgba 走 mmap，png 用 pread 读入交 ImageIO）——校验后路径被换成符号链接 / 别的文件也读不到它。唯一调用方 `LiveTextHelper.swift` 改两行接新 API。单测 `LiveTextTests` 新增 TOCTOU 场景（校验后把 input.rgba 换符号链接 → 仍读原 fd；重新校验被 O_NOFOLLOW 拒）。
- **RecordingFramePanel 定时器兜底**：补 `deinit { stopTimers() }`，调用方漏 `close()` 直接释放时也 invalidate `flashTimer` / `hideTimer`。
- **测试**：`PinControlTests` 1128 → 1134、`HotKeySchemeTests` 271 → 282、`HotKeyRecordingTests`（互斥 42 + 回滚 45 → 82）合计 87 → 124、`RecordingTests` 285 → 311、`LiveTextTests` 367 → 377（含批次 A 的 B2 7 项）、`UIHelperTests` 138 → 141、`L10nTooltipTests` 178 → 179；全量 98 组 / 13423 → 13510 项（并入 main 与批次 A 合并后 98 组 / 13568 项），`bash scripts/test.sh --check-docs` 全绿；Debug `xcodebuild build` 通过。未做真机 / 不启动 GUI（热键注册、真实摄像头 AVFoundation、面板释放等 GUI 行为只编译 + 纯逻辑单测覆盖）。

## [1.0.84] - 2026-12-30

### 修复（勾选摄像头画中画但本机没有 / 摄像头不可用时：录屏照常继续，不再静默丢画中画或白弹权限）

- **背景**：用户反馈「摄像头、录音、光标、标注、按键全开，本机没有/不可用摄像头」时担心录屏失败。查代码：录屏选项里摄像头只有一个开关 `showsCamera`（没有设备选择，也没存 deviceID）；`ScreenRecorder.start` 把摄像头当可选叠加层——启动失败只记 `cameraFailure` 继续录；但此前**完全没有提示**（`cameraStartFailureDescription` 没接到任何 UI），而且 `resolveCameraOption` 先看权限不看设备：本机没摄像头时若权限是未询问仍会 `requestAccess` 弹系统摄像头授权框，拒绝/受限时还会弹「没有摄像头权限」引导去系统设置的阻塞弹窗。录制中摄像头被拔掉 / 会话运行出错（`AVCaptureDeviceWasDisconnected` / `AVCaptureSessionRuntimeError`）无人观察，画中画会停在最后一帧冻结烧进视频直到停录。
- **纯决策**（新增 `Capabilities/Recording/CameraPolicy.swift`）：`CameraRecordingPolicy.action(showsCamera:cameraAvailable:authorization:)` → `skip`（选项关）/ `skipNoCameraNotice`（没摄像头：先于权限判断，不请求权限）/ `capture` / `requestAccess` / `skipPermissionAlert`；`effectiveShowsCamera`。
- **流程层**（`Flows/RecordingFlowController.swift` + `+Alerts.swift`）：`resolveCameraOption` 改走策略，设备探测 `RecordingCameraProbe.isCameraAvailable()`（`AVCaptureDevice.default(for: .video)` 与内置广角，与采集挑设备顺序一致）；本机没摄像头时本次 `showsCamera=false` 继续录、不调 `requestAccess`，并在开始前用 `AutomationToastPresenter`（顶部居中 2.5 秒、不吃鼠标、不抢焦点）轻提示一次（整个进程只提示一次）；权限拒绝/受限仍走原提示；停录成功后若本次录制有摄像头降级原因（启动失败或录制中断开）再轻提示一次「摄像头不可用，本次录制未包含画中画：原因」（停录后提示，不会被录进画面）。
- **采集层**（`Capabilities/Recording/CameraCapture.swift`）：`CameraCapturing` 新增 `onFailure: ((String) -> Void)?`；`AVCaptureCameraCapture.start()` 注册 `AVCaptureDevice.wasDisconnectedNotification`（设备）与 `AVCaptureSession.runtimeErrorNotification`（会话），触发时只处理一次：摘观察者、在采集队列停会话并拆输入输出、主线程回调 `onFailure("摄像头已断开连接或不可用")`；`stop()` 摘观察者。新增 `RecordingCameraProbe`（设备可用性 + 权限状态映射）。
- **录屏主体 / IPC**（`Capabilities/Recording/ScreenRecorder.swift`、`RecordHelperMessages.swift`、`RecordHelper.swift`、`UI/RecordHelperClient.swift`）：`ScreenRecorder` 接 `onFailure` → 记 `cameraFailure`、清 `overlay.clearCameraFrame()`（不冻结旧帧）、录制继续，新增 `onCameraFailure` 回调；`RecordHelperMessage.Event` 新增 `cameraFailure` 事件，helper 把原因发给主进程，`RecordHelperSessionState.recordCameraFailure` 仅录制中记录且保留第一条；主进程 `cameraStartFailureDescription` 同时覆盖启动失败与录制中断开。启动失败仍走原降级（停掉失败摄像头、`cameraFailure` 记录），`makeCamera == nil` 同样只降级。光标 / 实时标注 / 按键显示：光标是 `SCStreamConfiguration.showsCursor` 无失败分支；实时标注 / 按键监听在录制真正开始后才由主进程向 helper 发命令拉起、非抛出，失败只少对应叠加，均不拖挂录制；麦克风仍是独立降级；系统声音 / 抓屏流 / 写入器失败才会整次失败（原有错误弹窗）。
- **本地化**：新增 3 条文案（无摄像头轻提示 / 摄像头不可用含原因 / 已断开连接或不可用）→ 9 份 `L10nCatalog*` 1111 → 1114 条（每语言），`L10nTooltipTests` / `DestructiveStyleTests` / `ExportDecorationTests` 计数同步。
- **测试**：`RecordingTests` 251 → 285（`CameraRecordingPolicy` 全矩阵、`ScreenRecorder` 摄像头 `cameraUnavailable` / `cameraFailed` / 未接线三种启动失败在光标+标注+按键+摄像头全开时录制照常并写入帧、录制中断开清帧继续 + `onCameraFailure` 只通知一次 + 二次上报忽略 + 停止收尾）；`RecordHelperTests` 251 → 260（`cameraFailure` 事件状态机与线协议往返）。全量 98 组 / 13380 → 13423 项，`bash scripts/test.sh --check-docs` 全绿；Debug `xcodebuild` BUILD SUCCEEDED。未做真机验证（无摄像头设备 / 拔摄像头中途断开需真机或虚拟摄像头）。

## [1.0.83] - 2026-12-30

### 改进（内置更新器换成独立 SwiftPM 包 AppUpdater：GitHub URL 依赖，保留 tShot 配置 / 行为 / 9 语言文案）

- **背景**：更新器抽成独立仓库 [AppUpdater](https://github.com/gabinlin1990/AppUpdater)（Apache-2.0，零第三方依赖，tag `v0.1.0` @ `a6d0a66`；tRequest 已接入），本仓库的内置更新器实现删掉、改为依赖这个包，发版时一起带上。
- **工程依赖**：`tShot.xcodeproj/project.xcproj`（Xcode 27 新 JSON 格式）顶层加 `"packages"`：`kind: remote`、`repository: https://github.com/gabinlin1990/AppUpdater.git`、`version: { "up-to-next-major-version": "0.1.0" }`；`tShot` target 的 `package-product-members` 把 `AppUpdaterCore` / `AppUpdaterUI` 链接进 `frameworks` 阶段；`tShot.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` 入库锁定 0.1.0（`a6d0a6681bdf7e15910e00c1622edb80615dd6e8`）。
- **tShot 侧只留配置 / 文案 / 接线**：
  - `Domain/UpdateConfig.swift`：宿主配置纯值 —— appName `tShot`、bundle id `io.github.gabinlin1990.tshot`、签名域标签 `tShot-appcast-v1`、原 appcast 公钥（`ismfqPviw/…UzM=`，与已有 `build/release/appcast.json` 可验签）、Team `47P7D42GZW`、更新源 GitHub `gabinlin1990/tShot` + Gitee 镜像 `gabinlin/tShop`、UserDefaults 键沿用 `tShot.update.*`（`preferences.v1` / `lastCheckedAt` / `installFolderBookmark`，老用户设置不丢）、启动后 1.5 秒延迟、DEBUG 覆盖键 `TSHOTAppcastURL` / `TSHOTReleasesPageURL`。
  - `Domain/UpdateTexts.swift` + `App/UpdateSupport.swift`：更新 UI 的 62 条文案保留（中文, English）模板，构造配置时用 `L10n.t` 按当前生效语言解析后填进包的 `UpdaterStrings` —— 繁體 / 日 / 韓 / 法 / 德 / 西 / 葡 / 意 / 俄 9 语言继续走 `L10nCatalog`（不缺语言）；含 `tShot` 名字的整句保留原文。`UpdateSupport` 持有 `UpdaterController`（语言切换后下次取用且空闲时按新语言重建），菜单「检查更新…」/ 设置页更新区 / ui-helper 转发 / 启动延迟自动检查都走它；DEBUG 保留 ad-hoc 安装 + 回环 appcast 覆盖，Release 保持 fail-closed。
  - 设置页「自动检查并提醒更新」开关读写包里的 `UpdatePreferencesStore`（键不变）；单实例守卫改用包里的 `UpdateInstaller.otherInstancePIDs`。
- **删掉被包取代的旧实现 / 旧单测**：`Domain/{UpdateFeed,UpdateInstall,UpdateNotesFormatter,UpdatePreferencesStore,UpdateProgress,UpdateSources,SemVer}.swift`、`Flows/{UpdateController,UpdateCheckingHUD,UpdateFileDownload,UpdateProgressPanelController}.swift`、`UI/UpdateNotesPanel.swift`、`Tests/Domain/UpdateTests.swift`（419 项，逻辑已由包的 69 个 XCTest 覆盖）；新增 `Tests/Domain/UpdateSupportTests.swift`（62 项：配置 / 公钥 / 源 / 键名 / 与 `make-release.sh` `release.conf` xcodeproj `Package.resolved` 一致 / `UpdateSupport` 接线与 `#if DEBUG` 边界 / 9 语言文案覆盖）；fuzz 的 store 探针去掉已搬进包的 `UpdatePreferencesStore`（15 → 14）。全量 97 组 / 13144 项。
- **脚本 / 文档**：`scripts/test.sh` 的 typecheck 需要包模块 —— 首次 / 依赖变化时用 `xcodebuild -resolvePackageDependencies` 解析到 `build/.build-tests/spm` 再编出 `AppUpdaterCore` / `AppUpdaterUI` 模块（之后走缓存，离线可用）；`make-release.sh` 的公钥提示改指 `UpdateConfig.swift`；`docs/{RELEASE,TESTING,ARCHITECTURE,DEVELOPMENT}.md`、`AGENTS.md` 同步更新。

### 改进（删除 / 清空 / 丢弃 / 重置类破坏性操作统一危险红样式 + 批量清空补确认）

- **背景**：用户反馈「只要是删除类的按钮，不应该和普通按钮看着没啥区别吧（全部啊）」——此前历史窗 / 暂存右键「删除」、状态栏「清空暂存」、水印「删除条目」、设置「删除」方案 / 「恢复默认工具样式」/「全部恢复默认」、录屏预览「丢弃」/「剪掉此段」、实时标注「清空」都和普通按钮 / 菜单项一样（或只有普通灰字），批量清空暂存还点一下就直接删光。
- **危险色 token（`Domain/PanelStyle.swift` → `Palette`）**：新增 `dangerColor` / `dangerFillColor` / `dangerHoverFillColor` / `dangerPressedFillColor` / `dangerBorderColor` 与 `fillDangerButton` 统一绘制、`destructiveInkColor` 动态色（菜单 / 按钮 attributedTitle 随外观与增强对比度解析）。浅色深红字 `#9B1C15`（暖白底 7.7:1）、深色亮红字 `#FF8A80`（冷灰蓝黑底 7.5:1）；红底常态 / 悬停 / 按下逐档加浓（浅 0.10 → 0.18 → 0.26、深 0.14 → 0.22 → 0.30；HC / RT 各加一档、HC 描边更粗更实）；8 种深浅 × 增强对比度 × 降低透明度组合下危险字对面板底与三档红底对比度均 ≥ 4.5:1；危险按钮始终是红字 / 红底轻量样式，不当主按钮 / 强调按钮。
- **标准按钮 / 菜单项统一**（新增 `UI/DestructiveUI.swift`）：标准 `NSButton`（危险红字 attributedTitle + contentTintColor，不动默认按钮 / 回车键）；`NSMenuItem` 用危险色 attributedTitle 标红。已接入：状态栏「最近截图」每条子菜单「删除」与底部「清空暂存」、贴图菜单 / 右键菜单「全部关闭」、历史窗右键「删除」（`Delete` 键同路径）、水印面板「删除条目」（放行末并与「存为库条目…」留间距）、设置「删除」快捷键方案 /「恢复默认工具样式」/「全部恢复默认」、录屏预览「丢弃」/「剪掉此段」、实时标注工具条「清空」（危险红底 + 描边，悬停加浓）。
- **确认框统一**（新增 `Domain/DestructiveAction.swift` + `AlertPresentation.runDestructiveConfirmation`）：取消在前 = 默认 / 回车 / Esc，危险按钮在后并设 `hasDestructiveAction`（系统红色）。已有确认的「删除水印库条目」（原危险按钮是首个默认，已改为取消默认）、「删除快捷键方案」接入统一配置；新增确认：**清空暂存**（点名张数 + 永久删除 + 无法撤销，菜单点一下不再直接清空）、**清空录屏全部标注**、**恢复默认工具样式**、**全部恢复默认（工具区快捷键）**。批量不可逆动作才补弹窗，单条删除（历史 / 暂存 / 水印）与预览「丢弃」保持一步完成（预览窗本身是保存前的确认环节、Esc 仍是快速丢弃），不额外加打扰。
- **取舍（故意不改红的）**：贴图「关闭（⌘W / × / Esc）」、OCR / 历史 / 水印「关闭 / 完成」、长截图「取消」、OCR 两段式「取消」、录制选区「取消录制」等属于普通关闭 / 取消，不标红；贴图「隐藏全部」（可再显示）、「取消全部穿透」、撤销类不标红。单项可重设的「恢复默认」（单个全局热键 / 选区快捷键 / 保存目录）保持普通按钮（不丢文件、可立刻重录 / 重选），仅批量不可逆的重置标危险并加确认。贴图「全部关闭」按批量破坏性强动作标红（菜单项红字 + 「全部贴图」子菜单内），但未加模态确认（贴图本体不删文件、暂存来源可从历史重新贴出，避免 ⇧⌘W 频繁弹窗；如需可再补）。
- **本地化**：新增 9 条确认文案 → 9 份 `L10nCatalog*` 1102 → 1111 条（每语言）。`docs/TESTING.md` 同步；新增 `Tests/Domain/DestructiveStyleTests.swift` 204 项（色板 token 与 8 组合对比度、`fillDangerButton` 绘制冒烟、6 种确认框按钮角色 / 顺序 / 文案、按钮与菜单危险样式、贴图菜单危险标记、9 语言新文案）。不涉及真机 / `/Applications` / 更新器文件。

### 修复（热键冲突 / 失败提示按真实原因 + 「去改键」把焦点落到录制框 + 冲突框处数 = 去重后清单行数）

- **背景**（真机验收 #104 的三个小问题）：① 方案切换失败弹窗一律写「可能被其他 App 占用」，其实是方案内两个槽位同键被 tShot 自己占着（Carbon 返回 -9878）；② 点「去改键」后若激活失败回滚，不会把焦点落到该槽位的录制框；③ 冲突确认框的处数容易和去重后的清单行数对不上（一对重复只列一行）。
- **失败原因归类（`Domain/HotKeyConflict.swift`）**：新增 `failureIssue` / `failureReason` / `changeFailureMessage` / `schemeSwitchFailureMessage`——按目标整套绑定依次判定：键位不合规 → 与同方案某槽位撞键（点名撞了哪个，如「与『全屏截图』冲突」）→ macOS 系统保留 → 都没有才归为 Carbon 注册被拒「可能被其他 App 占用」。设置页单槽改键失败（录制框红字 / 恢复默认失败）与整套方案切换失败弹窗都改走这套文案；主进程 `HotKeyApply.failureMessage` 只保留「注册被拒」这一层回退。
- **「去改键」聚焦**：`HotKeySchemeApply.editFocusSlot`（失败 → 失败槽位；成功有冲突 → 目标方案第一个冲突槽位；无冲突 → nil）+ 设置页 `focusHotKeyRecorder(slot:)`（`makeKeyAndOrderFront` + `scrollToVisible` + `makeFirstResponder`）；录制框成为第一响应者时画强调色边框（`HotKeyRecorderView`）。方案切换失败弹窗关掉后也会聚焦失败槽位。
- **冲突确认框口径统一**：`HotKeyConflict.confirmationSummary(for:)` 返回 `(count = 去重后清单行数, lines)`，切换方案（标题「切换「%@」前发现 %@ 处冲突」）与保存方案（「当前快捷键有 %@ 处冲突，仍要保存为方案？」）两个确认框的 N 都取它，保持 N = 清单行数。
- **本地化**：改 3 条既有模板（切换冲突标题加处数、方案切换失败 / 单槽改键失败的固定原因改 `%@`），9 份 `L10nCatalog*` 条数仍为 1111 / 语言。测试：`HotKeySchemeTests` 239 → 271 项（新增失败原因四类、中英文案、去重计数、`editFocusSlot`）；`L10nTooltipTests` 快捷键方案文案列表改用新模板。全量 98 组 / 13380 项。

### 修复（沙盒下「另存为…」弹「保存失败：无法创建临时文件」：写文件不再在目标同目录建兄弟临时文件）

- **现象**（#99 真机验收发现）：贴图右键 / ⌘S「另存为…」→ 保存到桌面（NSSavePanel 默认目录）→ 弹「保存失败：保存文件失败：无法创建临时文件。」，桌面无文件。只是保存面板选中的是「单个文件 URL」授权时必然触发，所有走 `ScreenshotOutput.write` 的另存路径都受影响（贴图另存、状态栏「最近截图」暂存条目的保存、截图画布「保存」、长截图「保存」、文档编辑「保存」/ 贴图保存）。
- **根因**：`ScreenshotOutput.write` 旧实现先在同一目录建兄弟临时文件 `.tshot-write-<uuid>.tmp`（`open(O_EXCL)`）再用 `moveItem` / `replaceItemAt` 换到目标。App Sandbox（`user-selected` 单文件授权）只授予保存面板选中那一个文件 URL 的写权限，在同目录新建兄弟文件被拒 → `createPrivateTemporaryFile` 返回 false → 抛「无法创建临时文件。」。
- **修复**：`write` 改成「容器临时目录编码 + 直接写目标 URL」，两步都不在目标目录建兄弟文件：
  1. 用 ImageIO 把整张图编码到 `FileManager.default.temporaryDirectory`（App 容器 tmp，始终可写）的 `tshot-write-<uuid>.tmp`（仍 0600 独占 `O_EXCL|O_NOFOLLOW` 预建，编码缓冲不经过进程堆、不分整幅到内存 `Data`）；
  2. `installDirect` 把暂存文件直接流式写入目标 URL 本身（`open(O_WRONLY|O_CREAT|O_TRUNC)`，新文件 0600，覆盖时保留原权限），256KB 分块 `write` 循环（处理短写 / EINTR），失败抛 `OutputError.writeFailed`。
  - 失败清理与回滚：目标原本不存在 → 删掉写了一半的目标；目标已存在 → 先把原文件备份到容器临时目录，写/截断失败时把原文件还原回去（还原也失败时至少删掉半成品）；连旧文件备份不了就直接拒绝写入、不碰旧文件；目标是目录时直接抛错不删目录。暂存 / 备份文件都在 `defer` 里删掉。
  - 受影响路径统一走这一条安全写法（`write` 签名不变）：`PinWindowController.saveImage`、`AppDelegate+Menu.shelfSave`、`CaptureOutputWork.writeImage`（截图 / 长截图另存）、`DocumentEditFlowController`（保存 / 贴图保存）、`autoSave`、`LongCaptureHelper.handleExport`（私有工作目录，照常可用）。编码仍只用 ImageIO、装饰（`ExportDecorator.decorate`）在调用方、格式 / 质量参数不变。
  - 未改：`RecordingOutput.install` 在「覆盖已存在目标」时同样会在目标同目录建 `.tshot-replace-*.tmp`（同类沙盒隐患，录屏另存到已存在文件时可能同样被拒），本轮只修 `ScreenshotOutput.write`，录屏那条另行处理。
- **测试**：`Tests/Domain/OutputTests.swift` 15 → 24 项：新增新建 0600 + 内容 = `pngData`、成功 / 覆盖后目标目录只有成品无兄弟临时文件、**沙盒单文件授权模拟**（目标目录 0555 禁建任何文件、只允许改已存在目标文件本身 → 写入仍成功且目录无新增文件；对照探针确认该目录里建兄弟文件会被拒）、覆盖已存在目标、目标不可写（0444）抛 `writeFailed` 且旧文件原样保留、目标是目录抛错且不删目录、容器临时目录不残留 `tshot-write-*` / `tshot-backup-*`；全量 96 组 / 13200 项，`bash scripts/test.sh --check-docs` 通过。不涉及新文案（9 份 `L10nCatalog*` 条数不变；`无法创建临时文件` 这条文案改为仅用于容器临时目录不可写的兜底）。
- **真机复测（沙盒 Release 带测试钩子，仓外源码副本构建后临时装入 `/Applications`、测完已还原 v1.0.82）**：#99 复现路径——`tshot://pin-latest`（剪贴板 PNG）建贴图（`--pin-helper`）→ 贴图窗口 ⌘S 弹「保存贴图」面板（默认位置「桌面」）→ 点「保存」→ 桌面出现 `tShot 2026-12-30 15.33.25.png`（107209 B、权限 0600、PNG 591×387、与源图逐字节一致），面板关闭后无「保存失败」弹窗。其余另存入口（截图画布 / 长截图 / 文档编辑 / 状态栏「最近截图」暂存保存 / 覆盖已存在文件）未逐一真机复测——它们与贴图另存共用 `ScreenshotOutput.write` 这一条写法，覆盖 / 失败回滚由单测覆盖。不 push、不合 main。

### 改进（默认全局快捷键从三键改成两键 ⌃ + 字母；设置页新增快捷键方案：轻快两键 / 稳妥三键 + 我的方案 + 冲突体检）

- **背景**：旧默认是 ⌥⌘ 三键一套，用户觉得不如 iShot 的两键顺手。查证本机 `/Applications/iShot.app`（v3.0.0，`Contents/Resources/DefaultPreferences.plist` → `dicOfShortCutKeyOver15`，modifierFlags `262144` = ⌃ Control，与 macOS 15+ 行为一致；容器内用户偏好受 TCC 读不了，以应用自带默认表为准）：iShot 3.0.0 默认 **区域截图 ⌃A、录屏 ⌃W、OCR ⌃O**（另：窗口截图 ⌃Z、快速截图 ⌃Q、上次区域 ⌃X、截图翻译 ⌃T、隐藏/显示全部贴图 ⌃H、打开贴图库 ⌃F、暂停录屏 ⌃P、带壳截图 ⌃R、延时截图 ⌃D、录音 ⌃E、粘贴贴图 ⌃S、标注 ⌃B、预设区域 ⌃G）。iShot 没有长截图的全局热键（长截图在标注工具条里），tShot 也没有长截图槽位，故不涉及；tShot 的「截图 / 录屏 / OCR」直接对齐 iShot 的 ⌃A / ⌃W / ⌃O，其余自选。
- **前后默认键位对照（新默认 = 内置方案「轻快两键」）**：

  | 槽位 | 旧默认（稳妥三键 / 旧版默认） | 新默认（轻快两键） | 说明 |
  |---|---|---|---|
  | 截图 capture | ⌥⌘A | **⌃A** | 对齐 iShot 区域截图 ⌃A |
  | 全屏截图 fullScreen | ⌥⌘F | **⌃F** | full |
  | 窗口截图 window | ⌥⌘W | **⌃N** | ⌃W 让给录屏对齐 iShot |
  | 录屏 recording | ⌥⌘R | **⌃W** | 对齐 iShot 录屏 ⌃W |
  | 全屏录屏 fullScreenRecording | ⌥⇧⌘R | **⌃V** | 自选（不碰系统保留） |
  | 窗口录屏 windowRecording | ⌥⇧⌘W | **⌃Y** | 自选（不碰系统保留） |
  | 贴图 pin | ⌥⌘P | **⌃P** | pin |
  | 历史截图 history | ⌥⌘H | **⌃H** | history |
  | OCR ocr | ⌥⌘O | **⌃O** | 对齐 iShot OCR ⌃O |
  | 取色 colorPicker | ⌥⌘C | **⌃L** | ⌃C 留给终端中断 |

  自选键避开 macOS 保留/强占（⌘Space、⌃Space、⌃1–9、⌃方向键、⌘⇧3/4/5、⌥⌘Esc、⌃⌘Q、⌃F1–F8 等黑名单）与终端 readline 高危键（⌃C/D/Z/A/E/K/W/U/S/R；对齐 iShot 的 ⌃A/⌃W/⌃O 是刻意例外）。批量动作（全部关闭 ⇧⌘W、隐藏全部贴图 ⌃H）与 App 内 / 贴图 / OCR 面板快捷键未动。
- **方案模型**（新增 `Domain/HotKeyScheme.swift`）：`HotKeyScheme`（id / name / isBuiltIn / `[HotKeySlot: HotKeyConfig]`，JSON 编解码用槽位 rawValue 作键）；内置 2 套预设 `HotKeySchemePreset`：**轻快两键**（`preset.twoKey`，新默认）与 **稳妥三键**（`preset.threeKey`，旧 ⌥⌘ 一套，保留在 `HotKeyConfig.legacy*DefaultValue` / `HotKeySlot.legacyDefaultConfig`）；内置不可删、不可改名，永远由代码生成。用户方案存 `tShot.hotKey.scheme.userList`（JSON），当前方案 id 存 `tShot.hotKey.scheme.active`，迁移版本存 `tShot.hotKey.scheme.migrationVersion`；十个槽位存量键（`tShot.hotKey.*.keyCode/modifiers`）仍是当前生效值的唯一落盘处。
- **旧版迁移**（`HotKeySchemeStore.migrateIfNeeded`，在 `HotKeyConfig.load` 首次读取时跑一次）：存量值里没有任何「合法且 ≠ 旧默认」的自定义 → 视为没改过：清掉等于旧默认的存量值，当前方案 = 轻快两键（10 个槽位读到新两键默认）；有任何自定义 → 新建 / 更新「我的快捷键」方案（`user.mine`，名字按当时语言 `L10n.t("我的快捷键","My Shortcuts")`）= 两键默认打底 + 旧自定义值，并写回十个槽位、当前方案切到它。旧自定义原样保留，新默认槽位不残留旧三键值；不合规存量值（无修饰键等）忽略并回落到两键默认。
- **设置页「快捷键」**（`UI/SettingsWindowController+HotKeyScheme.swift` + `+Pages.swift` + `HotKeyRecorderView.showConflict`）：页顶新增「快捷键方案」分区——方案下拉（内置 2 套 + 用户方案，显示名内置走 L10n、用户存名字）+ 一行按钮「存为我的方案…」（NSAlert 输入名字：空名 / 重名提示后重填）/「重命名…」/「删除」（确认框，删当前方案先切回轻快两键再删）+ 说明小字；内置方案下重命名 / 删除禁用。手动录制新键或单槽「恢复默认」成功即记入方案状态：当前是用户方案 → 原地更新该槽；当前是内置方案 → 改回原值不动，否则把「内置方案 + 这次改动」收进「我的快捷键」并切过去（已有则整份替换）。单槽「恢复默认」目标 = 当前内置方案的原值（用户方案时 = 轻快两键默认）。
- **冲突检测**（`HotKeyConflict.issues(in:probe:)` + `HotKeyIssue` + `HotKeyConflict.systemReservedCombos` 黑名单 + `HotKeyRegistrationProbe`）：①方案内重复（两个槽位各报一条、互相指向）；②macOS 保留黑名单（⌘Space 聚焦 / ⌃⌘Space 表情 / ⌃Space 输入法 / ⌘⇥ / ⌥⌘Esc / ⌃⌘Q / ⇧⌘Q / ⌃⌘F / ⌘⇧3·4·5·6 / ⌃1–9 / ⌃←→↑↓ / ⌃F1–F8，共 36 条）；③Carbon 注册探测：`RegisterEventHotKey` 以独立 id（0xFFFE）临时注册、立刻 `UnregisterEventHotKey`（不保留热键），返回非 noErr 标「可能被其他 App 占用」（OSStatus 写入 issue；Carbon 对别的 App 已注册的组合不一定报错，所以探测只是提示，真正注册失败仍由 `HotKeyApply` 回滚拦下）；④配置不合规。切换方案前有冲突 → 弹警告清单（「槽位 键位 — 原因」如「录屏 ⌃W — 与「全屏录屏」冲突」）让用户选 **取消（默认）/ 仍要切换 / 去改键**（去改键 = 切换后聚焦第一个冲突录制框）；「存为我的方案…」前有冲突也先确认；设置页当前方案冲突行红边红字（`HotKeyRecorderView.showConflict`），文案短：「与「%@」冲突」/「macOS 系统保留」/「可能被其他 App 占用」/「键位不合规」。探测跳过与当前已生效键相同的组合（避免撞到自己误报）。
- **整套切换**（`HotKeySchemeApply`）：按槽位声明顺序逐槽调用现有注册流程，只注册真正不同的槽位；任一槽注册失败 → 倒序把已改过的槽位注册回原值（并落盘旧值）、弹「方案切换失败」提示、当前方案不变。
- **本地化**：新增 30 条文案（方案名「轻快两键 / 稳妥三键 / 我的快捷键」、方案 UI、冲突红字 / 清单、确认框与错误提示、方案说明）；有两处默认键位说明从旧值更新（OCR「默认 ⌥⌘O」→「默认 ⌃O」两条、取色「默认 ⌥⌘C」→「默认 ⌃L」一条）；9 份 `L10nCatalog*` 1071 → 1101 条（每语言）。
- **测试**：新增 `Tests/Domain/HotKeySchemeTests.swift` 239 项（两套预设 / iShot 对齐 / 避开保留黑名单 / 冲突体检内部重复·系统保留·探测被拒·无冲突 / 方案存取与用户方案增删改 / 手动改键自动进「我的快捷键」/ 旧默认→两键与旧自定义保留的迁移·幂等·不合规·已存在合并 / 整套切换与失败回滚）；`HotKeyConfigTests` 71 → 106 项（新两键默认 10 槽、旧 `legacy*` 常量、仅 ⌃ 修饰键）；`L10nTooltipTests` 175 → 177 项（每语言 1101 条、方案 30 条新文案 9 语言、旧 ⌥⌘O/⌥⌘C key 已不存在）；`ExportDecorationTests` 译文条数同步 1101；`TestBed.resetSharedTestDefaults` 顺手清方案键；新文件已登记 `scripts/test.sh` / `Tests/Support/main.swift` / `Tests/Support/tShotHarnessTests.swift` / `tShot.xcodeproj/project.xcproj`。全量 97 组 / 13467 项，`bash scripts/test.sh --check-docs` 通过。
- **文档**：`README.md` / `README.en.md` 快捷键表与流程换成新默认并注明两套方案；`docs/FEATURES.md` 快捷键段补方案 / 冲突体检；`docs/USAGE.md` 换热键段改写；`docs/ARCHITECTURE.md` 模块索引补 `HotKeyScheme`；`docs/TESTING.md` 计数与条目；`docs/SANDBOX.md`、`docs/images/overview.svg` 里的键位符号同步。
- **未验证（按要求不做真机、不抢屏、不碰 `/Applications`、不合 main、不 push）**：真机实际注册并按 ⌃A/⌃W/⌃O 等触发、与运行中 iShot 同装时的抢键表现（两套默认在 ⌃A/⌃W/⌃O 上重叠，是有意对齐的结果）、设置页「快捷键方案」区的实际排版/观感（下拉 + 三按钮行 + 说明在 640 宽下是否拥挤、9 语言长文案是否截断）、NSAlert 输入框 / 确认框在 ui-helper 里的实际弹出与键盘焦点、红边提示在浅色 / 深色 / 增强对比度下的可读性、Carbon 探测对真实被占用组合是否有返回码（需真机验证；若不报错则「可能被占用」只在真注册失败时兜底）。

### 修复（录屏「另存到已存在文件」在沙盒下会失败：不再在目标同目录建 `.tshot-replace-*.tmp`；并清理容器临时目录的陈旧暂存 / 备份）

- **根因**（与 #100 贴图 ⌘S / 截图另存同一类）：`RecordingOutput.install` 覆盖已存在目标时，先把源临时录像 `moveItem` 到目标同目录的 `.tshot-replace-<uuid>.tmp`，再 `replaceItemAt` 换掉目标。App Sandbox 下 NSSavePanel（user-selected 单文件授权）只授予「选中的这一个文件 URL」的写权限，同目录里新建兄弟文件 / rename 都被拒 → 录屏预览「另存 / 保存到已有文件」时保存失败（目标不存在时是直接 `moveItem`，不受影响）。
- **修复**（`tShot/Domain/RecordingOutput.swift` `install`，注入参数 `replaceItem:` 换成 `chunkWriter:`）：
  - 目标不存在：仍直接 `moveItem` 落盘；
  - 目标已存在：先把原文件 `copyItem` 到**容器临时目录** `tshot-replace-backup-<uuid>.tmp`（App 容器 tmp 始终可写，与目标目录授权无关；备份不了就直接抛错、不碰旧文件），再 `open(目标, O_WRONLY|O_CREAT|O_TRUNC, 0600)` 直接**原地流式覆写目标 URL 本身**（256KB 一块、`Darwin.write` 处理短写 / `EINTR`，不把整段录像读进内存），成功后把目标权限收口 0600 并删源临时文件；
  - 失败回滚：打开失败（权限不足 / 目标是目录 / 父目录不存在）时目标还没被改过；写到一半 / close 失败 → 删掉半成品目标、把容器备份 `moveItem` 搬回原位还原旧文件；连还原都失败 → 保留备份并把真实路径带进错误文案（新增 L10n 1 条「还原原文件失败（%@），原文件备份保留在：%@」，9 份 `L10nCatalog*` 1071 → 1072 条）。所有正常 / 失败路径 `defer` 删备份与半成品；目标目录全程不出现任何临时文件；
  - 源临时录像全程只读、不移动：失败时仍原封不动留在 `result.url`，调用方「临时文件保留在 result.url」的提示继续属实（不再需要旧实现「staging 搬回 source」那套）。
  - `tShot/Flows/RecordingFlowController+Preview.swift` 仅更新 `promptSave` 注释；`RecordingOutput.save` 注释同步。不碰 `ScreenshotOutput.swift`（留给 #100 的 `fix/save-as-sandbox-tmp`）。
- **临时文件去哪 / 会不会堆积（新增陈旧清理）**：容器临时目录（沙盒下 `~/Library/Containers/io.github.gabinlin1990.tshot/Data/tmp/`，`FileManager.default.temporaryDirectory`）里本次 / #100 相关只有三种前缀：`tshot-write-<uuid>.tmp`（截图编码暂存，#100）、`tshot-backup-<uuid>.tmp`（截图覆盖旧文件备份，#100）、`tshot-replace-backup-<uuid>.tmp`（录屏覆盖旧文件备份，本改动）。都在一次写入期间短暂存在、正常 / 失败路径 `defer` 立刻删；只有强杀 / 崩溃 / 断电才残留（最坏 = 一份未删完的旧文件备份，≤ 被覆盖旧文件大小；或编码暂存 ≤ 成品大小）。新增 `PrivateTemporaryFiles`（`RecordingOutput.swift`，internal）：`prefixes = ["tshot-write-", "tshot-backup-", "tshot-replace-"]` + `cleanupStale(in:olderThan: 24h, now:)`，只删**普通文件**且 mtime 早于 `now - 24h`（新建 / 正在写的文件刚创建，不会被误删；目录 / 符号链接 / 其它前缀不动）。`AppDelegate.cleanupStaleTemporaryFiles()`（启动时）在原有录屏临时文件清理旁调用一次。
- **测试**：`OutputFormatTests` 271 → 295 项（覆盖已存在 + 0600、>256KB 多块流式、目标不存在 move、父目录不存在、**0555 目录模拟沙盒单文件授权**（对照探针写兄弟文件被拒 + 覆盖成功且目录无新增）、0444 不可写旧文件原样、写到一半失败回滚还原旧文件、备份 copyItem 失败不碰旧文件、还原 moveItem 失败保留备份且错误文案带路径、目标是目录不误删、目标目录 0 个 `.tshot-replace-*`、容器 tmp 0 个残留备份、`PrivateTemporaryFiles` 旧三前缀删 / 新建保留 / 其它不碰 / 目录不删 / 二次清理 0）；`L10nTooltipTests` 175 → 176 项（新文案 9 语言译文 + 2 占位符），`ExportDecorationTests` keyCount 1071 → 1072；全量 96 组 / 13216 项，`bash scripts/test.sh` 通过；Debug 构建 `** BUILD SUCCEEDED **`。
- **与 #100 分支的合并注意点**：本分支从 main `7429188` 开、未碰 `ScreenshotOutput.swift`；#100（`fix/save-as-sandbox-tmp`）改 `ScreenshotOutput.swift` + `OutputTests.swift` + 自己 CHANGELOG/TESTING 条目。两边仅在 `CHANGELOG.md` `[Unreleased]` 顶部与 `docs/TESTING.md` 总数行（13191 → 13200 / 13216）有文本冲突；`docs/TESTING.md` 的 `L10nTooltipTests` 175 与 keyCount 1071→1072 只在本分支动；`PrivateTemporaryFiles.cleanupStale()` 已在启动清理里调用，合并后 #100 的 `tshot-write-*` / `tshot-backup-*` 顺带被同一处清理覆盖（#100 无需再改）。
- **未真机验证**（按要求不做真机屏幕操作、不动 `/Applications`、不 push、不合 main）：真机录制一段 → 预览「保存」到已存在文件（NSSavePanel 覆盖）实际成功且旧文件被替换、无失败弹窗；取消 / 失败后旧文件完好；实际容器 tmp 里三种前缀在启动 24h 后被清。

### 改进（贴图窗口 1px 细边框改为独立开关「显示边框」，默认关）

- **问题**：贴图窗口表面的 1px 细描边原本只在「取消阴影」时自动出现（当兜底用），用户分不清看到的是边框还是系统阴影，也没法单独关掉。
- **修复**：新增独立开关 `borderOn`（`PinBorderStore` 持久化 `tShot.pin.border`，默认关，记住最后一张、新贴图沿用，与阴影互不牵连）；绘制只用 `PinBorder.isVisible(shadowOn:borderOn:)` 判断（只看边框开关），「取消阴影」不再自动补边框 → 阴影关 + 边框关就是纯无边框无阴影。右键菜单在阴影项下方新增并列项「显示边框 / 隐藏边框」（勾选当前状态，右列与「取消阴影（H）/恢复阴影（H）」一致）；胶囊条不加按钮；无新快捷键。
- **只改表面显示**：1px 边框画在 `PinView.draw`（视图覆盖层），不写入 `image` 像素；复制（`ScreenshotOutput.copyToPasteboardAsync(image)`）、保存（`ExportDecorator.decorate(image,…)`）、OCR / 标注 / 存暂存库（`writeTempPNG(image: controller.image)`）用的都仍是原图，边框与阴影开关都不改原图数据。
- **helper 协议**：新增 `border` 事件（`border: Bool?`）→ 主进程 `PinBorderStore.save`；`PinWindowController` 新增 `borderOn` / `toggleBorder()` / `setBorder(_:)` / `onBorderChanged`。
- 本地化：新增 2 条文案（显示边框 / 隐藏边框），9 份 `L10nCatalog*` 1069 → 1071 条（每语言）。
- 测试：`PinControlTests` 1065 → 1091 项（边框默认值 / 持久化 / clear、`PinBorder.isVisible` 四组合、右键菜单 14 项与顺序、显示 / 隐藏边框文案与 checked、中英文案、`border` 事件往返与 rawValue、旧 JSON 兼容）；`L10nTooltipTests` / `ExportDecorationTests` 译文条数同步 1071；全量 95 组 / 13136 项，`bash scripts/test.sh --check-docs` 通过。
- 未验证（按要求不做真机、不碰 /Applications、不抢屏、不 push、不合 main）#94 验收结束后真机复核：默认无边框、关阴影后确实无细边、开「显示边框」后有 1px 描边（深浅外观）、菜单勾选与持久化重启后仍生效。

### 修复（历史截图窗口的条目时间补上日期：原 `HH:mm:ss` 分不清哪天的截图）

- **历史窗口网格卡片的说明行**由 `13:47:34 · 4096×2304` 改为 `2026-12-30 13:47:34 · 4096×2304`（`yyyy-MM-dd HH:mm:ss`，完整显示日期与年份：今天 / 今年 / 去年、跨天 / 跨年的条目都能一眼分清）；同一条目的无障碍标签（`AccessibilityLabels.historyEntry(time:…)`）自动带上同一串日期时间。
- 新增 `Domain/HistoryDateFormat.swift`（纯逻辑）：`timestamp(_:timeZone:)` 输出 `yyyy-MM-dd HH:mm:ss`、`caption(_:pixelWidth:pixelHeight:timeZone:)` 输出卡片整行；固定 `en_US_POSIX` 区域 + 公历（与截图文件名 `yyyy-MM-dd HH.mm.ss`、水印 `yyyy-MM-dd` 同一套写法，不受系统语言 / 佛历·和历影响），时区默认跟随系统当前时区、可注入便于单测。`UI/HistoryWindowController.swift` 删掉原来的 `HH:mm:ss` 静态 formatter 改用 `HistoryDateFormat`（光标 / 卡片宽度不变：该格式 11pt 等宽数字最宽约 193pt，卡片标签可用宽 204pt）。
- 只改历史截图窗口（`HistoryWindowController` 里的网格条目）；状态栏「最近截图」菜单（`AppDelegate+Menu.swift`）与缩略通知等其他时间显示未动（仍 `HH:mm:ss`，避免影响菜单宽度）。
- 测试：新增 `Tests/Domain/HistoryDateFormatTests.swift` 18 项（日期 + 时分秒补零、零点与 23:59:59、跨天 / 跨年 / 去年 / 闰日、时区注入与 `.current` 缺省、纯 ASCII 与 19 字符、卡片说明行 `日期时间 · 宽×高`）；全量 96 组 / 13128 项（`Tests/Support/main.swift`、`Tests/Support/tShotHarnessTests.swift`、`scripts/test.sh`、`tShot.xcodeproj/project.xcproj` 已登记），`bash scripts/test.sh --check-docs` 通过；`docs/TESTING.md` 计数与条目已同步。不涉及新文案（9 份 `L10nCatalog*` 条数不变）。
- 未验证（按安排不做真机、不动 `/Applications`、不抢屏、不 push）：真机历史窗口里新说明行的实际观感（11pt 等宽数字在 220pt 宽卡片里是否贴边 / 截断、深 / 浅 / 增强对比度下的可读性）、VoiceOver 实读带日期的条目、中文 / 日文等语言下仍显示 `yyyy-MM-dd HH:mm:ss` 的确认。

### 性能（冷启不再为「最近截图」菜单预生成暂存缩略图：真实暂存 10 条时 idle 从 ~21–25MB 回到 ~14MB）

- **根因**：`applicationDidFinishLaunching → localizeMenu() → rebuildRecentMenu()` 给暂存库每条都调 `ShelfStore.thumbnail(for:maxPixel: 72)`；`CGImageSourceCreateThumbnailAtIndex` 对 PNG 要先把整张图解出来再缩（4K 图每次约 4MB 临时大块），free 之后 malloc 的 Large/Small empty 页仍留在进程 footprint 里（10 条 ≈ +7–8MB），而 `menuNeedsUpdate` 每次展开子菜单还会整库重解一遍。
- **修复**：`AppDelegate.rebuildRecentMenu(includeThumbnails:)` 默认 `false`——启动与切换语言只装文字（时间 · 像素尺寸）和条目子菜单（编辑 / 贴到屏幕 / 复制 / 保存为… / 删除 / 清空暂存 / 历史截图…，点击行为与顺序不变），不解任何图；只有「最近截图」子菜单真正展开（`menuNeedsUpdate`）时才传 `true` 按需解码。新增 `ShelfStore.cachedThumbnail(for:maxPixel:)` + `ShelfThumbnailCache.shared`（线程安全 FIFO，上限 64，键 `id#revision#maxPixel`）：展开后只缓存 72px 级小位图（约十几 KB/条），同一条目同一修订再次展开直接命中缓存不重解，revision 变化（历史重编辑）自动换键。
- 取舍：首次展开子菜单仍会同步解一遍当前暂存（约 0.4s、malloc 页残留同旧行为）；实测公开 API `malloc_zone_pressure_relief` 对这些 empty 页返回 0 回收不了，故只能把代价从启动挪到「真的要看菜单时」。不再给菜单预填缩略图后，启动 idle 与空暂存一致。
- 测试：`Tests/Domain/ShelfStoreTests.swift` 新增 20 项断言（缓存命中返回同一 `CGImage`、revision 变化换键重解、不同 maxPixel 分键、maxPixel 0 不入缓存、FIFO 淘汰 / 重复写同键 / limit 0 / 负 limit / removeAll / 键格式），271 → 291 项；全量 93 组 / 12291 项，`bash scripts/test.sh --check-docs` 通过。
- A/B（hooked Release，Downloads 隔离副本：10 张与真实暂存同像素尺寸的合成 PNG vs 空暂存；每 20ms 采 `phys_footprint`）：旧 `beeaad4` 启动 10 条 20.55–22.63MB（中位 20.80，启动解 10 张）/ 空 13.63–13.75MB；新分支 10 条 14.05–14.24MB（中位 14.21，启动 0 次解码）/ 空 13.92–14.06MB。模拟展开「最近截图」两次：新首次解 10 张（14.25→20.80），第二次 0 解码、footprint 不涨；旧每次展开重解（两次共 30 张）。真机真实暂存下的启动 idle 与首次展开 ~0.4s 同步解码的体感待验收线程复测。

### 修复（贴图方向键 / 八向盘在 Retina 上只能往下、往左）

- **现象**：贴图窗口为 key 时按方向键 / 点移动弹层八向盘，↓ 和 ← 能动，↑ 和 → 没反应。
- **根因**：`PinWindowController.moveWindow(by:)` 直接把 `PinMovement.translation` 的位移加到 `window.frame.origin` 再 `setFrameOrigin`；位移是「1 屏幕像素 = 1 / backingScale 点」，Retina 2x 下 = 0.5pt。而 AppKit 的窗口 frame 原点是整数点，`setFrameOrigin` 对小数**向下取整**（离屏探针：`setFrameOrigin(x, 100.5)` 回读 100；`99.5` 回读 99；负坐标同样 floor）：于是 `+0.5pt` 回读原地不动（↑ / → 永远不动），`-0.5pt` 回读 −1pt（↓ / ← 每次跳 2 屏幕像素）。1x 屏步长 1pt 不受影响，所以只在 Retina 上出现。纯方向映射 / 组合 / 抵消逻辑无误（原有断言全对）。#94 真机 PIN_MOVE 钩子实测同结论（want 520.5→520 / want 519.5→519），独立最小 NSPanel 在 macOS 27.3.1 同样。
- **修复**：新增纯逻辑 `PinMoveAccumulator`（`Domain/PinControlGeometry.swift`）：按轴留不足 1 点的余量，`take(_ delta:) -> CGPoint` 只返回能加到窗口原点上的整数点位移（向零取整并保留余量，贴近整点的浮点误差按整点，NaN / inf 忽略，`reset()` 清零）。`PinWindowController` 持有一个累加器，`moveWindow(by:)` 改为先 `take(delta)`、整点为 0 就直接返回；方向键与八向盘共用这条路径一起修好。平均每 2 次走 1pt（= 2 屏幕像素），仍是 1 物理像素 / 次的设计步长，没改成 1pt 粗步长。
- **测试**：`Tests/Domain/PinControlTests.swift` 新增 37 项（2x 屏 ↑/→/↓/← 前一次攒着第二次 ±1pt、四方向 + 四斜向按 4 次都走 4 屏幕像素、1x 屏一步 1pt、↑↓ 抵消余量归零、斜向两轴各自攒、1/3 步长浮点误差、NaN/inf 不污染余量、reset、6 次 ↑ = 3pt；并固定「修复前 AppKit 向下取整」的前提断言）；PinControl 1065 → 1102 项，全量 95 组 / 13110 → 13147 项，`bash scripts/test.sh --check-docs` 通过。
- 未验证：真机按键回归（按安排留给验收线程 / 收尾统一真机）；鼠标拖动、拖动柄、四角缩放不走这条路（绝对坐标，不受取整影响）。

### 改进（贴图悬浮控制条收敛：悬浮胶囊条 + 缩放 / 移动弹层，去拼凑感、保留全部能力）

- **默认不显示大面板，改一条紧凑胶囊条**（`UI/PinControlPanel.swift` + `Domain/PinControlPanelLayout.swift` 重排为 188×28 胶囊）：静止时贴图上无任何常驻按钮；鼠标悬停贴图短延迟 0.18s / 点选或贴图成为 key 时，在贴图内右上角（内缩 8pt；图太小 → 图下方右对齐 → 图上方 → 夹进屏幕可见区）浮出，不改变贴图窗口大小；鼠标离开 0.25s 自动淡出（`PanelStyle.fadeOut`）并销毁，不常驻。默认从左到右只有：拖动柄 · `−` · `100%` · `+` · `↻` · 选字 · `×`。
- **缩放收进弹层**：`−`/`+` 每次 ±10%（`PinZoom.step = 0.1`、`PinZoom.steppedPercent`，夹在 50%–200%；滚轮超过 200% 时按 `−` 回到 200%）；中间百分比是按钮（点击高亮），弹出缩放弹层（216×72，从胶囊向左下展开、胶囊位置不动）：50% / 100% / 200% 预设按钮 + 50%–200% 滑条（拖拽以窗口中心为锚实时缩放、松手补发最终值；滚轮缩放同步读数）；点弹层外空白 / 再点百分比关闭，点弹层内空白不关闭；`PinControlPopover.afterToggling` 纯状态机（缩放弹层 / 移动弹层互斥，新开面板 / 隐藏销毁回到 `.none`）。
- **旋转 / 翻转收进菜单**：`↻` 左键右转 90°；右键或 ⌥ 点击弹出小菜单：向左旋转 / 向右旋转 / 水平翻转 / 垂直翻转；贴图右键菜单新增「旋转 / 翻转 ▸」子菜单（`PinMenuModel.rotateFlipMenuItems()` 共用，右键菜单 12 → 13 项，原「空格 / H / ⌘W」提示与顺序保持）。
- **八向方向盘不再常驻**：移动继续用方向键（含斜向、按住连发、1 屏幕像素；面板帮助 / 拖动柄与旋转按钮的 tooltip 与 AX help 都提示「方向键移动」）；如需点按微调，单击拖动柄（不拖，3pt 门槛）打开折叠的移动弹层（80×80，3×3 八向盘，点按 1 屏幕像素、按住 0.05s 连续），默认不出现。
- **保留能力**：拖动柄按住拖动贴图（选字模式下也可用）、选字模式开关（active 高亮，默认关、记住上次，VisionKit Live Text 行为不变，选字下仍 ⌥ 拖动）、`×` 关闭；滚轮缩放、四角拖拽、键盘快捷键（⌘W / ⇧⌘W / ⌃H / H / 空格 / 方向键 / 0·1·2 / [ ] / Esc 等）、标注回写、识别文字、从文件打开、保存至暂存库、鼠标穿透、不透明度、阴影、全部隐藏 / 显示、全部关闭全部照旧（引擎逻辑与 helper 协议未动）。
- **工具提示 / 无障碍**：`PinControlPanelLayout` 的窗口几何（胶囊 + 弹层拼接、`capsuleRect` / `popoverRect` / `entries(popover:)` / `hitTest(_:popover:)`）绘制 / 命中 / AX 共用一份；`AccessibilityItems.pinControlPanelItems(popover:percent:textSelectionOn:)` 按弹层状态报元素（默认 7 项、缩放弹层 11 项、移动弹层 15 项；百分比读数 role=button、动作 `.pinPopover(.zoom)`，拖动柄动作 `.pinPopover(.move)`，旋转按钮 `.pin(.rotateRight)`）；`PinAction` 去掉 `togglePanelCollapsed`、新增 `zoomOut` / `zoomIn`（`缩小 10%` / `放大 10%`）；`AccessibilityItem.Action` 新增 `.pinPopover`。
- 本地化：新增 12 条文案（选字 / 旋转 / 翻转 / 缩小·放大 / 缩小·放大 10% / 面板·拖动柄·缩小·放大·读数·旋转 6 条帮助），9 份 `L10nCatalog*` 1035 → 1047 条（每语言）。
- 测试：`PinControlTests` 重写胶囊条布局 / 弹层几何 / 定位 / 弹层状态机 / 步进 / 无障碍段并补充旋转菜单断言（704 → 1065 项）；`L10nTooltipTests` / `ExportDecorationTests` 译文条数 1035 → 1047。
- 未验证（按安排不做真机，不装 /Applications、不 push、不合 main）：悬停延迟 / 自动淡出观感与真实多屏 / 贴边时胶囊与弹层位置；点击弹层外关闭的手感；旋转按钮右键 / ⌥ 点击菜单与拖动柄「单击开弹层 vs 拖过 3pt 移动」的手感；选字模式下拖动柄 / ⌥ 拖动；VoiceOver 实读实操；深 / 浅 / 跟随系统 / 增强对比 / 降低透明度下胶囊与弹层的配色观感（只按既有 `PanelStyle` 调色板绘制，未截图核对）。

### 改进（OCR 结果面板交互收敛：一行主操作 + 图钉置顶 + ⋯ 溢出菜单，去掉 5 开关网格 / 标点按钮行）

- **面板主体重排**：识别文本区（只读、可选中复制）占主体，底部**一行**主操作：**复制**（主按钮 / 回车；`拷贝后关闭` 开启时文案变「拷贝并关闭」，复制后关面板）、**继续框选**（连续识别追加动作，不再用复选框；无结果时禁用）、**翻译**（现有开关不变）、**关闭**（Esc）。右上角窗口控制改为 **图钉按钮**（窗口置顶开关，图标 toggle `pin`/`pin.fill`，默认关、持久化 `alwaysOnTop`、即时应用 `OCRPanelWindowPolicy` 层级）+ **⋯ 溢出菜单**按钮；窗口标题 / 拖拽区保留。两段式提示行（`正在精确识别…` / `取消` / `精确识别` 重试）与「打开链接」按钮保持原样。默认面板尺寸 480×440（常见 5 按钮行不跳宽），新增右上角纯几何 `OCRPanelHeaderLayout`（24pt 方形控件 ×2，图钉在左、⋯ 最右）；`OCRPanelButtonBar.mainPanelMinimumWidth` 常驻按钮 2 → 3（关闭 + 复制 + 继续框选），新增 `showsContinue` 参数（默认 true）。原顶部 2 列 5 个复选框网格（连续识别、固定区域、智能合段、窗口置顶、拷贝后关闭）与标点快捷按钮行、固定区域动作行全部移除（删除 `OCRPanelOptionsLayout`，`OCRPanelPreferences` 移除 `continuousOCR` / `fixedRegion` 字段）。
- **⋯ 溢出菜单**（新增 `Domain/OCRPanelConverge.swift` 纯模型 `OCRPanelOverflowMenu`，按偏好生成分组 / 勾选状态 / 文案；UI 只按模型建 `NSMenu`）：`智能合段`（默认开）、`拷贝后关闭`（默认关，与复制按钮文案联动）、`标点 ▸ 原样 / 中文标点 / 英文标点`（单选 checkmark，统一改 `punctuationMode` 并从源文重算派生文本 / 重新探测翻译）、`重识上次区域（R）`、`重选区域`。菜单项勾选状态与偏好通过 `applying(_:to:)` 往返（标点单选互斥不回叠）。
- **固定区域入口改为动作**：不再有固定区域开关；全局 OCR 热键（⌥⌘O）与状态栏菜单「文字 / 二维码识别…」永远正常进入截图选区。新增状态栏菜单「重识上次区域」项（`ocrRecaptureItem` / `menuOCRRecaptureLastRegion`，不占全局快捷键；面板内 R 为快捷动作）与面板 ⋯ 菜单 / 按 **R**：有有效记录时直接用上次选区矩形抓屏 + OCR（不进选区；单次会话替换面板、文档会话追加一段），首次没有记录时回正常选区并记住（新 UIHelper 命令 `ocrDismissPanel` 收起面板不弹窗不报错），区域失效（屏断开 / 出屏 / 太小）保留原「固定区域已失效…请重新框选。」提示后回正常选区；`OCRFixedRegionStore` / `OCRFixedRegionPolicy` 与失效提示逻辑保留。
- **连续识别入口改为「继续框选」动作**：去掉模式开关；`OCRPanelFlowPolicy` 简化为 `afterContinue() -> .continueSelection` / `afterEscape() -> .exit`。点「继续框选」→ 当前结果（单次会话）提升为文档第 0 段（或保留已有文档）→ 收起面板回选区，下一块结果追加到同一份文档；文档会话存活期间再按 OCR 热键同样正常选区并把结果追加（沿用原串行队列 / 按段两段式 / 草稿保护引擎逻辑）；Esc（面板或选区遮罩）结束并清空文档；复制默认只复制不关（开启「拷贝后关闭」则复制后关面板）。旧快照里的 `continuousOCR` / `fixedRegion` 键废弃兼容：解码忽略、不崩，类型不对也不影响其它字段，新快照不再写出（快照版本仍为 1）；已存的 `tShot.ocr.fixedRegion.v1` 矩形继续沿用。
- **#86 修复（贴图 / 历史窗口识别文字并入 OCR 文档）**：`OCRSelectionService.recognize` 新增 `source: OCRRecognitionSource`（`.selection` / `.fixedRegion` / `.shelf` / `.pin`，纯策略 `OCRDocumentPolicy`）：只有选区类入口在文档会话存活时追加；贴图右键「识别文字」(`source: .pin`) 与历史窗口「识别文字」(`source: .shelf`) 永远单次独立，即使有活跃文档也先作废文档会话再走单次流程，不并入 OCR 文档。
- **无障碍 / 本地化**：继续框选 / 图钉（复用「窗口置顶」标签 + 说明）/ ⋯ / 溢出菜单项都有 tooltip、AX label / help / identifier（`ocr.result.continue` / `ocr.result.pin` / `ocr.result.more`），TAB 焦点链更新为 文本区 → 关闭 → 复制 → 继续框选 → 翻译 → 精确识别 → 取消 → 打开链接 → 图钉 → ⋯。新增 9 条文案（继续框选 / 继续框选说明 / 更多选项 / 更多选项说明 / 标点 / 原样 / 重识上次区域 / 重识上次区域（R） / 重识上次区域说明）补齐 9 份 `L10nCatalog*`（每语言 1035 → 1044 条）；被移除控件用到的旧 key（连续识别 / 固定区域 / 重新识别 / 重新识别固定区域 等）保留在 9 份译文表里不删（便于并发分支合并、无回归）。
- 测试：新增 `Tests/Capabilities/OCR/OCRPanelConvergeTests.swift` 70 项（主操作按钮策略 / `OCRDocumentPolicy` 来源矩阵含 #86 / ⋯ 溢出菜单分组·顺序·勾选·单选互斥·动作项 / `applying` 偏好往返 / 中英菜单文案）；`OCRPanelOptionsTests` 更新为 157 项（废弃旧键兼容 / 新流策略 / 含继续框选的按钮条最小宽度 / 右上角几何 / `ocrDismissPanel` 往返 / 既有 `OCRDocumentFlow`）；`OCRPanelLayoutTests` 108 项、`FuzzLayoutCases` 的 OCR 按钮条基数同步；`L10nTooltipTests` 175 项（译文表 1044 条 + 新文案 9 语言）、`ExportDecorationTests` 计数同步 1044；全量 94 组 / 12328 项，`bash scripts/test.sh --check-docs` 通过；Debug 构建与 build-for-testing 通过。
- 未验证（按要求不做真机、不装 /Applications、不 push、不合 main、不发版）：真机面板观感（480×440 在浅 / 深 / 增强对比度 / 降低透明度下的可读性、图钉与 ⋯ 图标/配色、窄屏与多屏夹取）；⋯ `NSMenu` 弹出位置 / 标点子菜单 hover / 勾选态、菜单项 toolTip；图钉切换 `floating(3)` vs 高于遮罩(1001) 的真实层叠 / 全屏 Space 行为；「继续框选」按钮 → 回选区 → 下一块追加整条真实链路（含串行队列 / 按段精确替换 / 草稿保护）、文档会话中再按全局 OCR 热键追加、Esc 两种位置清文档、拷贝后关闭文案与行为；面板 R / ⋯ 重识上次区域在单次替换 / 文档追加 / 首次无记录回选区 / 区域失效提示四条路径的真机表现；状态栏新菜单项「重识上次区域」的真实菜单显示与点击；贴图 / 历史窗口识别文字在活跃文档下确实单次独立（单测覆盖策略，真机 UI 未跑）；本地化 9 条新文案的母语校对；VoiceOver / 外部 AX 实读面板与菜单。

### 功能（截图选字：选区遮罩直接进系统 Live Text，短命 `--livetext-helper` 子进程用完即退）

- **工具栏「选字」按钮 + 快捷键 L**（`SelectionToolbarItem.liveText` / `SelectionShortcuts.Command.liveText`，默认键 **L**，可在 设置 → 标注 改键；排在 OCR 与长截图按钮之间）：选区遮罩里框好选区后点选字（或按 L）→ 遮罩退场，把**选区紧致裁剪图**（不是整屏 4K）按原始分辨率写成私有临时 0700/0600 文件，拉起短命 `--livetext-helper <requestPath>` 子进程（`TSHOT_LIVETEXT_HELPER=1`）；多窗口选区 / 历史编辑窗口里不支持（轻提示）。
- **选字 helper 面板（`Capabilities/LiveText/LiveTextHelper.swift`）**：无边框、可成为 key 的面板盖在原选区位置（外扩 3pt 强调色边框、不遮选区像素），显示裁剪图并挂 VisionKit `ImageAnalysisOverlayView` + `ImageAnalyzer`（macOS 14 直接强链接 VisionKit）：`preferredInteractionTypes = [.textSelection]`、`isSupplementaryInterfaceHidden = true`（#85 实测要点）；进入即异步分析（提示条「正在识别文字…」，完成后切「拖选文字 · ⌘C 复制 · Esc 退出」），中英文拖选 / 跨行选字 / 高亮交给系统；**⌘C** 走本地键盘监听读 `overlay.selectedText` 写剪贴板（主菜单同时放最小 Edit→Copy，双保险），提示「已复制」并 **0.3s 后自动退出**（取字即走、内存马上回收）；**Esc** / **点击选区外（面板失去 key）** / **空闲 30s** 也直接退出；右键菜单在 `updatedMenuFor` 里返回新建 NSMenu + 新建 NSMenuItem（#85：复用原 item 菜单不弹），只留复制项，「复制文字」走自己的复制流程；没识别到文字 / 分析失败给提示（仍可 Esc / 超时退出）；stdin 读到 EOF（主进程退出 / 关管道）立刻 `exit(0)`，绝不留孤儿进程。
- **内存回收**：Live Text 的 VisionKit 进程内缓存（#85 实测稳态 +9.5MB / 峰值 +14MB，`analysis = nil` + 移除视图也不回落）只活在 helper 进程里；主进程只写请求 / 裁剪图文件并拉起进程，不创建 `ImageAnalyzer` / 覆盖层，helper 退出即整块还给系统。请求私有一致性校验（目录 0700 / 文件 0600 单链接 / O_NOFOLLOW / 输入必须同目录 / 原始 RGBA 布局上界 / 父进程可执行文件身份）与 `--ocr-helper` 同口径（`Domain/LiveTextRequestFiles.swift`）。
- **协议与状态机（纯逻辑，有单测）**：`Domain/LiveTextHelperMessages.swift`（`LiveTextHelperProtocol` 入口约定 / `LiveTextHelperRequest`（rgba|png、图像尺寸、选区屏幕矩形 + 屏幕 frame）/ `LiveTextHelperEvent`（analyzing / ready / copied / closed / failed）+ JSON Lines `LiveTextHelperWire` + 增量切行 `LiveTextHelperLineBuffer`）、`Domain/LiveTextSession.swift`（analyzing → ready ⇄ 有选区 → copied（0.3s 自动退）→ 退出；Esc / 点外 / 空闲 30s 任意阶段退出，退出后丢弃迟到结果；没选中按 ⌘C 轻提示；没识别到文字进 noText 只留退出路径）、`Domain/LiveTextPanelLayout.swift`（面板 = 选区外扩边框 3pt、图像区 = 窗口内缩、提示条复用 OCR 进度 HUD 定位规则；右键菜单文案筛选 `LiveTextMenuFilter`）。
- **主进程侧**：`UI/LiveTextHelperClient.swift`（拉起 helper / `HelperStdinChannel` 保活 / JSON Lines 事件读回 / 退出只回调一次）、`Flows/LiveTextFlowController.swift`（单飞：同一时间只跑一个选字 helper；写私有目录 → 拉起 → 退出时删目录；启动失败弹「选字启动失败」）、`CaptureFlowController.performLiveText`（选区按本屏裁紧致图 + 屏幕矩形 → 关遮罩释放整屏快照 → 交给 helper）；`main.swift` 在 `NSApplication` 之前分派 `--livetext-helper`。
- 本地化：新增 13 条文案（工具栏标题 / 说明、面板提示条、失败 / 不支持提示、启动失败 3 条），9 份 `L10nCatalog*` 1035 → 1048 条。工具栏右侧 8 → 9 个按钮（选字排 OCR 与长截图之间），无障碍元素 13 → 14（展开 20 → 22）、布局宽度 466 → 500。
- 测试：新增 `Tests/Domain/LiveTextTests.swift`（入口约定 / 受信父进程 / 请求编解码与矩形解析 / 原始 RGBA 布局校验 / 私有目录 0700·文件 0600·同目录约束·坏请求拒绝 / 原始 RGBA 像素往返 / PNG 回退 / 事件 JSON Lines 任意切分·坏行·flush / 会话状态机全路径 / 面板与提示条几何 / 右键菜单筛选 / 13 条文案 9 语言占位符 / 快捷键与悬停说明 / 假 helper 客户端事件与 stdin EOF 退出）；`ToolbarLayoutTests` / `SelectionShortcutsTests` / `AccessibilityItemsTests` / `L10nTooltipTests` / `ExportDecorationTests` 计数与布局期望同步；`docs/TESTING.md`、`docs/FEATURES.md`、`docs/USAGE.md`、`docs/ARCHITECTURE.md` 已同步。
- 未验证（真机验收留给验收线程）：真实面板选字 / 跨行 / 右键菜单（`updatedMenuFor` 新建菜单项 + 自定义 action 目标）/ ⌘C 写剪贴板与「已复制」反馈 / 复制后 0.3s 自动退出 / Esc / 点击外部退出 / 空闲 30s 超时 / 多屏与 Retina 缩放下的面板位置与裁剪像素对齐 / 跨屏选区只取本屏部分 / 进程退出后内存实测回落 / 沙盒下的面板与 Live Text 分析。

### 功能（贴图增强：悬浮控制面板 / 系统阴影 / 标注·识别文字·从文件打开 / 选字模式 / 全局显示隐藏）

- **外观改系统窗口阴影**：贴图面板不再画 1px 描边，改 `hasShadow` + `invalidateShadow` 系统阴影（圆角透明面板，移动 / 缩放 / 旋转 / 替换内容后刷新阴影）；取消阴影时补一圈 1px 细描边兜底。右键「取消阴影（H）/ 恢复阴影（H）」切换（勾选当前状态，`PinShadowStore` 持久化最后一张的设置，新贴图沿用）。
- **悬浮控制面板（`UI/PinControlPanel.swift` + `Domain/PinControlPanelLayout.swift`）**：悬停 / 点选贴图时贴图角上出现的纯矢量自绘小面板（无边框非激活子窗口，不抢 key；跟随深 / 浅 / 主题 `PanelStyle`；隐藏即销毁不常驻；图内顶部居中、放不下贴图下方 / 上方并夹进屏幕可见区）：缩放滑条 50%–200%（以窗口中心为锚实时缩放）+ 50 / 100 / 200 快捷按钮 + 当前实际百分比读数（滚轮可超过 200%，读数如实显示、滑条夹在 200%）；八向方向盘（点按移动 1 屏幕像素 = 1 / backingScale 点，Retina 0.5pt；按住连续移动；方向键同样支持并可同时按下形成斜向）；↺ / ↻ 旋转 90°（图像与窗口一起转、保持中心、宽高互换、缩放比保持）、水平 / 垂直翻转；选字模式开关；收起（变 112×28 小胶囊）/ 关闭按钮；拖动柄可拖动整张贴图。`PinAction` 扩展全部操作，VoiceOver 自定义操作 / 右键 / 面板统一走 `performPinAction`。
- **选字模式（系统 VisionKit Live Text，`UI/PinLiveText.swift`，只在 pin-helper 进程）**：首次默认关、记住上一次选择（`PinTextSelectionStore` 全局持久化）；打开后挂 `ImageAnalysisOverlayView` + `ImageAnalyzer`（直接强链接 VisionKit，macOS 14）：`preferredInteractionTypes = [.textSelection]`、`isSupplementaryInterfaceHidden = true` 精简系统 UI，选中 / 高亮 / 右键菜单交给系统；**按需分析**——不在贴图创建时建（即使偏好为开也等第一次悬停 / 交互才挂 overlay），后台线程 `analyze`，图像旋转 / 翻转 / 替换后重分析，缩放 / 窗口中 overlay 尺寸跟随并 `setContentsRectNeedsUpdate`；关闭时移除视图、清空 analysis（#85 实测 VisionKit 内存只在 helper 退出时回收）；`⌘C` 读 `overlay.selectedText` 自行写剪贴板（helper 无 Edit 主菜单）；选字模式下按住 ⌥ 拖动或用面板拖动柄移动贴图（面板内显示「⌥ 拖动移动」提示与 tooltip）。
- **右键菜单只放低频动作（`Domain/PinState.swift` 的 `PinMenuModel` 纯模型）**：复制 / 识别文字 / 另存为… / 从文件打开…（按住 Option 变「从文件新建贴图…」）/ 标注（空格）/ 保存至暂存库（只在剪贴板 / 文件等非截图来源的贴图出现）/ 取消阴影（H）/ 不透明度 ▸（已有）/ 鼠标穿透（已有）/ 关闭（⌘W）/ 全部贴图 ▸（全部关闭 ⇧⌘W、隐藏全部贴图 / 显示全部贴图 ⌃H）；「实际大小 100%」移出右键（进悬浮面板快捷按钮）。菜单项文案 / 勾选状态 / 快捷键提示 / 子菜单全部由模型生成并单测。
- **标注（空格）**：helper 把当前图写临时 PNG → 事件 `requestEdit` → 主进程 `DocumentEditFlowController.openEditorForPin` 复用现有标注编辑器（`CaptureDocument` 全画布 + `ScreenSnapshot`，不读写暂存库）→ 确认后渲染结果写回这张贴图（临时 PNG → `replaceImage` 命令，位置不动：保持窗口中心与当前缩放比、按结果比例更新大小）；Esc / 关窗取消不改图；编辑器里保存 / 贴图 / 复制照常可用但不碰暂存库。
- **识别文字**：事件 `requestOCR` → 主进程解码临时 PNG 后复用现有 OCR 两段式结果窗口流程（`OCRSelectionService.recognize` → OCR helper → ui-helper 面板），不新写 OCR；失败走现有 ui-helper 错误提示。
- **从文件打开… / 从文件新建贴图…**：右键触发事件 `requestOpenFile(optionHeld)` → 主进程 NSOpenPanel 选图片（`UTType.image`）：默认替换当前贴图内容（`PinContentReplacement`：保住中心与缩放比、按新图比例更新窗口大小 / 位置）；按住 Option 作为新贴图打开（`PinOrigin.file`，不在暂存库）。替换 / 新开都重编码为容器内临时 PNG 交给 helper 解码（沙盒安全）。
- **保存至暂存库**：`PinOrigin`（capture / shelf 已在暂存库；clipboard / file 不在）决定右键是否出现该项；点击后 helper 写当前图临时 PNG → 主进程 `ShelfStore.add(pngData:...)` 入截图暂存 / 历史 → `setInShelf` 命令更新菜单。截图来源仍由 `CaptureFlowController.pinNow` 在贴图前 `addToShelf`，未改。
- **全部贴图 / 隐藏显示**：`PinHelperMessage` 新增命令 `hideAll` / `showAll` / `replaceImage` / `setInShelf` 与事件 `shadow` / `visibility` / `requestEdit` / `requestOCR` / `requestOpenFile` / `requestSaveToShelf` / `replaceFailed`；隐藏后保留窗口状态与位置、显示时恢复；全部隐藏时新贴图贴出会取消隐藏；全部关闭后 helper 照常空闲退出；`PinCommandGate` + `PinVisibilityState` 挡掉重复 / 已一致的命令与未知 id 替换（防主进程 ↔ helper 来回回环）。
- **快捷键（贴图窗口为 key 时，`PinPanel.sendEvent` 统一处理、不注册全局热键）**：⌘W 关闭、⇧⌘W 全部关闭、⌃H 隐藏 / 显示全部、H 切换阴影、空格 标注、方向键微调（可同时按出斜向，`keyDown` / `keyUp` 维护方向集合、自动重复继续走）、0 / 1 / 2 = 50 / 100 / 200%、[ / ] 不透明度、Esc / Delete 关闭、⌘C 复制、⌘S 保存；状态栏「贴图」子菜单补齐 全部关闭（⇧⌘W）/ 隐藏全部贴图（显示全部贴图）（⌃H），与右键二级菜单共用 `PinMenuModel.hideAllTitle` / `PinManager` 状态。
- **无障碍**：`PinControlPanelView` 报出分组 + 20 个展开子元素（50/100/200 按钮含当前档、滑条 role=slider 值/帮助/增减动作、读数、旋转 / 翻转 / 选字 / 收起 / 关闭按钮、8 个方向盘按钮）与 3 个收起元素；`AccessibilityItems.pinControlPanelItems` / `PinControlPanelLayout` 共用同一份几何（绘制 / 命中 / AX 不会对不上）；`PinAction` 新增 16 个操作的标签与贴图 help（含空格标注 / H 阴影 / ⌃H）。
- 本地化：新增 67 条文案（右键菜单 / 面板标签 / 方向 / 帮助 / 弹窗 / 来源入库），9 份 `L10nCatalog*` 946 → 1013 条（每语言）。
- 测试：新增 `Tests/Domain/PinControlTests.swift` 704 项（缩放 clamp / 滑条换算 / 中心锚点 / 滚轮；八向 + 斜向 + 1 屏幕像素；旋转翻转尺寸坐标与 CGImage 像素级方向断言；替换几何；面板布局 / 命中 / 滑条换算 / 贴角定位；阴影与选字持久化、来源、隐藏状态机、右键菜单模型中英；协议编解码 + 旧消息兼容 + 行缓冲 + `PinCommandGate` 防循环；面板 / 方向盘 / 滑条无障碍元素与标签；9 份译文表新文案齐全）；`L10nTooltipTests` / `ExportDecorationTests` 计数校准 1013，`AccessibilityItemsTests` 贴图自定义操作清单同步；全量 91 组 / 11962 项；`docs/TESTING.md`、`docs/FEATURES.md`、`docs/USAGE.md` 已同步。
- 未验证（按安排不做真机，由验收线程做）：真实窗口阴影 / 圆角观感与 `invalidateShadow` 刷新时机；悬浮面板悬停显隐、拖滑条 / 方向盘连续移动 / 拖动柄移动 / 拖动时贴图与面板跟手；系统 Live Text 实际选字 / 高亮 / 双击选词 / 右键菜单裁剪前体验 / 跨行 / ⌘C 自写剪贴板 / 选字模式下 ⌥ 拖动；从文件打开替换 / Option 新建、标注回写、识别文字两段式弹窗、保存至暂存库入历史；全部关闭 / 隐藏全部 / 显示全部与 helper 空闲退出；真机 AX / VoiceOver 实读实点。
### 功能（OCR 结果面板增强：智能合段 / 标点快捷替换 / 置顶 / 拷贝后关闭 / 连续识别追加 / 固定区域）

- **智能合段（默认开、可关、持久化）**：OCR 文本后处理走新增纯逻辑 `Domain/OCRTextFormatter`。主进程用每行 `OCRTextLine.boundingBox`（归一化外框）构造 `OCRTextBoxLine`，按规则把被排版换行折断的行拼成段落，同时保留段落边界换行：上一行框宽 < 整体最宽行 × 0.72 / 行间竖直空隙 > 行高 × 0.6（明显行距）/ 上一行以句末标点（`。！？.!?;；:：…` + 闭引号括号）结尾 / 下一行是列表符号·序号·圆点开头 / 下一行缩进更深 / 整体过短（< 0.05 归一化宽）→ 断段；同段内中文直连、英文词间补一个空格。**原生能力探查**：Vision 不返回段落；`NaturalLanguage.NLTokenizer(unit: .paragraph)` 实测只是按每个换行切块（不会把折断行拼回段落），所以用上述纯规则（不引新框架）。面板只有文字没有行框时保留纯文本退化合段
- **标点快捷替换按钮（英文标点 / 中文标点，默认不转换）**：不做勾选开关，面板上方放两个 push-on/push-off 快捷按钮；点一下切到该标点态、再点一下回到「原样」；模式 原样 / 英文 / 中文 持久化在 `OCRPanelPreferencesStore`。英文标点 = 英文语境全角标点 → 半角并补必要空格（逐行：行内无中文才处理、标点两侧最近非空字符均为 ASCII 才改；`（` 前补空格、括号内不补、引号分开关/撇号、`、`→`,`）；中文标点 = 反向（行内有中文才处理、紧挨中文的 `,.!?;:()` → 全角、成对括号、去掉全角标点后多余空格）
- **派生视图（不改写源文）**：每个 segment 保存自己的 raw 识别源文（快速 / 精确结果各自；精确结果压着时存在 `held`），面板显示 = 纯函数 `OCRTextFormatter.deriveText(rawText:mergedText:mergeParagraphs:punctuation:)`（合段开 → 合段源文、关 → 原始逐行；再按当前标点态从源文重算），`原样 ↔ 英文 ↔ 中文` 来回切换与合段开关往返都无损、不叠加；复制（按钮 / ⌘C）、显示、翻译输入统一读派生结果；面板只读无编辑历史，每段只额外记「用户是否动过（选中/复制/翻译）」决定精确结果是否先压着
- **窗口置顶（默认关、持久化）**：`OCRPanelWindowPolicy` 纯数值策略——关 = 保持现有行为（高于截图遮罩 `screenSaver(1000)+1 = 1001`），开 = `NSWindow.Level.floating`（3）；面板顶部复选框切换即时生效，带 tooltip 与 AX label/help
- **拷贝后关闭（默认关、持久化）**：面板顶部复选框；开启后复制按钮文案变「拷贝并关闭」/「Copy & Close」、tooltip 变「复制全部内容并关闭面板（回车）」，点「复制」/回车/⌘C 复制完自动关面板；关闭时就是普通复制
- **连续识别 = 结果追加（默认关、持久化）**：`Domain/OCRDocumentFlow` 文档状态机——每次选区识别一个 segment（独立 id / raw+合段源文 / 两段式状态 / 草稿保护 / 失败提示），多段文本追加进同一份结果（段间 `\n`）；精确档结果只替换它自己那一段（`accurateArrived(segmentID:)`），用户动过那一段 → 只压着该段（held），点「精确识别」才替换该段；取消 / 失败 / 重试 / 空精确结果都按段处理。**串行队列**：同一时间只跑一个 OCR helper（先快速后精确），后续选区任务带紧致裁剪图（`CGImageCompactCopy`，不持有整屏快照）排队，跑完再开下一段——不并发多个 helper。复制 / 点「关闭」→ 回选区继续选下一块（面板暂时收起、文档保留；下一次结果弹新面板时带上整份已追加文本）；Esc 在面板 = 结束连续文档并退出，Esc 在下次选区遮罩 = 取消并清空文档；面板开着时通过 `ocrDocumentUpdate`（新 helper 命令）原地更新文本与两段式状态；草稿保护由 `ocrEngage`（新事件：selection / copied / translation）按段标记；面板已开后再勾连续识别会把当前单次结果提升成第 0 段
- **固定区域（默认关、持久化）**：OCR 选区把屏幕选区矩形按 `displayID + 全局屏幕坐标` 记进 `OCRFixedRegionStore`（版本化快照）；开启后按 OCR 全局快捷键/菜单**直接用上次矩形抓屏 + OCR，不显示选区遮罩**（`OCRSelectionService.recognizeFixedRegionFromShortcut`，走现有 `ScreenCapturer.captureFullScreen` + `ScreenCapturer.crop`，排除自家窗口）；首次没有记录 → 仍正常选一次并记住；区域失效（屏断开 / 超出屏幕 / 太小，`OCRFixedRegionPolicy`）→ 弹「固定区域已失效…请重新框选」并回到正常选区；固定区域开启时面板显示「重选区域 / 重新识别 (R)」动作行（快捷键 R），「重新识别」重抓同一区域（单次模式替换面板、连续文档模式追加一段），「重选区域」关闭面板回选区
- **持久化 / 界面 / 辅助功能 / 本地化**：开关与标点态存 `tShot.ocr.panelPreferences.v1`（未存 / 损坏 / 未知版本 / 部分字段缺失逐项回退默认），固定区域存 `tShot.ocr.fixedRegion.v1`；面板顶部 2 列开关网格（智能合段 / 窗口置顶 / 拷贝后关闭 / 连续识别 / 固定区域）+ 标点快捷按钮行（`OCRPanelOptionsLayout` / `actionRowFrames` 纯几何，最小尺寸随内容加宽加高），固定区域动作行沿用底部按钮条样式；新控件都有 tooltip、AX label/help/identifier；新增 22 条文案补齐 9 份 `L10nCatalog*`（每语言 946 → 968 条）；协议新增 `ocrContinue` / `ocrReselect` / `ocrRecapture` / `ocrEngage` 事件与 `ocrDocumentUpdate` / `ocrFixedRegionLost` 命令；状态栏/掩码/历史窗口等现有 OCR 入口（选区 O 键 / 全局 OCR 快捷键 / 历史窗识别）自动记住固定区域；主进程 `OCRSelectionService.onContinue` 接 `CaptureFlowController.resumeOCRSelection()`（收旧遮罩重新抓屏 → OCR 选区模式）
- **翻译（不变）**：翻译开关仍在主面板底部；翻译输入改用当前派生文本（合段 / 标点后的显示文本），与显示 / 复制保持一致；切换合段或标点会重新探测可用方向并按新文本重译
- 测试：新增 `Tests/Capabilities/OCR/OCRTextFormattingTests.swift` 101 项（几何合段 / 退化合段 / 英文标点 / 中文标点 / 派生视图与合段开关往返）与 `Tests/Capabilities/OCR/OCRPanelOptionsTests.swift` 187 项（开关默认值与持久化 / 窗口层级 / 固定区域校验与存储 / 确认去向 / 开关网格与动作行布局 / UIHelper 新消息往返 / `OCRDocumentFlow` 多段追加·按段精确替换·草稿保护·失败取消重试·promote·派生视图重算）；`L10nTooltipTests` 165 项（译文表 968 条 + 新文案 9 语言）、`ExportDecorationTests` 译文条数同步 968；新增纯逻辑文件 `OCRTextFormatter.swift` / `OCRPanelPreferences.swift` / `OCRDocumentFlow.swift` 已登记到 `scripts/test.sh` 编译表，两个测试文件登记到 `tShot.xcodeproj/project.xcproj` / `Tests/Support/main.swift` / `tShotHarnessTests.swift`；全量 92 组 / 11567 项，`bash scripts/test.sh --check-docs` 通过
- 未验证（本轮按要求不做真机、不装 /Applications、不 push / 不合 main）：真实两段式连续多次选区的面板追加与精确结果按段替换（含在前一段精确档还在跑时立刻选下一块的串行排队）；固定区域快捷键在真实多屏 / 显示器拔插 / 全屏 App 下的抓屏与失效提示；拷贝后关闭按钮文案切换与 ⌘C 行为；窗口置顶（floating vs 高于遮罩）在真实层叠窗口 / 全屏 Space 下的观感；`ocrEngage` 草稿保护按段在真实选中 / 翻译时的表现；合段阈值（0.72 行宽 / 0.6 行高间距）在真实截图上的效果；面板顶部开关网格 + 标点按钮行在浅 / 深色与最小宽度下的视觉

## [1.0.82] - 2026-12-29

### 修复（长截图任意阶段按 Esc 都能取消，不再留下遮罩 / 预览面板退不出去）

- **根因**：进入长截图后 `LongCaptureController.start()` 先关掉选区遮罩（`closeMaskWindows`）并把键盘焦点还给原 App（`restorePreviousApp`），两个浮窗（`LongCaptureOverlayWindow` / `LongCapturePreviewPanel`）都 `canBecomeKey = false`、不挂 `keyDown` / `cancelOperation`，会话里只装了滚轮监听（`ScrollWheelDirectionMonitor`），没有任何地方收 Esc（旧面板文案还写着「Esc 在此模式不生效」）；helper 首帧没回 / 卡住时也没有退路。按下 Esc 时事件落到原 App（tShot 变成无 key window 的激活 App 时直接被丢），长截图永远不会 `finish()`。
- **Esc 取消（所有阶段）**：新增纯逻辑 `Domain/LongCaptureEscapePolicy.swift`（Esc 键码 53；阶段映射 `stage(hasCanvas:isExporting:isPaused:isFinished:)`：等首帧 `waitingForFirstFrame` / 滚动拼接 `capturing` / 导出画布 `exporting` → `cancelSession`，保存面板 `savePanel` / 已收尾 `finished` → `ignore`）与 `Capabilities/LongCapture/LongCaptureEscapeMonitor.swift`（**只在会话存活期间注册**，`finish()` / 保存面板暂停 / 模态弹窗时立刻移除）：① 本地 `keyDown` 监听（tShot 窗口为 key 时消费 Esc 并取消）；② 输入监控 / 辅助功能已授权时挂全局「旁听」`keyDown`（**只旁听不吞键**，Esc 照常传给原 App）；③ 未授权时会话级 Carbon `RegisterEventHotKey` Esc 热键兜底（会话结束 / 取消 / 保存面板打开即注销，不吞保存面板自己的 Esc）。`LongCaptureController` 在 `start()` 起监听、`finish()` 摘监听、`pauseCaptureForSavePanel` 停 / `resumeAfterSavePanel` 恢复、`showError` 模态弹窗期间暂挂；导出中（完成 / 贴图 / 保存… 取图期间）按 Esc 也取消：`finish()` 停 helper → 挂起导出请求以 nil 结束，任务既不写剪贴板也不贴图 / 保存，浮窗 / helper / 工作目录走既有 `finish()` 收尾；helper 无响应 / 卡在等首帧同样可取消
- **预览面板 Esc + 提示**：`LongCapturePreviewPanel` 允许成为 key（仍是不激活 App 的 nonactivating panel），成为 key 后把第一响应者交给 `LongCapturePreviewView`，`keyDown` / `cancelOperation` 里 Esc 按 `LongCaptureEscapePolicy.previewKeyAction` 走 `onCancel`（与「取消」按钮同一出口 → `finish()`）；面板常驻提示与无障碍 help 文案改为「退出请点「取消」或按 Esc」/「click Cancel or press Esc to exit」（新增 2 条文案补齐 9 份 `L10nCatalog*`，每语言 944 → 946 条）
- **不做「无输入无帧自动取消」**：静止画面等用户滚动是长截图的正常状态（首帧前 / 已有画布停着都正常），自动取消会误杀正在拼的会话并丢掉未保存画布；helper 异常退出 / 致命错误已有 `onExit` / `fatal` 收尾弹错，helper 卡住的新退路就是 Esc 取消
- 测试：新增 `Tests/Capabilities/LongCapture/LongCaptureEscapeTests.swift` 177 项（Esc 键码 / 阶段映射 16 组合与优先级 / 各阶段动作 / 预览面板按键路由 / 监听生命周期：已授权被动路线与未授权热键路线、幂等 start·stop、迟到回调、deinit 清理、全局 / 热键 / 本地监听失败降级与 route、授权切换 / 全阶段状态机两条路线逐阶段 Esc 取消与保存面板 / 已收尾不取消）；`L10nTooltipTests` / `ExportDecorationTests` 译文条数同步 946；全量 89 组 / 10979 项，`bash scripts/test.sh --check-docs` 通过；`xcodebuild -configuration Debug CODE_SIGNING_ALLOWED=NO build` 通过
- 未验证（本轮按要求不做真机）：长截图各阶段真机按 Esc 的收尾（含焦点在原 App、输入监控已授权 / 未授权两条路）、保存面板打开时 Esc 只关保存面板、点过预览面板后 Esc 生效、全局监听 / 会话级热键在真机上的注册与注销、导出中 Esc 取消剪贴板 / 贴图 / 保存的真实时序、helper 卡死（不 fatal 也不退出）时 Esc 后 helper 靠 stdin EOF 退出是否干净

### 修复（遮罩自绘工具栏 / 色盘的虚拟无障碍元素外部 AX 读不到属性 → -25202）

- **根因**：`UI/AccessibilitySupport.swift` 的 `AccessibilityElementFactory.make` 每次 `accessibilityChildren()` 都现造一批 `NSAccessibilityElement`、没有强引用缓存（文件注释也写着「不缓存、不持有」）。AppKit / 系统 AX 服务把元素按对象身份转给外部客户端（VoiceOver、AX 自动化、System Events），数组返回后这些一次性对象立刻被释放，外部客户端再对子元素读 `AXRole / AXIdentifier / AXTitle / AXValue …` 全部返回 `kAXErrorInvalidUIElement (-25202)`（AppKit 文档也要求元素 vendor 在 UI 存活期间持有它们）；另外元素原先用 `setAccessibilityParent(view)` 会强引用容器视图，不能直接塞进容器持有的缓存（会形成 `view → cache → element → view` 环）
- **修复**：新增 `VirtualAccessibilityElementCache`（按 `item.id` 强引用缓存、同 id 复用同一对象、每次同步原地更新 identifier / role / label / help / value / frame / enabled / parent / 动作回调；清单里消失的 id 清回调与 parent 并释放；`NSAccessibilityElement` 由 `NSView.virtualAccessibilityElementCache` 关联对象随视图存活）。`VirtualAccessibilityElement` 改用弱引用 `parentView` 并覆写 `accessibilityParent()` / `accessibilityWindow()` / `accessibilityTopLevelUIElement()`（不产生强引用环，元素离窗后窗口动态变 nil）。`AccessibilityElementFactory.make` 改走缓存，选区遮罩工具栏 / 色盘（含 12 预设色块、常用样式胶囊、常用色）、撤销 / 重做、尺寸角标所在的选区视图，以及长截图预览面板、录屏控制条、录屏裁剪条同一入口的虚拟元素全部受益；元素清单仍每次按当前状态现算，按下 / 增减走原有动作分发
- 测试：新增 `Tests/Domain/AccessibilityElementCacheTests.swift` 103 项（身份稳定 / 重排 / 字段原地更新 / 跨视图隔离 / 重复 id / 动作与增减路由及回调更新 / 移除清理 / 父子与窗口关联 / frame 换算 / 弱引用无环）；`scripts/test.sh` 编译列表加入 `UI/AccessibilitySupport.swift`；全量 89 组 / 10905 项，`bash scripts/test.sh --check-docs` 通过；`xcodebuild -configuration Debug CODE_SIGNING_ALLOWED=NO build` 通过；`docs/TESTING.md` 已同步
- 未验证：真机 / 外部 AX 客户端（VoiceOver、System Events）对修复后遮罩工具栏与色盘元素的实读实点（本分支未装 /Applications、未起 app、未做真机，只跑单测 + 类型检查 + Debug 构建；修复依据是元素身份稳定 + 父子/窗口关联单测）；`NSAccessibilityElement` 覆写 `accessibilityParent()` 与 AppKit 远端 AX 桥接在真机上的实际行为待复测确认

### 改进（外观配色打磨：浅色暖白纸感 + 深色冷灰蓝、主题强调色墨青、面板柔影 / 渐变胶囊）

- **浅色 / 深色调色重做**（`Domain/PanelStyle.swift`）：浅色不再是反相白底——暖米白半透底 `#FBF8F3` @ 0.95（HC 暖白实底 `#FFFDF9`）、暖棕 `#4A3B2E` 1px 描边 + 顶部暖白高光 + 底部极淡内阴影 + 暖深灰 `#2B2622` 文字、控件底色带暖棕；深色改为冷灰蓝黑底 `#171C24` @ 0.94（HC `#0C1016`）+ 冷白蓝描边 / 顶部高光 + `#F0F3F7` 文字、控件底色带冷蓝。`Palette` 新增 `accentColor` / `accentHoverColor` / `accentGradientTopColor` / `accentGradientBottomColor` / `accentInkColor` / `shadeColor` / `shadowColor`
- **主题强调色「墨青」**（两套同色相）：实底浅色 `#0E7A70`（白字 5.2:1）/ 深色 `#137F74`（4.8:1），渐变上端 `#16897E` / `#1F9B8E`、下端 `#0C6B62` / `#0F7168`；强调墨色（焦点环 / 选中圈 / 进度 / 滑块活动段）浅色 `#0B6E65`、深色薄荷青 `#5FDCCC`（10.3:1）。用于主按钮（工具栏 ✓、长截图保存等）/ 选中工具 / 打开的水印 / 文本装饰开关 / 开关轨道 / 滑块活动段与圆钮 / 选区选中圈与色轮标记 / 多窗口选中段 / 变换角标
- **纯矢量层次**（不引位图 / 毛玻璃 / 新框架）：`PanelStyle.fillPanel` 先画两层偏移描边模拟外柔影 + 底部内阴影渐变；新增 `PanelStyle.fillAccent` 画轻微竖向渐变胶囊 + 顶部内高光细线；Increase Contrast 去装饰（无阴影 / 高光 / 内阴影、强调色改实底 + 内描边），Reduce Transparency 面板与强调色改实底、去掉渐变
- **联动**：`SelectionAccentColor.accent` 改为 `PanelStyle.themeAccentColor`（墨青）；快捷键速查面板键帽改反色墨块 + 对比文字；放大镜 / 尺寸角标 / 悬停气泡 / 轻提示 / 多窗口切换条统一走 `fillPanel`；放大镜成功色与提示色改从调色板取；`docs/TESTING.md` 计数 88 组 / 10978 项（外观主题 319 / 无障碍 217 / 通知 89 / 色盘 109）
- 未验证：真机观感（浅色压真实截图的可读性，工具栏 / 色盘 / 通知 / 长截图预览 / 放大镜等浮层，HC / RT 用系统开关时的实际效果）；本轮未做真机、未装 /Applications


### 功能（设置 → 通用 → 外观：跟随系统 / 浅色 / 深色；浮层面板支持浅色）

- **外观三态设置**（新增 `Domain/AppearanceMode.swift`）：`AppearanceMode`（`system` / `light` / `dark`，默认跟随系统）+ `AppearancePreferencesStore`（版本化 JSON 快照 `tShot.appearance.preferences.v1`；缺失 / 损坏 / 未知版本 / 未知模式一律回退跟随系统）+ `AppearanceSetting.mode`（写入并仅在值变化时发 `tShot.appearanceDidChange`）+ `AppearanceResolver` 纯函数解析生效深浅（强制模式直接决定；跟随系统优先 `NSApp.effectiveAppearance` 的 `.darkAqua / .aqua`，无 NSApp 的 helper 回退 `AppleInterfaceStyle`）。设置 → 通用 → 外观 下拉三态（带无障碍标签与说明），改完即时生效并持久化
- **PanelStyle 深 / 浅两套**（`Domain/PanelStyle.swift`）：保留原深色一套（数值 / 行为不变，`palette(options:)` 默认仍深色）；新增浅色一套（半透明白 0.96 @ 0.94 面板 + 深墨文字 + 深色描边 / 按钮 / 轨道 / 焦点环；Reduce Transparency 与 Increase Contrast 在浅色下同样生效：不透明 / 纯白实底 / 2pt 粗边框 / 文字与控件对比增强）。`Palette` 新增 `isDark` 与成对语义色（`textOnPrimary` / `activeFillColor` / `textOnActive` / `hoverOverlayColor` / `hoverBorderColor` / `wellFillColor` / `outerStrokeColor` / `textOnAccentColor` / `successColor`），各绘制处原本写死的 `.black` / 白色叠加 / 黑底（工具栏选中项与确认勾、水印与文本装饰高亮、标尺开关、长截图主按钮与预览视口、通知悬停与编辑按钮、多窗口选中、录制标注选中、录制控制条开始按钮、贴图外描边、放大镜信息行、数值输入框）改从调色板取色；`appearanceKey` 改为「深/浅 + 辅助功能选项」，并把生效外观并进选区角标 / 放大镜 / 变换角标 / 操作提示 / 悬停气泡 / 轻提示的绘制缓存键（切换后缓存失效重画）
- **跟随系统 + 跨 helper 同步**（新增 `UI/AppearanceSync.swift`）：主进程与 ui-helper / pin-helper / record-helper 启动时应用持久化外观（强制浅 / 深设 `NSApp.appearance`，跟随系统设 nil），并监听系统深浅色切换（distributed `AppleInterfaceThemeChangedNotification` + `NSApp.effectiveAppearance` KVO）与辅助功能显示选项变化 → `PanelStyle.refreshAppearance()` 重画所有打开的面板 / 窗口；ui-helper 设置窗改外观后发 `UIHelperMessage.Event.appearanceChanged` 事件，主进程应用 + 重画并转告贴图 / 录屏 helper（`PinHelperMessage.Command.appearanceChanged` / `RecordHelperMessage.Command.appearanceChanged`）；无窗口的 longcap / OCR / 导出 helper 不接窗口同步，PanelStyle 仍按同一份共享设置解析深浅
- 本地化：新增 4 条文案（外观 / 浅色 / 深色 / 说明），9 份译文表 924 → 928 条
- 测试：新增 `Tests/Domain/AppearanceThemeTests.swift`（157 项：三态 / 深浅解析 / 快照持久化与损坏回退 / 深浅两套含辅助功能组合 / 8 种缓存 key / 译文表新文案）；`L10nTooltipTests` 译文表条数校准为 928；全量 86 组 / 10590 项，`bash scripts/test.sh --check-docs` 通过；`docs/TESTING.md` 已同步
- 未验证：真机观感（浅色压在真实截图上的可读性、各浮层浅色绘制细节）；切系统深浅色时已打开窗口的实时刷新；各 helper 窗口（贴图 / 录屏控制条 / 设置 / 历史）实时同步；本轮未装 /Applications、未做真机验证

### 新增（导出装饰：纸感模板；默认关闭，只影响保存成图）

- **「纸感」导出装饰（`Domain/ExportDecoration.swift` 新增）**：保存 / 自动保存成图片时可选给导出的图套一层纸感模板——暖白→米色竖向渐变底、程序画的轻点阵底纹（不打包位图）、白色相框圆角卡片 + 柔和向下投影、截图像素 1:1 贴合（圆角裁剪、不缩放 / 不重采样）、右下角 `tShot` 署名（CoreText 排版，底边距内右对齐）。版面按短边比例推导（`PaperDecorationLayout`：16:9 / 4:3 / 1:1 等自适应；极小图 / 单边超 32768 / 输出超 6400 万像素回退不装饰）。输出沿用源图 RGB 色彩空间（`PixelColorSpace.output`，P3 源图保持 P3、截图像素逐字节不变），整幅输出画在 `CanvasBuffer.renderImage` 的 mmap 画布上、零拷贝导出（不新开整幅堆位图；建不出映射时回退堆上下文）
- **触发点与默认行为**：`OutputPreferences.exportDecoration` 默认 `.none`（`ExportDecorator.decorate` 直接返回同一张图对象，与旧版逐字节一致、零成本）。只在「保存成图片」路径套装饰：保存面板（`CaptureOutputWork.writeImage`，含普通截图 / 长截图）、存到默认目录 / 自动保存（`CaptureOutputWork.autoSave`）、历史编辑器的保存 / 存目录 / 自动保存、暂存右键「保存」、贴图窗口「保存为…」。**复制到剪贴板、贴图、暂存库都不套装饰**（仍存 / 贴原图）；录屏剪裁导出（GIF / HEIC）不走这套装饰。装饰在后台写盘队列里渲染，不占主线程（历史编辑器「存到目录」仍沿用原先的主线程同步写盘路径）
- **设置 UI**：设置 → 截图 → 新增「导出装饰」分区：下拉选「无 / 纸感」+ 示意小预览（`UI/ExportDecorationPreviewView.swift`，用同一 `ExportDecorator` 给程序画的示意截图套模板，浅 / 深色页面都靠半透明底衬显示范围）+ 说明文案；偏好存进 `OutputPreferencesStore` 版本化快照（老快照缺字段 / 未知值回退「无」）。新增 16 条文案补齐 9 份 `L10nCatalog*`（每语言 924 → 940 条）
- 测试：新增 `Tests/Domain/ExportDecorationTests.swift` 105 项（版面几何 / 各比例 / 限额回退 / `.none` 返回同一对象 / P3·sRGB·DeviceRGB 色域与截图像素逐字节保留 / 渐变底 · 白框 · 点阵 · 投影 · 署名像素断言 / 预览图 / 偏好往返与回退 / 9 语言译文）；全量 87 组 / 10645 项，`bash scripts/test.sh --check-docs` 通过
- 未验证：真机保存导出观感与耗时（4K 图纸感渲染多一段 mmap 画布 + CG 绘制）、纸感在真实截图上的效果、超长长截图（输出超 6400 万像素会回退不装饰）、各图片格式（JPEG / HEIC / TIFF）下带装饰导出、设置页里预览的实际视觉

### 改进（色盘小装饰：颜色按钮彩虹环、12 个多彩预设色块、强调色选中圈）

- **工具栏颜色按钮彩虹环**：`SelectionToolbarPainter` 的自定义颜色（色盘）按钮改为「彩虹环（48 段色相，用现有 `AnnotationGeometry.rgbFromHSV` 画、不引新框架）+ 中间当前颜色圆点 + 自适应深浅的『＋』」；色盘打开时环加粗并外加一圈主题强调色
- **色盘一排 12 个多彩预设色块（`Domain/PickerPresets.swift` 新增纯常量表）**：红 / 橙 / 黄 / 绿 / 青 / 天蓝 / 蓝 / 靛蓝 / 紫 / 粉 / 棕 / 灰（固定 sRGB 常量，半透明中性描边托底，浅 / 深色面板上都看得清）。点一下套用该色并收起色盘、进撤销栈（与常用色色块同一路径 `applyColor` + `didPickPreset`：`ToolStyleStore` 记「上一色」，新标注落成时照常计入使用历史）；`SelectionPickerLayout` 增加预设色行（12×12 色块、间距 3、整行居中、与色轮间距 8；面板按需撑宽到 197，`presetCount` 默认 0 保持旧 144×120 布局）、`presetIndex(at:)` 命中（外扩 2pt，重叠区归左）；`SelectionView+Interaction` 命中先于常用样式 / 常用色；`ChromeLayerRenderKey` 无需新增状态（选中圈由已在键里的 `style.color` 与 `isPickerOpen` 决定，预设表是静态常量）
- **选中圈 / 焦点圈用主题强调色**：`SelectionAccentColor.accent`（局部常量，不改 `PanelStyle` 深浅逻辑）统一用于工具栏预设色点选中圈、色盘预设色 / 常用色当前色圈、色轮当前位置标记外圈（内圈白环保证任意色相上可读）；`contrastTint` 让色块上的「＋」按亮度自动取深墨 / 白
- **无障碍**：`AccessibilityItems` 新增 `pickerPresetItems`（按钮项、标签「预设色：<颜色名>」/ 英文「Preset color: …」、HEX 值、frame）与 `Action.pickerPickPresetColor(i)`；`SelectionView` 报出并响应（走与鼠标点击相同的 `pickPresetColor(at:)`）
- 测试：新增 `Tests/Domain/PickerPresetsTests.swift` 107 项（预设色表唯一性 / 名字本地化 / 彩虹环闭环与色相顺序 / 强调色与自适应前景 / 布局撑宽与三行共存 / 命中区 / 无障碍元素 / 上一色 · 撤销栈 · 常用色计入 / 9 语言译文）；全量 87 组 / 10645 项，`bash scripts/test.sh --check-docs` 通过
- 未验证：真机色盘 / 工具栏观感与命中手感（含浅 / 深色面板两种外观下的可读性，与 #60 外观分支合并后需联合复测）；未做真机；`#60` 正改 `PanelStyle` / 工具栏绘制 / 设置页，本分支只加自己的节与局部常量，合并时按提示解冲突

### 优化（水印 / 工具栏「更多字体…」缓存：展开 322ms → 命中 ~1ms）

- **完整字体列表磁盘 + 进程内缓存（`Domain/FontCatalogCache.swift` 新增，`FontCatalog` 接入）**：按系统字体环境指纹缓存「已按显示名排序的 `[family, display]` 全表」到 `Application Support/tShot/font-cache.json`（版本化快照信封）；指纹 = 系统版本 + 系统首选语言（前 3 个）+ 字体目录（`/System/Library/Fonts`、`…/Supplemental`、`/System/Library/AssetsV2`、`/Library/Fonts`、`~/Library/Fonts`）mtime（目录不存在 / 读不到记 `-`，不崩）。装 / 卸 / 改名字体、切系统语言、升级系统 → 指纹变化自动失效重新枚举；缓存文件损坏 / 未知版本 / 指纹不匹配 / 清洗后为空 → 当没有缓存回退枚举
- **冷路径提速**：字体家族列表改用 CoreText `CTFontManagerCopyAvailableFontFamilyNames`（~20ms，与 `NSFontManager.availableFontFamilies` 307 家族集合实测一致），本地化名用 `CTFontDescriptorCopyLocalizedAttribute` 并发取（~40ms；与旧 `localizedName(forFamily:)` 在 zh-Hans / zh-Hant / en / ja / ko 逐项对比 diff=0），不再逐项走 `NSFontManager`。冷枚举从 ~322ms 降到 ~58–63ms
- **后台预热**：打开字体下拉 / 选区字体菜单时（`WatermarkPanelController.menuNeedsUpdate` / `SelectionView.showFontMenu`）调 `FontCatalog.prewarmFullList()`，缓存失效时后台 ~60–120ms 完成（不提前在面板打开 / 启动时枚举，保持 #27 懒加载）；同时 `TextBoxRenderer.localizedFamilyName` 进程内记忆（工具栏绘制 / 常用字体反复查询不再每次 ~0.5ms）
- **显示名不变**：显示沿用原本地化名（空则回退家族原名）；缓存只存枚举结果，不改变中文 / 其它语言下的菜单显示；`更多字体…` 子菜单仍排除顶部常用项、不重复、只填一次
- 测试：`FontCatalogTests` 24 → 72 项（新增名称回退、目录 mtime 戳与不存在的 `-`、指纹对系统版本 / 语言 / 目录变化的失效、编码→解码往返与中文显示名保留、坏数据 / 未知版本 / 指纹不匹配 / 空列表 → nil、空 family / 重复 family / 空 display 清洗、文件读写 / 覆盖 / 损坏回退、展开后内存 + 磁盘缓存与完整列表一致）；全量 80 组 / 9927 项，`bash scripts/test.sh --check-docs` 通过
- 基准（同机 307 家族 / 286 个菜单项，`~/alma/scratch/font-cache-probe/`）：旧路径总 ~322–335ms（list 150–160 + 本地化循环 171–174 + 排序 + 建菜单 ~1）；新冷路径 ~57–63ms（list 20 + 并发本地化+排序 36–39 + 建菜单 ~1）；缓存命中 ~1.2–1.4ms（读盘+解码 0.5 + 过滤+建 286 菜单项 0.8）
- 未验证：真机 app 内挂菜单计时（bench 用相同调用链复现，未改 /Applications）；沙盒下字体目录 stat（读不到时记 `-`，失效判断会退化但功能不受影响）；真机「更多字体…」首次展开的后台预热是否总能在用户 hover 前完成（未完成时同步冷枚举 ~60ms，仍然显示正确本地化名）；字体在目录内被原地替换（不新增 / 删除文件）时 mtime 不变 → 需下次目录变化或删缓存生效

### 优化（长截图 helper 不再初始化 `NSApplication`，启动更快）

- **`--longcapture-helper` 入口去掉 `NSApplication.shared`**（`Capabilities/LongCapture/LongCaptureHelper.swift`）：helper 不开窗、不接界面事件，原本只是用 accessory `NSApplication` 当「窗口服务器宿主 + 主队列」；现在直接 `dispatchMain()` 跑主队列，屏幕信息仍用 `NSScreen.screens`（按 displayID 选屏的逻辑抽成纯函数 `LongCaptureScreenLookup`，与旧 `first(where:)` 同口径）。helper 里全部命令处理 / 引擎 / 流式抓帧 / 导出路径已核对：没有其它 `NSApp` / `NSWindow` / `NSEvent` 依赖（滚轮监听只在主进程）。
- **启动时预热屏幕查询**：`LongCaptureHelperServer.init` 在主队列先做一次 `NSScreen.screens`（首次连 WindowServer 约 40–50ms），与主进程等遮罩 / 预览上屏的空档重叠；`handleStart` 仍现查一次（此时命中缓存 ~0.02ms），不缓存结果避免屏幕配置变化后过期。
- **`preparePlan` 并行化**（`Capabilities/Capture/ScreenCapturer.swift`）：`SCShareableContent`（XPC，几十 ms）与 `CGWindowList` 自家窗口号（首次 ~20ms）并发取，省掉串行等待；排除口径 / 过滤结果不变。
- 离线 bench（`~/alma/scratch/rt-anomaly-lcbench/`）：不建 `NSApplication` 时 `NSScreen.screens` 可用且 `NSApp` 保持 nil（`dlsym` 检查），屏幕 `displayID` / `frame` / `backingScaleFactor` 与 NSApp 路径逐项一致（`visibleFrame` 在无助手的裸进程里与 App 路径差 30pt，但 helper 全程不用）；模拟 helper 入口 `entry→主队列就绪` 由 NSApp 路径 73–97ms 降到 0.1ms，预热后 `start` 时查屏 0.0ms（裸查首次 43–62ms）。预计长截图 `start→首画布` 349ms → 约 295–310ms（未真机复测）。
- 测试：`LongCaptureHelperTests` 132 → 163 项（新增选屏纯逻辑 7 项 + helper 选区 / 兜底裁剪坐标换算 24 项，覆盖多屏 / 非零与负原点副屏 / 1x 取偶 / 4K / 越界夹回）；全量 80 组 / 9910 项（含合并分支带入但计数未同步的改动：`4fddb37` 并 `feat/record-ui-helper` 时 `docs/TESTING.md` 总计数漏了 +91，本分支一并校正），`bash scripts/test.sh --check-docs` 通过；`xcodebuild -configuration Debug CODE_SIGNING_ALLOWED=NO build` 通过；`docs/TESTING.md` / `docs/ARCHITECTURE.md` 已同步
- 未验证：真机长截图的起流 / 回退轮询 / 取消 / 导出（无 NSApplication 下 SCK 与 TCC 屏幕录制权限的表现待总回归）；本分支只跑单测 + 类型检查 + Debug 构建 + 离线 bench

### 优化（遮罩打开：窗口候选列表查询延后到遮罩上屏之后）

- **遮罩打开不再同步查窗口列表**：`SelectionView.viewDidMoveToWindow` 原来在 `MaskWindow.init` 里同步调 `refreshWindowCandidates()` → `WindowCandidateProvider.candidateWindows` → 首次 `CGWindowListCopyWindowInfo` 冷调约 20–22ms（`~/alma/scratch/rt-anomaly` RT 分析里 `presentMask` 段的大头），把遮罩首帧推迟；现在视图进窗口只排期一次，`DispatchQueue.main.async` 到遮罩上屏后的下一拍再查（显示后几十 ms 内补上窗口高亮 / 吸附候选，窗口检测行为不变）。新增纯逻辑状态机 `Domain/WindowCandidateLoadScheduler.swift`（排期 / 票号有效性 / 同步兜底 / 结果缓存只查一次 / 取消 / 重排）：鼠标事件先到时仍走现有 `if !windowCandidatesLoaded { refreshWindowCandidates() }` 同步兜底并作废排期回调；结果回来只接受当前票号，控件 / 遮罩关闭（`CaptureFlowController.closeMaskWindows` / `releasePassiveMasks`、`RecordingFlowController.closeMaskWindows`、视图离窗）作废回调、迟到结果丢弃；多屏每个遮罩视图各自只查一次；窗口列表读取失败降级为空候选并标记已加载（不在鼠标移动时反复重试）；录屏选区切 `isRecordingPicker` 后改为 `scheduleWindowCandidatesReload()`（重排仍延后一拍，不退回同步）。文档编辑窗口仍同步标记已加载空候选、不发查询
- 测试：新增 `Tests/Domain/WindowCandidateLoadSchedulerTests.swift` 73 项（排期只一次 / 票号有效性 / 同步兜底顶替 / 结果缓存 / 取消丢弃迟到回调 / 重排 / 失败降级 / 文档编辑窗口 / 值语义）；全量 81 组 / 9861 项，`bash scripts/test.sh --check-docs` 通过；`docs/TESTING.md` 已同步
- 未验证：真机实测遮罩 AUTO→MASK_SHOWN 是否如期 226 → ~205ms（本分支未做真机测；只在离线验证状态机与构建）

### 优化（设置 → 录屏：麦克风设备枚举改异步，切页不再卡 ~120ms）

- **切到「录屏」页不再同步枚举麦克风设备**：`SettingsWindowController+Pages.swift` 的 `recordingOutputSections` 原先在页面构建里同步调 `MicrophoneDeviceCatalog.availableDevices()`（首次 `AVCaptureDevice.DiscoverySession` 冷启动 AVFoundation + XPC 媒体服务 ~100–140ms，实测切页 154ms，其中 ~128ms 就是它）。现在先用进程内上次已知设备列表（还没有就只用「当前已选」占位项「正在读取麦克风…」）立即画出「麦克风设备」下拉，页面建完再在后台线程枚举（`MicrophoneDeviceCatalog.loadDevicesAsync`：`DispatchQueue.global` 枚举、写进程内缓存、回主线程回调），结果回来后回填下拉条目；条目没变（同列表刷新）不重填 UI。第二次以后切页直接用缓存立即完整显示并后台刷新（拔 / 插设备仍能跟上）；无声卡 / 无权限拿到空列表时行为与旧逻辑一致（只有「系统默认」，已选设备保留一条「已断开的麦克风」）。
- **状态机（纯逻辑，`Domain/MicrophoneDevicePickerState.swift`）**：`reset(selectedID:devices:)` 立即出条目 → `beginLoad()` 拿代次 token → `apply(devices:token:)` 回填（`.stale` 丢弃 / `.applied(changed:)`）；换页 / 换语言重建 / 关窗 `invalidate()` 让在途结果作废（代次 +1），不会回填到已离开的页面；每轮枚举（含切页、重建）都会令上一轮 token 过期。加载期间用户改选走 `select(id:)`，结果回填按最新选择保持选中（不覆盖用户选择、不改任何开关状态）；下拉菜单正展开时结果先暂存，菜单收起（选中动作走完）后再回填，避免追踪中改菜单项。
- 新增文案「正在读取麦克风…」补 9 份 `L10nCatalog*` 译文（每语言 921 条）；测试新增 `Tests/Domain/MicrophoneDevicePickerTests.swift` 74 项（首屏占位 / 缓存命中 / 已断开、回填与 `changed`、空列表、过期代次丢弃、加载期间改选保持、新文案 9 语言译文），`L10nTooltipTests` 同步 921 条；全量 81 组 / 9953 项（顺带修正 `docs/TESTING.md` 头部总数：主分支合入 record-ui-helper 后 `RecordHelperTests` 160 → 251 项但总数漏加 91），`bash scripts/test.sh --check-docs` 与 `xcodebuild -configuration Debug CODE_SIGNING_ALLOWED=NO build` 通过。
- 未验证：真机切「录屏」页的 RT 实测（未装 /Applications、未起真机）；本分支只跑了单测 + 类型检查 + Debug 构建。

### 优化（录屏起步：AVAssetWriter 冷启与抓屏流并发）

- **`ScreenRecorder.start` 把写入器启动与抓屏流 start 并发**（`Capabilities/Recording/ScreenRecorder.swift`）：此前写入器冷启（每次新拉起 `--record-helper` 进程都要付：`AVAssetWriterInput` 首次初始化 + `writer.start()` 约 100–130ms）与 SCK 起流（`SCShareableContent` → `SCStream` → `startCapture()` 约 140–190ms）在 `start` 里串行，占「录屏开始」533ms 里近一半。两者互不依赖：写入器 `start` 放进独立任务（`Task.detached`），当前任务马上去 `await stream.start()`，最后 `await` 写入器任务——串行路径变成 `max(两段)`，全屏录屏开始预计省 ~100–130ms（离线 bench：serial 294–350ms → concurrent 164–230ms，假流 160ms + 真实 4K H.264 writer 冷启）
  - 顺序与错误处理：仍先起麦克风 / 摄像头（失败降级不变）、再并发起写入器与流；写入器任务在继续推进前必须落地（成功才置 `writerStarted` 供回滚 cancel，失败拿回错误）；流先失败也要等写入器任务结束再回滚（不让后台任务越过回滚动写入器）；两者都失败时写入器错误优先（与串行顺序一致）；已起的流在回滚时 `stop()`、已起的写入器 `cancel()` 不 `finish`；启动中 `stop` / `cancel` 仍等两边落地后回滚、不发布 `recording`；发布前 `ensureStartActive` 检查点不变
  - 主进程侧同步段（`RecordingFlowController` / `RecordHelperClient`）未改：`feat/record-ui-helper` 已把控制条 / 红框 / 点击光圈等窗口搬进 helper，原 22ms 的建窗同步段随之消失；剩下的权限判定 / 读偏好 / 发命令无可压的阻塞等待
- 测试：新增 `Tests/Capabilities/Recording/RecordingStartConcurrencyTests.swift` 76 项（并发起步同时在飞、等另一段落地才发布、流 / 写入器 / 双失败回滚与错误优先级、启动中 stop / cancel 等两边落地后回滚、回滚后重试、起步期间丢帧 / 发布后写入、非 `RecordingError` 错误包装）；`RecordingTests` 249 → 251 项、`RecordingAudioTests` 288 → 289 项（写入器失败断言改为并发语义：已起的流回滚停掉、start/stop 配对）；全量 81 组 / 9867 项，`bash scripts/test.sh --check-docs` 通过；`xcodebuild -configuration Debug CODE_SIGNING_ALLOWED=NO build` 通过；`docs/TESTING.md` 已同步
  - 未验证：真机「录屏开始」端到端耗时 / 录 / 停 / 取消 / helper 被 kill 回归（本线程不做真机，按任务约定）；真机上 `AVAssetWriter` 与 `SCStream` 并发启动是否有系统级互相阻塞（离线 bench 只模拟流耗时）

### 修复（录屏选区 / 窗口录屏的候选窗口不再列出自家 helper 的窗口）

- **候选窗口排除自家 helper 子进程的窗口（`Domain/OwnAppWindowFilter.swift` + `UI/WindowCandidateProvider.swift`）**：`includeOwnWindows == false` 的两个入口——录屏选区的吸附 / 悬停高亮候选（`SelectionView.refreshWindowCandidates` 在 `isRecordingPicker` 时）与窗口录屏直达（`RecordingFlowController.startWindowRecording` 的 `topmostWindow(includeOwnWindows: false)`）——原来只按「PID == 本进程」或「`kCGWindowOwnerName` == `Bundle.main.bundleIdentifier`」排除自家窗口。后者永远不成立（`kCGWindowOwnerName` 是应用名 `tShot`，不是 bundle id），而设置窗 / 历史窗 / 首次引导 / OCR 结果面板在 `--ui-helper` 子进程里（PID 与主进程不同），录屏时会把这些自家窗口当成候选列出来（冻结图 / 录屏流按 bundle id 已排除它们，选中只会录到背后内容，或吸到一个看不见的窗口边）
- **判定（纯逻辑 `OwnAppWindowFilter.isOwnAppWindow`，可单测）**：本进程 PID；owner 进程可执行文件路径 == 本进程可执行文件路径（本 App 全部 helper：`--ui-helper` / `--pin-helper` / `--record-helper` / `--longcapture-helper` …，同一可执行文件，路径经标准化比较）；owner 进程 bundle id == 本进程 bundle id（同 App 的另一个副本）；三条都拿不到 owner 身份时才按 ownerName == 本 App 应用名兜底。查到的是别的进程身份（路径 / bundle id 都不同）直接判非自家——别的 App（含同名）不误排除。生产实现按 PID 用 `proc_pidpath` + `NSRunningApplication.bundleIdentifier` 查身份（同一次扫描带缓存）
- **`includeOwnWindows == true`（截图遮罩 / 窗口截图）行为不变**：自家普通窗口照常保留为候选（折叠 / 高亮 / 多窗口点选 / 截自家窗口），只把非普通层（状态栏 / 浮窗等 layer ≠ 0）照旧过滤
- **测试**：新增 `Tests/Domain/OwnAppWindowFilterTests.swift` 33 项（本进程 / helper 子 PID / 只查到路径或只查到 bundle id / 路径 `/../` 标准化 / 同 bundle 其它实例 / 别的 App 与同名 App 不误排除 / 空 bundle id 不算同 bundle / 身份查不到时应用名兜底 / 条目缺 PID；`filteredWindowList` 的 layer 过滤、`includeOwnWindows` true/false、顺序、身份全查不到时 helper 靠名字剔除、空列表；`ownAppPIDs`；与 `WindowCapturePicker.candidates` 接线）；全量 81 组 / 9912 项，`bash scripts/test.sh --check-docs` 通过；`xcodebuild -configuration Debug CODE_SIGNING_ALLOWED=NO build` 通过；未做真机验证
### 优化（OCR 两段式：快速结果先出、精确结果后到；条码与文字合并一次 perform）

- **文字 + 二维码/条码合并到同一次 Vision `perform`**（`OCRHelper.recognizeAll`）：要检测条码时 `handler.perform([textRequest, barcodeRequest])` 共用一次调度（报告实测 282–298 → 200–233ms，省 ~50–65ms），文字 / 条码各从自己 `results` 读；**合并 perform 抛错回退到原分步写法**（文字单独跑失败照旧抛出、条码单独跑失败只丢条码），映射 / 顺序 / 去重抽成纯函数 `OCRHelper.barcodes(fromRaw:)`，与旧实现逐条等价（`recognitionKind` / `combinedFallbackSteps` 纯逻辑可单测）。
- **两段式结果（精确档默认）**：同一个 `--ocr-helper` 先算快速档回一行 `stage=fast`，再算精确档回一行 `stage=accurate`，**两段都跑完（或收到取消）才退出**；主进程 `VisionOCRRecognizer.runStagedHelper` / `stagedUpdates` 按行（JSON Lines）读阶段响应，`OCRService.recognizeStages` / `OCRRecognizing.recognizeStages` 以流暴露（只实现一次性的引擎默认降级成单条 accurate）。
- **主进程状态机 `OCRStagedFlow`**：快速结果到达立刻弹面板（快速结果 + 「正在精确识别…」+「取消」），精确结果到达交面板替换；快速档没认出内容不弹、精确档空保留快速结果 + 提示、两段都空报「没有识别到文字」；快速档失败不单独提示、精确档照常；**取消 / 关窗 / 被新一轮顶掉后终止 helper（取消控制行 + 关 stdin + terminate + 宽限 SIGKILL）并丢弃后到的阶段结果**；精确档失败 / 取消后保留紧致选区图可点「精确识别」重试。
- **面板草稿保护 `OCRPanelStageState`**：等待精确结果期间用户已**选中文字 / 复制（按钮 / ⌘C）/ 打开翻译** → 后到的精确结果不覆盖文本，提示「精确识别已完成，点「精确识别」替换当前文本」，点了才换上屏；没有这些操作则直接替换。`showOCRResult` 新增 `accuratePending`（替换原 `canRefine`）、helper → 主进程新增 `ocrCancel` 事件（`AppDelegate+UIHelper` 转 `OCRSelectionService.handleCancelRequest(session:)`）。
- 删除已被两段式取代的「精确档等 3 秒超时降级」策略（`OCRFirstResponsePolicy` + `OCRSelectionService` 里的等待 / 首响应竞态代码）。
- 文案：新增 3 条（「正在精确识别…」/「已取消精确识别，显示快速结果」/「精确识别已完成，点「精确识别」替换当前文本」），9 份 `L10nCatalog*` 同步（每语言 923 条）；按钮条新增「取消」（`OCRPanelButtonBar.mainPanelMinimumWidth(showsCancel:)`）。
- 测试：新增 `Tests/Capabilities/OCR/OCRStagedTests.swift` 212 项（状态机 / 草稿保护 / 两段协议 / 取消控制 / 合并 perform 纯逻辑 / `runTwoPhase` 注入假识别 / `/bin/sh` 假 helper 逐行流·取消·超时·提前退出·工作目录清理 / `OCRService.recognizeStages` 降级）；`OCRTests` 179 → 176（删 3 项旧降级策略断言）、`OCRPanelLayoutTests` 98 → 101、`UIHelperTests` 134 → 138；全量 81 组 / 10095 项，`bash scripts/test.sh --check-docs` 通过；`xcodebuild -configuration Debug CODE_SIGNING_ALLOWED=NO build` 通过；`docs/TESTING.md` / `ARCHITECTURE.md` / `FEATURES.md` 已同步（并修正 main 上 `docs/TESTING.md` 总计数滞留 9788 的问题）
- 未验证：真机两段式的观感（「正在精确识别…」、取消 / 关窗后 helper 退出时序、草稿保护的实际点击、跨进程 `ocrCancel` 往返）、真实含二维码图片的合并 perform 结果一致性（离线 bench 另附）；本分支只跑了单测 + 类型检查 + Debug 构建

### 优化（设置窗 / 历史窗 / 首次引导 / OCR 结果面板搬进按需拉起的 `--ui-helper` 子进程）

- **新增 `--ui-helper` 子进程（`Capabilities/UIHelper/UIHelperMessages.swift` + `UIHelper.swift`，主进程侧 `UI/UIHelperClient.swift` + `App/AppDelegate+UIHelper.swift`）**：四个「标准 AppKit 控件窗口」——设置窗（`SettingsWindowController`）、历史窗（`HistoryWindowController`）、首次引导（`FirstLaunchGuideWindowController`）、OCR 结果面板（`OCRResultPanelController`）——整体搬到同一个按需拉起的子进程里（同可执行文件 + 隐藏参数 `--ui-helper` + 环境标记 `TSHOT_UI_HELPER=1`，`main.swift` 在 `NSApplication` 之前分发，照 pin / longcapture / export / record helper 的做法）。主进程不再创建这些窗口，也就不再付 AppKit / CoreText 的首次窗口缓存（`docs/MEMORY.md` 里的首窗后地板 ~35–40MB，冷启 14–18MB）
- **协议（JSON Lines，主进程是状态 owner）**：主进程 → helper `command`：`openSettings{page?}` / `openHistory` / `openGuide` / `showOCRResult{session,text,level,canRefine,linkURL,isBarcode,barcodeNotice,displayID,frame}` / `ocrRefineState{session,begin|done|failed}` / `ocrError{message}` / `shelfDidChange`；helper → 主进程 `event`：`windowOpened/windowClosed{window}` 与需要主进程执行的副作用——`applyHotKey{slot,hotKey}`、`deleteShelfEntry{entryID}`、`setLaunchAtLogin{stateOn?}`（这三条带 `requestID`，主进程回 `response`；helper 侧 `UIHelperReplyWaiter` 同步等，超时 3 秒按失败兜底，绝不把 helper 主线程挂死）、`setHotKeysSuspended{stateOn}`、`resetToolStyles`、`checkForUpdates`、`statusBarVisibilityChanged`、`languageChanged`、`enforceSourceBudget`、`cancelPermissionResume`、`editShelfEntry / ocrShelfEntry / pinShelfEntry / revealShelfEntry{entryID}`、`ocrRefine{session}`、`ocrPanelClosed{session}`、`requestQuit`（helper 窗口里按 ⌘Q 转回主进程走正常退出）
- **设置窗**：窗口在 helper 里建（`UIHelperServer.makeSettingsController` 与原来 `AppDelegate.openSettings` 的接线同口径），默认页仍是「通用」，`openSettings{page}` 可定位页；各槽位当前配置从共享的同一 `UserDefaults` 域直接读；热键应用经 `applyHotKey` 交回主进程（`HotKeyCenter.update` 注册成功才落盘 + 刷新菜单，失败把红字提示原样回给录制框；录制热键期间 `setHotKeysSuspended` 暂停 / 恢复主进程全部 10 个全局热键）；`resetToolStyles` 回主进程清持久化 + 重置当前遮罩；开机自启开关经 `setLaunchAtLogin` 由主进程的 `SMAppService` 设置（回应带最新 `launchState`，`requiresApproval` 仍能区分；`LaunchAtLoginActions` 经 init 传入，保证建首屏前就位）；「检查更新…」回主进程 `UpdateController`；关掉「授权后自动继续」回主进程取消等待；调低源图容量上限回主进程立刻按预算清理（暂存写入只归主进程）；语言 / 状态栏图标开关由 helper 本地观察通知后发 `languageChanged` / `statusBarVisibilityChanged`，主进程重建菜单 / 重设状态栏图标（helper 自己开着的引导 / 历史窗同步重建文案）；其余偏好（输出 / 录屏 / OCR / 标注 / 选区快捷键…）本来就是主进程用时现读 `UserDefaults`，不需要回传
- **修复（顺带，主分支默认页的隐性回归）**：`SettingsWindowController.configureSidebarTable` 的 `sidebarTable.reloadData()` 因 `allowsEmptySelection = false` 会自动选中第 0 行并回调 `tableViewSelectionDidChange`，把默认的 `selectedPage`（「通用」）又改回「截图」页 —— 真机冒烟时从 helper 日志看到 `init` 后 `buildPage` 拿到的是 `capture`；加 `isConfiguringSidebar` 标志，配侧栏选中项期间忽略该回调，默认页才真正是「通用」（实测首开设置窗口的 helper 峰值 34.5 → 29.7MB）
- **历史窗**：`ShelfStore` 读仍在 helper（同一容器目录、`withWriteLock` 跨进程安全）；删除走 `deleteShelfEntry`（主进程删完发 `ShelfStore.didChangeNotification` → 主进程转发 `shelfDidChange` → helper 本地转发通知让网格刷新）、「编辑…」走 `editShelfEntry`（编辑器窗口留在主进程）、「文字 / 二维码识别」走 `ocrShelfEntry`（主进程读暂存图跑 OCR）、「贴到屏幕」走 `pinShelfEntry`（`PinManager` 交给贴图 helper）、「在 Finder 中显示」走 `revealShelfEntry`；复制到剪贴板仍在 helper 本地（`NSPasteboard` 跨进程）。主进程 `AppDelegate+UIHelper` 观察 `ShelfStore.didChangeNotification` 并在 helper 正跑着时转 `shelfDidChange`（没开窗口时不因这条通知把 helper 拉起来）
- **首次引导**：窗口在 helper 里建（各槽位配置读 `UserDefaults`），「打开设置…」在 helper 内直接开设置窗并切到「通用」页（两个窗口同一进程）；「知道了」/ 关窗写标记仍在 helper（`FirstLaunchGuide.markSeen()`，主进程下次启动读得到）；主进程 `showFirstLaunchGuide()` 只发 `openGuide`
- **OCR 结果面板**：主进程 `OCRSelectionService` 保留识别 / 降级选区图 / 后台精确任务与「关窗后把键盘还给谁」（遮罩 / 编辑器）的状态，把原来进程内 `OCRResultPanelController` 换成 `showOCRResult` 命令，按自增 `session` 与 helper 的 `ocrRefine` / `ocrPanelClosed` 配对（过期会话事件直接忽略）；helper 用 `TranslationService.makeTranslator()` 建面板（系统翻译面板整套跟着进 helper）；「精确识别」进度 / 结果 / 失败以 `ocrRefineState` 回给 helper 显示；历史窗触发的 OCR 失败以 `ocrError` 让 helper 弹同样的提示框；新结果顶掉旧面板由 helper 静默收掉旧面板（不回调 onClosed）；面板关掉后 helper 把键盘还给 helper 里原来的窗口（历史窗等），主进程同时还给自己这边的遮罩 / 编辑器
- **生命周期**：第一次要开这四个窗口之一时才拉起 `--ui-helper`；一个 helper 进程承载所有窗口；最后一个窗口关闭后等 `UIHelperProtocol.idleExitDelay`（3 秒）没有新窗口就 `exit(0)`（主进程 `terminationHandler` 清引用，下次开窗重新拉起）；主进程退出 `applicationWillTerminate` 关 stdin → helper 读到 EOF 立即退出；helper 崩溃 / 被杀 → 主进程不崩不卡（`onExit` 清镜像，下次开窗重拉）；helper 侧只承一个 `NSApplication` 的 accessory 事件循环，窗口行为、Esc / 回车、⌘Q（沿用主进程原先的 accessory 激活方式）、无障碍标识都沿用原控制器
- **测试**：新增 `Tests/Capabilities/UIHelper/UIHelperTests.swift` 134 项（入口判定、协议常量、全部命令 / 事件 / 回应的编解码往返、坏输入拒收、切行缓冲、矩形 / OCR 档位 / 登录项状态换算、`response` 装配、窗口开合状态机、回应等待盒的时序 / 超时 / 取消）；`L10nTooltipTests` 等未新增文案（复用既有文案，9 份 `L10nCatalog*` 不变）；全量 80 组 / 9788 项，`bash scripts/test.sh --check-docs` 通过；`xcodebuild -configuration Debug CODE_SIGNING_ALLOWED=NO build` 通过；`docs/TESTING.md` / `ARCHITECTURE.md` / `MEMORY.md` / `AGENTS.md` 已同步
- 真机冒烟（主屏 4K 2x，带临时环境钩子的临时源码副本 Release 构建，测完已还原 /Applications 1.0.79）：主进程按时间表依次 开设置 → 关 → 开历史 → 关 → 开引导 → 关 → showOCRResult → 关 → 再开设置 → 关；每轮 `windowOpened` / `windowClosed`（OCR 为 `ocrPanelClosed`）事件齐全，最后一窗关闭后 helper 约 3.1s 自行退出、下次开窗拉起新 helper（5 个不同 pid，结束 0 残留）；`setLaunchAtLogin` 同步请求 / 回应往返正常（主进程收到 query、helper 拿到 `launchState=enabled` 并正确显示开关）；在 helper 窗口里合成 ⌘Q → helper 最小主菜单 → `requestQuit` → 主进程走正常退出、helper 随 stdin EOF 退出；主进程 `phys_footprint` 基线 21.2MB、全程最大 22.4MB（开这四类窗口不涨窗口级大块），helper 各轮峰值 29.7（设置「通用」页）/ 42.6（历史）/ 28.7（引导）/ 25.5（OCR 面板）/ 28.9（再开设置）MB，退出即归还
- 未验证：`applyHotKey` / `deleteShelfEntry` 的真机点击（只验证了同一条同步 RPC 通道的 `setLaunchAtLogin`）、热键录制时的 `setHotKeysSuspended` 暂停 / 恢复、语言与状态栏图标切换回传、历史窗的删除 / 编辑 / 贴图 / OCR / Finder 显示、OCR 结果面板的「精确识别」与翻译浮窗、跨进程 `NSApp.activate` 抢焦点与键盘焦点归还的观感、VoiceOver 与多屏 / 全屏 Space 行为

### 优化（录屏的控制条 / 红框 / 点击光圈 / 实时标注 / 音量表 / 按键监听 / 录后预览裁剪搬进 `--record-helper` 子进程）

- **录屏相关 UI 窗口全部搬进录屏 helper 子进程**（`RecordHelper`；主进程 `RecordingFlowController` 不再持有这些窗口，录制 / 预览期间窗口控件、预览窗 AVPlayer / GIF 解码等缓存都算在 helper 头上；helper 随流程结束退出，内存全还给系统）：
  - 搬走的 UI：`RecordingControlPanel`（选区就绪态控制条 + 倒计时「N 秒后开始录制 / ✕」）、`RecordingFramePanel`（倒计时红框常驻 / 录制中每 5 秒闪一下）、`ClickHighlightController`（点击光圈）、`RecordingAnnotationController`（画布 + 工具条，标注直接写 helper 自己的 `RecordingOverlayState`，不再每笔过管道）、`RecordingAudioMeterController`（helper 用本地 `recorder.onAudioLevel` 峰值直接驱动）、`RecordingKeystrokeMonitor`（按键直接写 helper 的叠加层，不再每按一下过管道）、`RecordingPreviewWindowController`（AVPlayer / GIF 逐帧 / 裁剪条：播放、自动播放偏好、分割 / 剪掉此段 / 恢复全程 / 保存 / 丢弃）
  - 留在主进程：`RecordingFlowController` 状态机、倒计时计时、权限判断与系统弹窗、状态栏红色停止项（`RecordingStatusItemController`，菜单栏项按约定留主进程）、保存面板（`NSSavePanel`）、落盘 / 裁剪导出（`RecordingExport` → 一次性 `ExportHelper`）、直存目录 / 剪贴板后的轻提示（`RecordingOutputToastPresenter`）
  - **helper 生命周期**：第一次需要 UI（选区就绪控制条 / 倒计时 / 开录）时懒拉起 → 选区控制条 → 倒计时 → 录制 → 录后预览共用同一个 helper；`stop` 不再自动关 helper（预览窗还在 helper 里），预览保存 / 丢弃 / 关闭后主进程关 stdin → helper 读到 EOF 退出（空退出兜底 1.5s 也把控制条 / 预览算作「有 UI」，不会在预览期间自退）
- **协议**（`Capabilities/Recording/RecordHelperMessages.swift`，JSON Lines，原有请求-响应语义不变）：
  - 主进程 → helper 新增 UI 命令：`controlReady`（选项 + 选区 + 屏幕可见区域）/ `controlCountdown`（秒数）/ `controlCountdownUpdate` / `controlClose`、`frameSteady` / `frameFlashing` / `frameClose`、`clickHighlightStart` / `clickHighlightStop`、`annotationStart` / `annotationStop`、`audioMeterStart` / `audioMeterStop`、`keystrokeMonitorStart` / `keystrokeMonitorStop`、`previewShow`（`RecordingResult` + 格式 + 文件大小）/ `previewSetTrimming` / `previewClose`
  - helper → 主进程新增 UI 回执：`controlStart`（带回面板当前选项，主进程拿它开录并存盘）/ `controlStop` / `controlCancel` / `controlOptions`、`previewSave`（带回 `RecordingTrim` 裁剪区间）/ `previewDiscard`
  - `RecordingTrim` / `RecordingTrimSegment` 增加 `Codable`（空 `segments` 解码回退单段占位）；新增纯状态机 `RecordHelperUIState`（哪些 UI 命令已发、是否还有 UI 挂着 → 决定 helper 能不能退）
- **主进程改动**：`RecordHelperClient` 增加 UI 命令方法与 UI 回执回调（`onControlStart` / `onControlStop` / `onControlCancel` / `onControlOptionsChanged` / `onPreviewSave` / `onPreviewDiscard` / `onUnexpectedUIExit` / `onHelperClosed`）；`stop()` 不再自己关 stdin（由流程 `releaseHelperIfIdle` / `closeIfIdle` 决定，避免预览窗还没开就把 helper 关掉）；helper 起不来 / 意外退出且还有 UI 挂着（选区控制条 / 预览窗）时回调 `onUnexpectedUIExit` → 流程收尾 + 弹一次错，录制中丢进程仍走 `onStreamFailure`；预览的保存 / 裁剪导出 / 保存面板 / 丢弃删临时文件全留在主进程逻辑（按 `previewSave` 事件的 trim 走 `RecordingExport.trimmed`）；`RecordingControlPanel` 增加 `visibleFrame` 版 `showReady` / `showCountdown` 与 `currentOptions`；`RecordingFlowController+Alerts` 与输入监控授权提示改用 `AlertPresentation.runModalAboveOverlay`（控制条 / 红框在 helper 进程的 screenSaver+1 层级，弹窗必须抬层级才盖得住）
- 测试：`RecordHelperTests` 160 → 251 项（新增：UI 命令 / 事件 JSON Lines 往返、`RecordingTrim` Codable 往返与坏载荷拒收、`RecordHelperUIState` 状态机、客户端 + 假 helper 脚本端到端——UI 命令按顺序落盘 / 控制条 `controlStart` 事件带回选项 / `stop` 后 helper 不被关掉 / 预览开着时 `closeIfIdle` 不关而 `closePreview` 后 EOF 退出并回调 `onHelperClosed` / `previewDiscard` 自动收尾 / helper 起不来只回调一次 `onUnexpectedUIExit`）；全量 79 组 / 9745 项，`bash scripts/test.sh --check-docs` 通过；`docs/TESTING.md` 已同步
- 未验证：真机端到端（helper 里控制条的鼠标 / 键盘焦点与下拉菜单、预览窗激活与空格 / Esc、裁剪保存、录屏期间主进程 `phys_footprint` 实测收益）；本分支只跑了单测 + 类型检查 + Debug 构建

### 优化（设置窗口默认打开「通用」页）

- **设置窗口默认页从「截图」改为「通用」**：`SettingsWindowController.selectedPage` 默认值改成 `.general`（`UI/SettingsWindowController.swift`）；侧栏顺序不变（截图 → 录屏 → 标注 → OCR → 快捷键 → 通用），其它页照常点侧栏进入；首次打开设置窗先建控件最少的一页（「截图」页有 9 个 `NSPopUpButton` + 3 个复选框，首开多 ~2.8MB），后续切页仍按需构建。首次引导里的「打开设置…」仍定位到「通用」（`switchPage(to: .general)` 此时为空操作）；无测试 / 文档断言过旧默认页
- 文档：新增 `docs/MEMORY.md`（内存地板线与测量口径 + 可释放性编码规范，数字口径为 main `026394a` / v1.0.81 在 4K 2x 主屏的 `phys_footprint` 实测），并在 `README.md` / `README.en.md` / `AGENTS.md` / `docs/DEVELOPMENT.md` 加索引与约定引用

### 优化（合成 / 拼接 / 壁纸 / 紧致拷贝的整幅位图改走 mmap 画布：可 munmap 真释放，不再落 Malloc Large）

- **`CanvasBuffer` 支持自定义位图布局 + 一次性渲染输出**：新增 `bitmapInfo`（默认仍是 `premultipliedLast` RGBA，原有画布 / 帧缓冲行为不变）与 `CanvasBuffer.renderImage(width:height:colorSpace:bitmapInfo:draw:)` —— 像素放进 mmap 临时文件画布、`makeRenderContext()` 建画布上的 `CGContext` 交给调用方画、`finishRender()` 后 `makeCGImage()` 零拷贝导出；建不出映射（极端尺寸）时退回旧做法（堆上 `CGContext(data: nil, bytesPerRow: 0)`，行为不变）。4K 整幅一张约 31.7MB，此前落在 `Malloc Large`，释放后系统也不回收；改后是文件映射的干净页，图释放即 `munmap` 还给系统
- **以下整幅渲染点从 `CGContext(data: nil)` 换成 `CanvasBuffer.renderImage`（输出逐字节不变，色域沿用原来的 `PixelColorSpace` 透传）**：
  - `MultiWindowCompose.compose`（多窗口平铺画布，整屏 / 4K）与 `MultiWindowCompose.maskedImage`（按遮罩出图，整屏冻结图尺寸）
  - `CrossScreenCombine.compose`（跨屏拼图，多屏画布常接近整屏 4K）
  - `ScreenCapturer.stitch`（跨屏选区拼接画布）
  - `DesktopWallpaper.image`（桌面壁纸底板，整屏大图）
  - `CGImageCompactCopy.make`（OCR 超时降级保留到结果浮窗关闭的紧致拷贝：保持 BGRA 预乘布局与源图色域，整屏选区 4K 约 31.7MB 常驻块改 mmap）
- 评估后**不改**的整幅分配：`PixelBuffer(cgImage:)` / `ImageTranspose.transposed` / `OutputTransform.mirrorHorizontally` / `rotateClockwise` 的 `[UInt8]` 整幅数组（`PixelBuffer` 是值类型 `Equatable` / `Sendable`、按 `pixels` 数组读写，换 mmap 存储波及面大、风险高，留待单独评估）；`SelectionView.renderBitmap`（图层 `contents` 位图，CA 合成时仍会拷进自己的 backing store，且标注拖动每条事件都重画、每次建临时映射不划算）；`ThumbnailNotificationController.thumbnail`（最长边 ≤320px 小图）；`AnnotationPainter.drawMosaic` 取样小图（马赛克块尺寸）；`VisionOCRRecognizer.writeRawInput`（OCR helper 子进程内一次性，进程退出即释放）；`drawGaussianBlur`（CoreImage 路径）
- 测试：`CanvasBufferTests` 98 → 110 项（`renderImage` DeviceRGB / P3 输出与旧堆上 context 逐字节一致、色域 / 位图布局透传、BGRA 预乘画布原始字节一致、零尺寸不回调绘制）；`MultiWindowCaptureTests` 107 → 109 项（`compose` / `maskedImage` 逐字节等值参照）；`CrossScreenCombineTests` 65 → 66 项、`CrossScreenStitchTests` 32 → 33 项（与旧堆上 context 逐字节一致）；`CGImageCompactCopyTests` 21 → 25 项（BGRA8 预乘布局、sRGB 色域、provider 字节数、原始字节与旧堆上 context 一致）；全量 79 组 / 9654 项，`bash scripts/test.sh --check-docs` 通过；`docs/TESTING.md` 已同步计数与说明
  - 未验证：真机内存实测（只跑单测与逐字节等值对照，未量 `phys_footprint`）；`DesktopWallpaper` 无单测（依赖 AppKit / 当前桌面壁纸），仅类型检查通过

## [1.0.81] - 2026-12-29

### 修复（三个 helper 客户端的「异步写 stdin + 直接关管道」竞态换成串行写通道）

- **贴图 / 导出 / 录屏 helper 客户端统一改用裸 POSIX fd 的串行写通道**（同长截图分支 `a2bfb1d` 的 `LongCaptureHelperWriteChannel` 方案）：`send` 把 JSON 行排到写队列异步写，另一处直接 `close()` 关 stdin 的 `FileHandle` 时，排队的写命中已关句柄会抛 `NSFileHandleOperationException`（ObjC 异常，Swift 的 `try` 拦不住）→ SIGABRT。新增 `Domain/HelperWriteChannel.swift`：`HelperWriteChannel` 把写与关排进同一条串行队列严格 FIFO（`send` 一定先写完、`close` 才关管道）、关后 `send` 直接丢弃、`F_SETNOSIGPIPE` + 写失败丢弃绝不抛异常、`close` 幂等、`deinit` 兜底关 fd；`HelperStdinChannel` 负责把 `Pipe` 的写端 dup 一份（`CLOEXEC` 防被 helper 继承）交给写通道并立刻关掉 `Pipe` 自带的写端（`attach` 前 `close` 会立刻关、`attach` 幂等）
- **`PinHelperClient`**：`send` / `stop()` / `deinit` 都走 `HelperStdinChannel`；退出收尾前刚发的 `clampToScreens` 等命令先写完再关管道
- **`ExportHelperClient`**：删掉 `stdinLock` 与直接 `FileHandle.write`；`run()` 成功后 `attach`，取消先到（`stopIfRequested` / `requestStop` 的 `closeStdin`）与写请求走同一通道 FIFO，取消先到时请求直接丢弃、helper 读到 EOF 退出
- **`RecordHelperClient`**：`send` / `closeHelper()` / `handleProcessExit()` / `deinit` 都走 `HelperStdinChannel`；`closedByUs` 只拦新 `send`，已排队的写在关管道前先写完
- `PinHelper` / `RecordHelper` 的隐藏参数与环境标记常量抽进各自 `*HelperMessages.swift` 的 `PinHelperProtocol` / `RecordHelperProtocol`（同 `LongCaptureHelperProtocol`；`PinHelper` / `RecordHelper` 原 API 转发不变），`PinHelperClient` / `RecordHelperClient` 增加单测注入假 helper 的 `init(executableURL:arguments:environment:)`
- 测试：新增 `Tests/Domain/HelperWriteChannelTests.swift` 27 项（写通道 10 项 + `HelperStdinChannel` 7 项 + 贴图 / 录屏客户端端到端「send 后立刻关」断言）；`ExportHelperTests` 补 1 项取消与请求写竞态（12 轮错峰取消，159 → 160 项）；全量 75 组 / 9365 项，`scripts/test.sh --check-docs` 通过；`docs/TESTING.md` 已同步
- 未验证：锁屏 / 真机端到端（只跑单测与假 helper 脚本，没做真机录制 / 贴图 / 导出）；长截图分支合并后已把它的写通道换成这个共享的 `HelperWriteChannel` / `HelperStdinChannel` 去重（自带的 `LongCaptureHelperWriteChannel` 已删除）；OCR helper 不写 stdin（请求走文件参数）、更新器子进程不写 stdin，审计过无同类问题

### 修复（长截图收尾时偶发崩溃：`send(stop)` 与关管道抢跑）

- **修掉 `LongCaptureHelperClient` 发送 / 关闭 stdin 的竞态**：`finish()` 先 `send(stop)`（异步排在写队列上），紧接着 `stop()` 在调用线程直接 `close()` 同一个 `NSFileHandle` —— 写队列轮到写时命中已关句柄，`NSFileHandle` 直接抛 `NSFileHandleOperationException`（Swift 的 `try` 拦不住 ObjC 异常）→ SIGABRT。真机端到端复现：7 次干净收尾崩 2 次（取消 / 完成，~29%），崩溃栈在 `LongCaptureHelperClient.send` 的写闭包；取消 / 完成 / 保存 / helper 掉线收尾都走这条路径
  - 改法：写通道用共享的 `HelperWriteChannel` + `HelperStdinChannel`（`Domain/HelperWriteChannel.swift`，裸 POSIX fd 不碰 `NSFileHandle`；本分支原先自带的 `LongCaptureHelperWriteChannel` 在合并时去重删除）—— `client.run()` 起来后 `attach` 把 stdin 写端 `dup` 一份（`CLOEXEC` 避免 helper 继承写端导致收不到 EOF，`NOSIGPIPE` 让对端没了时写只是失败）并关掉 `Pipe` 自带的写端；**所有写和关闭都排在同一条串行队列上按 FIFO 执行**：`send(stop)` 一定先写完、`close()` 才关管道；关掉之后再来的 `send` 直接丢弃；对端已退出（EPIPE / 坏 fd）写失败静默丢弃，不会抛 NSException、不触发 SIGPIPE
  - `LongCaptureHelperClient.stop()` 幂等（`stopped` 标记，重复 stop/finish 只关一次管道），`deinit` 兜底关写端；helper 已经死了 / dup 失败 / stop 早于 run 都安全（消息丢弃，靠 `onExit` 收尾）
  - 测试：`LongCaptureHelperTests` 115 → 132 项（新增写通道 17 项（改用共享 `HelperWriteChannel`）：真实管道上 `send(stop)` 紧跟 `close()` 不丢、关管道后对端立刻 EOF、多条消息 FIFO、`close` 后再 `send` 丢弃、重复 `close` 幂等、对端已关 EPIPE 不崩、deinit 关写端、多线程并发 `send`+`close` 每行完整、100 轮 `send(stop)+close` 全部完整收到）；全量 75 组 / 9470 项（合并前分支口径）；`docs/TESTING.md` 已同步

### 优化（长截图的抓帧 / 配准 / 画布搬进 helper 子进程）

- **长截图会话整体搬进 helper 子进程**：SCStream 连续抓帧 / 轮询抓帧、PTS 帧环（`CVPixelBuffer`）、mmap 帧缓冲、`CanvasBuffer` 画布、重配准中间缓冲、预览缩略图生成全部挪进 `--longcapture-helper` 子进程（同 `--ocr-helper` / `--pin-helper` 范式：同可执行文件 + 隐藏参数 + `TSHOT_LONGCAPTURE_HELPER=1`），主进程只留选区边框遮罩、左侧预览面板、滚轮方向提示与导出。会话结束 helper 退出，这些内存全部归还系统
  - **协议**（`Capabilities/LongCapture/LongCaptureHelperMessages.swift`，JSON Lines，与 `PinHelperWire` 同款）：主进程 → helper：`start`（displayID / 选区 / 贴图窗口白名单 / 浮窗排除号 / 预览尺寸 / `StitchConfig` / 0700 私有工作目录）、`hintDirection`、`pause` / `resume`（保存面板打开期间暂停，暂停时放掉「上一帧」与预览缩略图，恢复时清暂停期残留帧）、`export`、`stop`；helper → 主进程：`canvas`（版本号 / 画布尺寸 / 方向 / 是否达上限 / 连续失败数 / 对齐风险 / 抓帧错误 + 预览缩略图文件路径，**不回传整幅画布**）、`fatal`、`exported` / `exportFailed`
  - **预览**：helper 把面板视口大小的缩略图（~1MB RGBA8）按版本号奇偶双槽原子写（`preview-0/1.rgba`，临时文件 + rename），主进程按事件里的版本号映射读回造 `CGImage`；预览事件只在拼入新内容 / 抓帧出错时发（与旧控制器一致，空闲帧不打扰 UI）
  - **成品**：`完成 / 贴图 / 保存` 时主进程发 `export(requestID:path:)`，helper 在子进程里用 `ScreenshotOutput.write` 把整幅画布编码成 PNG 写到工作目录里的 `export-N.png`（路径必须在工作目录内，`..` / 兄弟目录前缀一律拒绝），主进程 `CGImageSource` + `shouldCache: false` 懒解码读回；后续剪贴板 / 贴图 / 保存 / 暂存流程不变
  - **失败兜底**：helper 意外退出（崩溃 / 被杀 / 起不来）→ 客户端把所有挂起导出请求以 nil 结束（不卡导出 Task），主进程关浮窗、删工作目录、弹「长截图拼接进程意外退出，请重试。」并回调结束；helper 报 `fatal` 同样收尾弹错；主进程退出 / `finish()` 发 `stop` 并关 stdin，helper 读 EOF 立刻退出（不留孤儿进程）
  - **行为不变**：开始 / 滚动自动拼接 / 完成后写剪贴板 / 贴图 / 保存（取消后恢复继续拼）/ 取消、流式抓帧失败自动回退轮询、流停摆看门狗、首帧边框自检、多屏（按 `displayID` 在 helper 里找对应 `NSScreen`）、四方向滚动、停住不动不误拼、暂停 / 恢复帧状态清理，逻辑与阈值原样搬进 `LongCaptureEngine`（`Capabilities/LongCapture/LongCaptureEngine.swift`）
  - **新增文案**（9 种语言译文齐全）：长截图拼接进程意外退出、无法启动长截图拼接进程
  - 测试：新增 `LongCaptureHelperTests` 115 项（入口判定 / 文件名与工作目录路径校验 / 方向映射 / 全命令与事件 JSON Lines 往返 / 行缓冲 / 矩形换算 / `StitchConfig` 宽容解码 / 导出请求表 / 生命周期判定），修复收尾竞态后再加写通道 17 项（132 项）；`L10nTooltipTests` 142 → 143 项（每语言 916 → 918 条，含导出 helper 与长截图 helper 新增文案）；全量 75 组 / 9470 项；`docs/TESTING.md` 已同步计数与说明
  - 未验证：真机端到端与内存收益未实测（本轮只跑了类型检查 + 纯逻辑断言）

### 优化（长截图配准的场 / 积分图 scratch 改 mmap 缓冲：取消后不再留十几 MB 大块）

- **`BlockRegistration` 的 Context 大数组改成匿名 mmap 的 `ScratchBuffer<T>`**（容量只增不减，会话结束 `release()` / `deinit` 时 `munmap` 立即把页还给系统）：原先这些场 / 积分图是 Swift `Array`（`[Double](repeating:count:)`，单块 2~4MB，属于 malloc large allocation）。每帧建 Context 时 `fillIntegrals` / `fillTextureIntegrals` / `fillDownsampleGray` 按 `count != 需要` 精确重建：方向未定的一帧会轮试纵向 + 横向（转置）两种形状、固定底栏检测又会让帧高小幅抖动 → 同一份 scratch 在 2~4MB 的两种尺寸之间每帧反复重分配（隔离探针同一 scratch 跑 16 帧：24 次重分配）。而 freed 的 large 块留在 `Malloc Large (empty)` 里页仍是 dirty、照样算 footprint，系统不回收（`malloc_zone_pressure_relief` 返回 0）——长截图取消后就是 2.5~4.2MB × 3~4 块、约 10~25MB 的残留
  - 改法：`RegistrationScratch` 的 6 个数组（baseField / frameField / integral / integralSq / textureH / textureV）换成 `ScratchBuffer<Float>` / `ScratchBuffer<Double>`；容量只在不够时重新 mmap（旧映射先 munmap），形状变小只覆写前缀、不重分配；三个填充函数改成 `ensureCapacity` + 前缀覆写（第 0 行 / 第 0 列仍显式清零，不依赖新页是零页）。`Context` 持有这些缓冲的引用（与原来共享数组同一生命周期：`ScrollStitch.align` 内用完即放）
  - `baseField` 跨帧增量续用的形状判定从「`count == gridLines × gridCols`」改成显式的 `cachedGridLines / cachedGridCols`（容量复用后 `count` 不再等于需要大小）；形状变了（纵 ↔ 转置、帧高抖动）就回退整段降采样，不会读错行。`invalidate()` 一并清掉这两个缓存
  - 隔离实测（探针进程，region 2000×1300：纵向形状 integral 326551 项 / 转置形状 436218 项；同一 workload = 方向未定轮试 8 帧 + 帧高抖动 8 帧，各跑 2 次）：旧实现 24 次重分配，workload 结束、scratch 释放后 `phys_footprint` +34.1 / +36.6MB（`vmmap`：8 块 `Malloc Large (empty)` 共 23.3MB resident）；新实现 2 次映射（先纵向容量、再长到转置容量），结束后 +0.81 / +0.81MB、无 `Malloc Large` 残留
  - 结果一致性：旧实现（d1df81d）与新实现差分对拍 11 个场景（向下 / hint 快路径 / 不等步长 / 顶底固定条带 / 宽帧 / 向上 / 向右 / 向左 / 帧高抖动 ×2）逐帧结果与最终画布像素摘要完全一致
  - 未做：积分图没从 `[Double]` 换成 `[Float]`（平方和量级 ~1e10，Float 24 位尾数不够，窗口方差做差会丢精度）；真机长截图取消后的端到端内存复测未做（本机锁屏 + 虚拟屏测量留待集成后统一跑）
- 测试：`LongCaptureSessionTests` 98 → 116 项（`ScratchBuffer` 容量 / 不重映射不清数据 / 扩容零页 / `release` 归零可再申请；同一份 scratch 纵向 → 转置 → 切回纵向不重分配且结果与无 scratch 一致；`noteAppended` 增量平移、`invalidate()` 丢缓存后结果一致）；全量 74 组 / 9355 项；`docs/TESTING.md` 已同步计数与说明

### 优化（设置 / 历史窗按需加载 + 字体选择按需精简：不再一开窗就把别的页的控件和全量字体表建好）

- **设置窗控件按需创建**：`SettingsWindowController` 里 17 个 `NSPopUpButton` / 7 个 checkbox / 文件名输入框 / 10 个 `HotKeyRecorderView` 从构造期全部 new 改为懒建——属性名不变（改成首次访问才创建的存储属性，`stored` / `recorder(_:)`）；首次打开仍是默认「截图」页，外观与交互不变，只是不再预建其它页的控件。配套：`windowDidBecomeKey` 只同步已建出的通用页复选框；快捷键冲突校验在录制框没建时走 config provider 读当前配置；`cancelHotKeyRecording` 只取消已创建出来的录制框（不强行懒建）；快捷键页的录制框行数组提到闭包外（避免类型检查器在 `shortcutSections` 上爆诊断）。按 #19 克隆实测预计首次开窗 −0.64MB（「构造期预建未用控件」那一项；默认页仍按任务要求保持「截图」页，换轻页会改默认选中页所以没动）
- **字体选择按需 + 精简**：新增 `Domain/FontCatalog.swift`——字体菜单 / 下拉默认只列 21 个常用家族（当前字体不在常用表且系统有则补在最前；按 `localizedName` 显示），完整系统字体列表放进「更多字体…」子菜单、**子菜单第一次展开（`menuNeedsUpdate`）才调 `NSFontManager.availableFontFamilies`** 枚举；选区工具栏字体菜单（`SelectionView.showFontMenu`）与遮罩水印面板字体下拉（`WatermarkPanelController`）共用一份实现。水印面板打开时下拉框只显示当前字体一行（不再一开面板就枚举全量字体）；点击展开时铺常用字体（「更多字体…」子菜单鼠标悬停才填）。独立实测（本进程 footprint）：全量枚举 `availableFontFamilies` +10.0MB、再逐个取 `localizedName` +3.1MB、307 项 `NSPopUpButton` 合计 +15.4MB（空下拉本身 1.6MB，即旧 `fillFontPopUp` 约 +13.8MB 且常驻）；常用 21 项过滤+本地化 ≈ +1.0MB → 首次开面板预计省 ≈13.6MB，首次点开字体菜单 / 下拉省 ≈12MB（只要不展开「更多字体…」全量列表就不会付这笔钱）
- **历史窗空态不再预建网格**：`HistoryWindowController` 的 `NSCollectionView` + `NSScrollView` 改成第一次真有截图要显示时才建（`installGridIfNeeded()`），空历史开窗只显示空态（按 #19 克隆实测 −0.47MB）；有截图时首次 `reload()` 现建并选中最新一张，窗口开着时新截图入库 / 右键 / 键盘 / 拖拽 / 关窗清理都改走可选网格（未建时跳过）
- **文案**：新增「更多字体… / More Fonts…」9 种语言译文（`L10nCatalog*` 每语言 917 → 918 条）
- 测试：新增 `FontCatalogTests` 24 项（常用表 / 当前字体补齐 / 菜单只铺常用项 + 子菜单展开前为空 / 展开后才填完整列表并排除常用项）；`L10nTooltipTests` 译文条数 918 + 新增「更多字体…」9 语言译文断言（+1 项）；全量 75 组 / 9362 项；`docs/TESTING.md` 已同步计数与说明
  - 未验证 / 不做：设置窗改动沿用 #19 克隆法估算（未在真机 App 里重测首开 footprint）；水印面板字体下拉与选区字体菜单的真实鼠标弹出交互（菜单结构 / 内容有单测和独立内存实测，鼠标点击路径未在解锁桌面回归）；首次引导窗未改（#19 实测把热键卡合并自绘只省 0.49MB、结构改动大，不做）

### 修复（OCR 超时降级后不再拖住整屏快照 32MB）

- **OCR 超时降级留下的选区图改存紧致拷贝**：`OCRSelectionService.recognizeWithFallback` 超时降级时 `fallbackCropped` 原先直接存 `box.current`——那是整屏冻结快照 `cropping(to:)` 出来的裁剪图，与整屏 IOSurface 共用 provider（4K 约 32MB），结果浮窗不关就一直释放不掉（「精确档超时降级」是默认路径，属常态）。现在降级时先经新增的 `Domain/CGImageCompactCopy.swift` 把选区图拷成只含选区像素的独立位图（BGRA 8 位预乘、沿用源图色彩空间，逐像素一致；拷贝失败才退回原图）再存，整屏快照随遮罩 / 识别任务释放；「精确识别」重试、复制 / 翻译（用结果文本）行为不变
- **`OCRHelper` 读整张 RGBA 输入改 `.mappedIfSafe`**：helper 子进程加载 `input.rgba`（一张 4K 选区十几 MB）不再整份读进自己的堆，改文件映射按页读
- **`CaptureFlowController` 入库后放掉整屏源图引用**：`performConfirmAction` / `saveToDirectory` / `promptSave` 里的 `sourceImage`（未标注时就是冻结快照 `previewImage`，4K 约 32MB IOSurface）只在 `addToShelf` 写可编辑文档时用，入库后置 nil，后续自动保存 / 缩略通知不再攥着整屏快照（调用方 `result.sourceImage` 那份引用未动）
- 测试：新增 `CGImageCompactCopyTests` 21 项；全量 75 组 / 9358 项；`docs/TESTING.md` 已同步
- 未验证：真机内存读数；OCR 降级 → 点「精确识别」的端到端 UI 流程（单测只覆盖紧致拷贝函数与降级留图语义）

### 修复（导出 / 合成位图不再写死 DeviceRGB：P3 屏截图导出不再丢色域）

- **导出 / 合成的输出上下文改用源图色彩空间**：抓屏源图（`ScreenSnapshot.previewImage`、选区裁剪图、窗口抓图、长截图流帧）带的是屏幕真实色域（Display P3 / 显示器 ICC），此前导出 / 合成的 `CGContext` 一律写死 `CGColorSpaceCreateDeviceRGB()`，CG 会按「源色域 → DeviceRGB」把像素转换一遍——输出色域变窄、像素值被改写，P3 屏截图导出后鲜艳颜色变淡。新增 `Domain/PixelColorSpace.swift`：源图有 RGB 色彩空间就原样透传（上下文与源图同色域 → CG 不做色彩转换，像素逐字节不变；输出 `CGImage.colorSpace` 带源色域，PNG / HEIC / TIFF / 剪贴板按 ICC 写出去），源图非 RGB / 拿不到时回退 `DeviceRGB`（与改动前完全一致）；多源合成按摆放顺序取第一张可透传的 RGB 色域，其它来源由 CG 转换到它（合成图只能有一个色域）
  - 改动位置：`AnnotationRenderer.render`（烧标注 / 水印）；`AnnotationPainter` 马赛克取样小 context（跟随父上下文色域，父上下文没色域时跟随源图）；`MultiWindowCompose.compose` / `maskedImage`（窗口图优先于壁纸底板）；`CrossScreenCombine.compose`（按放置顺序取首张）；`ScreenCapturer.stitch`；`DesktopWallpaper`（壁纸底板沿用壁纸图色域）；`OutputTransform` + `PixelBuffer`（`init(cgImage:)` / `makeCGImage` / 旋转翻转 / 转置，整图旋转 / 翻转导出不再掉色域）；`CanvasBuffer`（新增 `colorSpace`，`replace(with:)` 的绘制上下文与 `makeCGImage` / `makePreviewCGImage` / `makeTransposedCGImage` / `toPixelBuffer` / `view` 都按画布色域）；`LongCaptureSession` / `LongCaptureEngine`（长截图抓帧搬进 helper 后帧缓冲在 `Capabilities/LongCapture/LongCaptureEngine.swift`：帧缓冲与画布沿用源帧 / 源图色域，scratch 复用要求色域一致）；`ScreenRegionStreamCapturer`（流帧 CGImage 带 `CVPixelBuffer` 的色域）；`RecordingCompositor`（合成 context 跟随原帧色域，叠加层按原帧色域换算颜色、原帧像素原样保留）；`ThumbnailNotificationController`（缩略图沿用原图色域）。遮罩叠加层的 `overlayBitmapColorSpace`（窗口色域）是另一套，未动
  - 行为变化：P3 / ICC 源图的以上路径输出 `CGImage.colorSpace` 由 `DeviceRGB` 变为源图色域、未绘制像素不再被转换；sRGB / DeviceRGB 源图输出色域与旧行为一致（`AnnotationPainterTests` 等原有逐像素断言未改动、全部通过）
  - 测试：新增 `Tests/Domain/ExportColorSpaceTests.swift` 72 项（透传 / 回退规则、各渲染入口输出色域与 P3 像素逐字节不变、sRGB / DeviceRGB 回退、`CVPixelBuffer` 色彩附件、录制合成按帧色域绘制标注），全量 75 组 / 9409 项；`docs/TESTING.md` 已同步
  - 未验证：真机 P3 / 自定义 ICC 屏端到端抓图导出（本次没跑真实抓屏，色域链路由构造的 P3 / ICC 测试图验证）；录制视频的编码色域（`AVAssetWriter` 输出设置 / 目标像素缓冲未加色彩标签，原帧没带色彩信息时仍按 DeviceRGB）；`AnnotationPainter` 高斯模糊的 CoreImage 中间色域未单独处理

### 优化（导出渲染输出改用 mmap 画布：4K 一张 31.7MB 不再进堆 / footprint）

- **`AnnotationRenderer` 的全幅输出从堆上 `CGContext(data: nil)` 改为 `CanvasBuffer`（mmap 临时文件）承载**：`CanvasBuffer` 新增 `makeRenderContext()`（在画布存储上建 RGBA8 预乘 `CGContext`，色域 = 画布色域）/ `finishRender()`（整幅标有效 + 异步回写），画完 `makeCGImage()` 零拷贝导出（导出图与画布共享映射存储，画布释放后图像照常可用）；建不出映射（极端尺寸）时退回原堆上 context / `ctx.makeImage()`，行为不变
  - 实测（独立进程，3840×2160 Display P3 premultipliedLast 位图填满后读像素，`proc_pid_rusage` phys_footprint）：堆路径持图 +32.3MB（释放后回落）；临时文件 mmap 路径持图 +0.8MB（文件页不计 footprint）；两种路径导出像素一致
  - 测试：`ExportColorSpaceTests` 覆盖 `makeRenderContext` / `finishRender`（画入与导出像素逐字节一致、带画布色域、非空画布拒绝再建）

## [1.0.80] - 2026-12-29

### 修复（遮罩里拖出选区时不再多复制一份 11.6MB 色域转换位图）

- **遮罩叠加层的离屏位图改按所在窗口的色域渲染**：`SelectionView.renderBitmap` 原来写死 sRGB 画叠加层位图（标注 / 水印 / 工具栏等 chrome / 悬停气泡四层），而 `fe6cff4` 起 `MaskWindow.colorSpace` 跟随所在屏的显示器 ICC 色域；窗口色域与位图色域不一致时 CoreAnimation 在 `Layer::prepare_contents` 里做一次整幅色域转换复制（`CA::Render::copy_image` → `CGContextDrawImage`）——遮罩里一拖出选区，chrome 层位图（约 2240×1296@2x）就多复制一份，`Malloc Large (empty)` 多一块 11.1MiB（11,616,256B），拖选时峰值多 ~33MB、Esc 后残留多 ~11MB
  - 改法：新增 `SelectionView.overlayBitmapColorSpace(for:)` 取视图所在窗口的色域（`window.colorSpace` → 回退 `window.screen.colorSpace` → 非 RGB / 拿不到时回退 sRGB），`renderBitmap` 用同色域建 8 位预乘 RGBA context（异常色域建不出 context 时回退 sRGB）；窗色域变了（换屏 / 视图晚于首次渲染才进窗口）清掉四层渲染键按新色域重画。颜色换算交给 CG/CA 的色彩管理，观感不变；历史编辑窗口（普通 NSWindow，默认色域随屏）同样按窗口色域画。`MaskWindow.colorSpace = screen.colorSpace` 保留不动
  - 实测（本机解锁，主屏 display 5 1920×1080@2x，RV100mini ICC；临时带 env 钩子的 release 构建，拖选区 `0.1,0.15,0.7,0.75` → Esc，phys_footprint）：`d1df81d` 基线拖选 88.1~89.2 / Esc 后 34.5~35.1MB，`Malloc Large (empty)` 有 11.1M 块；修复后拖选 54.8~55.7 / Esc 后 23.4~24.2MB，无 11.1M 块；无拖选两者都是 54.0 / 22.2MB
- 测试：无新增单测（AppKit 窗口色域行为），`bash scripts/test.sh --check-docs` 全量 72 组 / 9018 项通过；本次为真机端到端复测

### 优化（GIF / HEIC 导出搬到一次性 helper 子进程，主进程不再扛整段导出缓冲）

- **GIF / HEIC 动图导出（录后裁剪导出）改到一次性 helper 子进程里跑**：`RecordingTrimmer` 走 ImageIO 逐帧解码 + 整段编码缓冲，导出峰值随动图时长线性涨（实测 300 帧 960×540 GIF：进程内峰值 984MB，导完 5 秒后进程里还留着 984MB 不回落）。现在 GIF / HEIC 导出改成「输入文件 + 参数 → 输出文件」交给一次性子进程：同一个可执行文件 + 隐藏参数 `--export-helper` + 环境标记 `TSHOT_EXPORT_HELPER=1`（照 `--ocr-helper` / `--pin-helper` 的做法），主进程只发一行 JSON 请求、读 `progress` / `completed` / `failed` 事件；helper 导完就 exit，内存全还给系统
  - 新增 `Capabilities/Recording/ExportHelperMessages.swift`（`ExportHelperRequest`：输入 / 输出路径、格式、保留段、原片元数据 + 请求校验 `validationFailure()`；`ExportHelperMessage`：progress / completed / failed；JSON Lines `ExportHelperWire` + 增量切行 `ExportHelperLineSplitter` / `ExportHelperMessageBuffer`，坏行自动跳过）、`ExportHelper.swift`（`shouldRun` / `runAsHelperAndExit` + `ExportHelperServer`：读 stdin 请求行 → 跑 `ExportHelperJob.execute`（就是 `RecordingTrimmer.trimmed`）→ 写终态事件后退出；stdout 进度按 5% 节流）、`ExportHelperClient.swift`（`RecordingExport.trimmed`：GIF / HEIC 走 helper，MP4 / HEVC 仍在本进程；`ExportHelperClient` 管进程拉起 / 读事件 / 失败清理）
  - **生命周期**：一次导出起一个 helper；主进程把请求写成一行 JSON 进 stdin 并保持管道开着；helper 终态写出后立即 exit(0)；取消 / 主进程退出时关 stdin（helper 读到 EOF 立刻删半成品退出）+ SIGTERM，0.5s 仍未退升级 SIGKILL；helper 崩溃 / 没吐终态就退出 / 输出解析不出终态 → `RecordingError.trimFailed("导出子进程出错。")`，主进程删掉输出路径上的半成品；helper 回报的 `failed` 内层文案原样包进 `RecordingError.trimFailed`（失败提示与原来一致）；取消抛 `CancellationError`；「全程不裁剪」照旧原样返回、不拉 helper
  - `RecordingTrimmer.trimmed` 增加可选 `destination`（helper 指定输出路径）与 `onProgress`（GIF / HEIC 逐帧上报 0...1），默认参数下行为不变；`RecordingFlowController+Preview` 改调 `RecordingExport.trimmed`（预览窗「正在裁剪…」禁用态、失败弹窗、保存面板流程不变）
  - 实测（headless harness：同一份 GIF、同一区间，本机 `phys_footprint`；`main_peak` = 主进程峰值，`helper_peak` = helper 子进程自身峰值）：
    - 60 帧 640×360 GIF（7.5MB，裁 0.5–5.5s）：进程内 3.0 → **85.2** → 导完 5s 后 85.0MB；走 helper 主进程 3.0 → **3.8** → 3.8MB（helper 峰值 85.8MB，导完退出）
    - 300 帧 960×540 GIF（76.8MB，裁 1.0–29.0s）：进程内 3.2 → **984.2** → 导完 5s 后 984.0MB；走 helper 主进程 3.1 → **4.0** → 3.9MB（helper 峰值 984.3MB，导完退出）
    - 两条路径导出的元数据一致（duration 28.0 / frames 280），耗时相当（约 3:49 vs 3:44）
  - 新增 2 条文案（`导出子进程出错。` / `导出请求无效。`）并补齐 9 份译文表（914 → 916 条）
  - 测试：新增 `ExportHelperTests` 159 项（协议编解码 / 切行 / 校验 / 任务与进程内同口径 / 假 helper 脚本的各失败与取消路径 / `scripts/test.sh` 里测试可执行文件自己当真 helper 的进程级端到端），全量 73 组 / 9177 项；`docs/TESTING.md` 已同步
  - 未验证：沙盒内 App 走完整录屏 → 预览 → 裁剪的 GUI 流程（只跑了 headless harness 与 CLI 端到端，App 内 helper 子进程的沙盒继承未实测）；`xcodebuild test`（本组进程级 e2e 在 XCTest 宿主下自动跳过）；录制期的 `AnimatedImageVideoWriter`（`GIFVideoWriter.swift`，实时帧流不是文件→文件）仍在主进程，不在本次 helper 范围

### 优化（录屏主体搬进 helper 子进程，停止录制后内存全还给系统）

- **`ScreenRecorder`（SCStream + AVAssetWriter + 音频混合 + 摄像头画中画）整体搬到 helper 子进程**：新增 `Capabilities/Recording/RecordHelper.swift`（`--record-helper` + `TSHOT_RECORD_HELPER=1`，照 `--pin-helper` / `--ocr-helper` 的做法：同一个可执行文件在 `main.swift` 里起 accessory 的 `NSApplication`）；每段录制由主进程拉起一个 helper，停止 / 取消收尾完成后主进程关掉它的 stdin（helper 读到 EOF 即退；会话结束 1.5s 后也会自行退出，防主进程漏关留孤儿）。主进程只保留控制条 / 状态栏计时 / 录屏区红框 / 点击光圈 / 实时标注工具条 / 按键监听 / 音量表 / 录后预览与保存面板，`RecordingFlowController` 把 `ScreenRecorder.live(overlay:)` 换成 `RecordHelperClient.live(overlay:)`（属性 / 方法同名同语义：`start` / `stop` / `cancel` / `pause` / `resume` / `isRecording` / `isPaused` / `onAudioLevel` / `onStreamFailure` / 麦克风·摄像头降级原因）
- **IPC**：新增 `Capabilities/Recording/RecordHelperMessages.swift`（纯逻辑可单测）——`RecordHelperMessage`（command：start / stop / cancel / pause / resume / overlay / shutdown；event：startResult / stopResult / cancelDone / streamFailure / audioLevel）+ JSON Lines `RecordHelperWire` + 增量切行 `RecordHelperLineBuffer`；`RecordHelperErrorPayload` 把 `RecordingError` / 启动取消 / 未知错误跨进程往返（取消单列 kind，`ScreenRecorder.isCancellation` 照旧认）；`RecordingError` 新增 `.helperUnavailable`（文案「录屏进程意外退出：%@」+ 9 份译文表 914 → 915 条）；`RecordingRegion` / `RecordingOptions` / `RecordingResult` / `RecordingPixelSize` / `RecordingQuality` / `KeystrokeEntry` 补 Codable；`ScreenRecorder` 的启动取消错误提成两边共用的 `RecordingCancelledError`
- **失败兜底**：`RecordHelperSessionState`（主进程侧会话状态机，纯逻辑可单测）镜像 ScreenRecorder 生命周期（idle / starting / recording / stopping）、按请求 id 配对回应、支持启动中并发 stop / cancel；helper 崩溃 / 被 kill 时在途 start / stop 以 `.helperUnavailable` 失败，录制中额外回调 `onStreamFailure` → 流程照旧走停止收尾 → 删临时文件 → 弹一次「录屏失败：录屏进程意外退出…」；主进程退出（`applicationWillTerminate` → `RecordingFlowController.shutdownHelper()`）关 stdin + terminate，绝不留在录屏的孤儿进程
- **叠加层同步**：实时标注 / 键盘按键仍由主进程 UI 产生，`RecordingOverlayState` 新增 `onChange` / `exportedContent()` / `applyRemoteContent(...)`，主进程变化即用 `overlay` 命令同步给 helper（`start` 命令也带一份当前快照，防先于 start 的变化丢失）；摄像头画面由 helper 自己的 `AVCaptureCameraCapture` 采集写进 helper 的 overlay、不过管道（不传像素），`applyRemoteContent` 保留本进程摄像头帧
- **留在主进程的（说明）**：录后预览窗（`AVPlayer` + 裁剪 UI）没搬——录制已结束、临时文件已在磁盘上，留在主进程少一套跨进程文件 / 播放控制；控制条 / 状态栏 / 红框 / 点击光圈 / 实时标注工具条 / 按键监听 / 音量表都是纯 UI，本来就不在 `ScreenRecorder` 里
- **测试**：新增 `Tests/Capabilities/Recording/RecordHelperTests.swift` 160 项（消息往返、增量切行、错误载荷、会话状态机、overlay 导出 / 应用与 onChange 回调）；全量 74 组 / 9337 项（并入 main 后与 export-helper 的 159 项相加）；`docs/TESTING.md` 已同步计数与说明
- **真机端到端（解锁单屏 4K）**：全屏 4K 录制（4096×2304 / 88 帧，解帧正常）、选区录制 + 暂停 / 恢复（11.10s / 155 帧，暂停 2s 正确扣除）、取消（无成品文件、不残留录制状态）、录制中 `kill -9` helper（弹错误窗，关掉后可恢复再录）均通过；`phys_footprint`：全屏 4K 主进程录制中 156 → 96MB、helper 峰值 80 / 稳态 68MB、停后 1s 23.7MB（进程内基线 27.5MB）；选区 1920×1080 主进程 68 → 60MB、helper 25MB、停后 1s 残留 42.2MB vs 进程内基线 35.9MB（单次样本，偏高约 6MB）；**未覆盖**：麦克风 / 摄像头 TCC 授权在 helper 里的表现（端到端用 safe options 关掉了）、锁屏与多屏场景

### 优化（复制到剪贴板后不再每张常驻 +24.5MB）

- **截图 PNG / TIFF 编码改走「临时文件 + mmap」，编码缓冲不再落进进程堆**：`ScreenshotOutput.encode` / `pngData` / `tiffData` 原先用 `CGImageDestinationCreateWithData` + `NSMutableData` 在进程里编码（单份 4K PNG ~12.2MB / TIFF ~11.5MB），再 `as Data` 桥接整幅拷一份；写剪贴板时 NSPasteboard 会按引用 retain 这份 Data（系统行为，直到剪贴板内容被替换），但替换后释放的 ~12MB 级大块留在 `Malloc Large (empty)` 里既不还系统也不被下一张复用（`malloc_zone_pressure_relief` 返回 0、`leaks` 0）——**每张 4K 截图进程 footprint 永久 +~24.5MB**（实测 6 连拍：19.0 → 63.5 → 88.2 → 112.6 → 137.6 → 141.7 → 166.0MB）
  - 改法：ImageIO 直接 `CGImageDestinationCreateWithURL` 写到临时文件（编码缓冲不经过我们的堆）→ `NSData(contentsOf:options:.mappedIfSafe)` mmap 成只读映射 → 立刻 unlink 临时文件（映射靠 inode 继续有效）→ 交给 `NSPasteboard` 时用 `@objc` 协议 `PasteboardDataSetter` 直调 ObjC 选择器 `setData:forType:`，传 `NSData` 原对象零拷贝（Swift 版 `NSPasteboard.setData(_ data: Data, ...)` 会把映射 Data 桥接时整幅拷一份，实测这一步也是 +26MB 级的来源）
  - 同一条编码路径也覆盖 `pngData` 的其它调用点（源图存文档、贴图临时 PNG 编码），不再在进程堆里留 12MB 级空闲大块；剪贴板行为完全不变：仍同时写 PNG + TIFF（LZW，给只认 TIFF 的 App），粘贴到其它 App / 退出后剪贴板内容照常可用（实测进程退出后另一进程仍能读出完整 PNG + TIFF）
  - 隔离实测（3840×2160 随机噪点图，单份 PNG 26.0MB / TIFF 43.3MB，每轮「编码 → setData → clear」）：旧路径 3 轮 footprint 2.2 → 144.9 → 216.9 → 286.5MB（清掉剪贴板也不回落）；新路径 12 轮 2.2 → 4.1 → 5.2 → 5.3 … → 5.7MB（平稳，无大块残留）
  - 未做：TIFF 没改成惰性 provider（两种格式照旧都写，兼容性零变化）；编码没搬到 helper 子进程（本进程的堆占用消掉就够了，且少一套跨进程生命周期）
- 测试：新增 `ClipboardEncodingTests` 22 项；全量 72 组 / 8984 项；`docs/TESTING.md` 已同步计数与说明

### 修复（OCR 失败提示期间不再攥住整屏快照）

- **OCR 失败弹窗不再阻塞在仍持有选区图的栈帧里**：`OCRSelectionService` 识别结束（没识别到文字 / 引擎报错 / 精确档失败 / 超时降级后快速档也失败 / 选区为空）时，先经 `OCRImageBox`（`Domain/OCRImageBox.swift`）显式放掉选区图，再把错误文案延后到下一轮主循环交付（`DispatchQueue.main.async`），等发起识别的 Task 栈帧退出后才回调上层弹模态 `NSAlert`。此前选区裁剪图对整屏冻结快照是共享 provider（4K 约 32MB），`runModal` 阻塞主线程期间选区图随 Task 栈帧一直活到弹窗关闭；成功路径（结果浮窗、复制 / 翻译、超时降级的「精确识别」重试）行为与回调顺序不变；超时降级后快速档也失败时顺带取消已无人等待的后台精确档任务
- 测试：新增 `OCRImageBoxTests` 16 项，全量 72 组 / 8978 项；`docs/TESTING.md` 已同步计数与说明

### 优化（截图遮罩窗口色域跟随所在屏，不再写死 sRGB）

- **`MaskWindow.colorSpace` 从 `.sRGB` 改为 `screen.colorSpace`**：`baseLayer` 现在是 `contents = snapshot.surface`（无图层 backing），原先「宽色域窗口 backing 8 位 → 16 位半浮点、4K 屏 32MB → 63MB，所以写死 sRGB」的折中不再需要。`NSScreen.colorSpace` 是该屏显示器的 ICC 色域；`NSWindow.colorSpace` 不设置时默认就是窗口所在屏的色域、赋 `nil` 也回退到这个默认值（实测）；屏色域为 nil 时随 nil 回退默认，不退回 `.sRGB`
- **`ScreenSnapshot` 新增只读 `colorSpace`**（= 快照统一使用的色彩空间，源图 `colorSpace`，非 RGB 源图回退 sRGB / DeviceRGB；与 surface 上挂的 `kIOSurfaceColorSpace` / `kIOSurfaceICCProfile`、`previewImage.colorSpace` 同一份）。`sample` / `croppedImage` / `previewImage` 语义不变
- **实测（macOS 15 / 本机锁屏 / `CGVirtualDisplay` 自建 Display P3 原色虚拟屏 / `screencapture -l` 抓窗读像素）**：
  - CA / WindowServer **认 IOSurface 上的色域 tag**：P3 tag 的 surface 在 sRGB-like 虚拟屏上输出与 P3 `CGImage` 逐字节一致（(200,40,90) → (218,0,89)）；无 tag 的 surface 才按窗口色域解释（窗口=P3 → (218,0,89)）
  - P3 虚拟屏（3840×2160，窗口色域=屏幕色域）上：surface tag=屏幕色域时 raw 像素 (200,40,90) 原样直通；tag=sRGB 的 (255,0,0) 按 sRGB→P3 转成 (234,51,35)；tag=none 按窗口色域 P3 解释直通 (255,0,0)。同一场景把窗口色域写死 sRGB、surface tag=P3 时实测输出仍是 P3 原始值 (255,0,0)（未发生 sRGB 夹裁），说明带 tag 的内容由 surface tag 决定；窗口色域只决定无 tag 内容按什么色域解释
  - 端到端：临时带 env 钩子的 tShot 测试版（自动 `capture`、只抓 P3 虚拟屏）开遮罩后 `winCS=P3V-902`、快照 ICC 3364 字节；`screencapture -l <遮罩窗口>` 与快照源图逐点对比 1032 个采样点，raw 与 sRGB 转换值最大差均为 0（完全一致）
- 测试：`ScreenSnapshotTests` 70 → 88 项（新增 sRGB / Display P3 / ICC 描述色域三种源图：`ScreenSnapshot.colorSpace`、`previewImage.colorSpace`、surface 的 `kIOSurfaceColorSpace` 往返与 ICC 数据非空且与源一致、直拷不改像素数值；灰阶源图回退 sRGB 也挂 tag）；全量 70 组 / 8915 项；`docs/TESTING.md` 同步计数与说明

### 修复（长截图取消后残留的内存少一块 11MB 大块）

- **首帧边框自检不再整帧拷贝选区画面**：`ScreenRegionCapturer.hasOwnBorderEdge` 原先把整幅选区帧 `PixelBuffer(cgImage:)` 重绘成 RGBA 数组，再沿四边各抽 24 点看最外 2 像素层颜色——2304×1296 一次就 malloc 11.4MB（`malloc_history` 11,993,088B 栈 = `capture()` → `hasOwnBorderEdge` → `PixelBuffer(cgImage:)` → `swift_slowAllocTyped`），释放后留在 `Malloc Large (empty)` dirty 里不还给系统，长截图取消后内存因此不回落
  - 新增 `Capabilities/Capture/BorderEdgeProbe.swift`：只把四条极薄的 2px 边带（上 / 下 `w×2`、左 / 右 `2×h`）`cropping(to:)` 出来重绘成 RGBA 采样，2304×1296 合计约 58KB；判定规则原样保留（沿四边各均匀抽 24 点、看最外 2 像素层、单层单边 ≥60% 命中、边框蓝 (64,158,255) 容差 R/G ±40、B ±36），像素格式 / 行填充 / 预乘布局仍由 `PixelBuffer(cgImage:)` 里的 `CGContext` 统一转换
  - `ScreenRegionCapturer.hasOwnBorderEdge` 变一行转调 `BorderEdgeProbe.hasOwnBorderEdge`，调用方（轮询抓帧 + 流式首帧 `StreamFrameImage.hasOwnBorder`）不变；`PixelBuffer(cgImage:)` 本身别处还在用，没动
  - 行为对拍：4000 张合成图（8–140px 各种尺寸、四条边 / 三层 / 0–100% 覆盖、RGBA / BGRA 小端 / RGBX / BGRX、DeviceRGB / sRGB、bytesPerRow padding 0–64 字节）新旧实现判定 0 差异（不透明像素；屏幕抓帧就是不透明）
  - 收益预期：长截图取消后残留约 +24~28MB → +13~17MB（只省这一个 11.4MB 块，别的大块不动）；真机 / 虚拟屏内存复测待做
- 测试：`LongCaptureCaptureTests` 149 → 196 项（新增首帧边框自检边带采样 47 项），全量 71 组 / 9009 项；`docs/TESTING.md` 已同步计数与说明

### 优化（每次截图后不再多留一块整屏 purgeable 缓冲；已被下方 IOSurface 方案取代）

- **遮罩底图直接写图层 backing，不再让 CoreGraphics 另建整屏解码 / 转换缓冲**：`SnapshotLayer.draw(in:)` 新增直写路径（`writePixels(of:into:)`）——把快照 mmap 里的原始像素按「整块 backing、1:1 像素、8 位 32bpp、`bitmapInfo` 完全一致」逐行 `memcpy` 进 `ctx.data`；抓屏带显示器 ICC 描述、图层 backing 是 sRGB 时改用 Accelerate（`vImageConverter_CreateWithCGImageFormat` + `vImageConvert_AnyToAny`）就地转换后写进同一块内存。有平移 / 缩放 / 裁剪 / 格式不一致 / 转换失败时一律回退原来的 `CGContext.draw(image:)`，行为不变
  - 起因（实测，本机 `vmmap` 计数）：`ctx.draw(previewImage)` 画进 CA 交给 `draw(in:)` 的图层 backing 时，CoreGraphics 每次都会另开一块**整屏** purgeable 缓冲（`DefaultPurgeableMallocZone`，`PURGE=V`、0 驻留）——4K 屏 31.7MB / 1080p 8.1MB，每张新快照 +1 块，快照释放后也不归还虚拟地址（只增不减）
  - 定位过程（同一张 3840×2160 图、同一进程内对照）：画进普通 malloc 位图 context **0 块**；画进 CA 的图层 backing（含「用 CA 自己的缓冲指针新建一个普通 CGContext 再画」）**每次新图 +1 块**。块大小 = 图像像素大小（1000×1000 → 3936K）、同一张图重复画不再加（按图像缓存），所以它是 CG 的「解码 + 色彩转换」副本，而不是每次绘制的临时缓冲
  - 无效的猜测（都测过、都还在 +1 块，注释里也写清了免得再走一遍）：`CGDataProvider` 换成 direct-access（`CGDataProviderDirectCallbacks` / `getBytePointer`）；让源图 `bitmapInfo`、色彩空间与目标完全一致；`setBlendMode(.copy)`；不透明源图（`noneSkipFirst`）；把 CTM 归一成单位矩阵；`NSWindow.colorSpace` 设为源图色彩空间（CA 的 backing 仍是 sRGB）；换 IOSurface 作为目标位图
  - 改后（同样条件、同一套探针）：3 次「新图 → 画进 CA 图层 backing → 释放」后 purgeable 块数 **0**（改前 1 / 2 / 3 逐次递增，每块 31.7MB）
  - 像素一致性：`Tests/Domain/SnapshotLayerTests.swift` 把直写结果与 `CGContext.draw(image:)` 自己的输出逐字节对拍（同格式 memcpy / P3 → sRGB 转换 / 2x backing + `premultipliedFirst` / y 轴向下叠加转换 / 平移与格式不一致的回退），9 项断言全等
- 测试：`SnapshotLayerTests` 56 → 65 项，全量 71 组 / 8962 项；`docs/TESTING.md` 已同步计数与说明

### 修复（锁屏下缩略通知淡出卡住时不再残留空窗口）

- **缩略通知 `dismiss()` 加超时兜底**：原来收尾只靠 `PanelStyle.fadeOut` 的 `NSAnimationContext` completionHandler（`orderOut` + 清理）。锁屏等场景下这个回调不执行，窗口以 `alpha 0` 永远留在窗口表上（每张截图多留一个 320×76 空窗、约 1MB，连续截图会累积）。现在 `dismiss()` 启动淡出时同时在主队列起一个 0.4s 的兜底定时器（`ThumbnailDismissState.fallbackDelay`，正常淡出 0.12s 留足余量），超时还没收尾就强制 `orderOut` + 清理；正常路径回调先到会取消定时器，收窗时机不变。系统开启「减弱动态效果」时 `fadeOut` 本来就同步收尾，行为不变
- **收尾状态机抽成纯逻辑**：新增 `Domain/ThumbnailDismissState.swift`（`presented → dismissing → finished`）——`beginDismiss()` 仅首次返回 true（重复 `dismiss()` 幂等），`complete()` 仅首次返回 true（动画回调 / 兜底超时 / 窗口不可见三条路径无论谁先到都只 `orderOut` + `finish` 一次，不双收尾、不重复通知呈现器重排）
- 测试：`ThumbnailNotificationTests` 68 → 86 项（新增 18 项状态机断言：三条收尾路径、重复 dismiss / 重复收尾幂等、兜底延时 0.3~0.5s 且大于淡出时长），全量 71 组 / 8980 项；`docs/TESTING.md` 已同步计数与说明
- 未验证：锁屏真机端到端（窗口表 `count` 归零、不再残留 320×76 窗）需解锁后用端到端钩子复测

### 优化（遮罩底图直接合成快照的 IOSurface：不再分配图层 backing）

- **冻结屏快照存储从 mmap 临时文件换成 IOSurface**：`ScreenSnapshot` 把整屏原始像素直接写进一块 8 位 BGRA 预乘 IOSurface（`IOSurfaceSetValue` 挂上源图色彩空间 / ICC）；`previewImage` 改成借 surface 基址的零拷贝 CGImage（provider retain surface），取色 / 放大镜 / 裁剪 / OCR 接口与行为不变；删除 `MappedMemory`
- **遮罩底图改成 `baseLayer.contents = snapshot.surface`**（`baseLayer` 回到普通 `CALayer`）：CoreAnimation 把这块 surface 直接交给 WindowServer 合成——不分配图层 backing、不做 `CA::Render::copy_image` 整屏副本、也不走 `draw(in:)`（CG 往图层 backing 画整屏图会另开整屏 purgeable 缓冲）。`SnapshotLayer` 与 `SnapshotLayerTests` 一并删除；截图遮罩与历史编辑窗口共用 `SelectionView`，同时生效
- 隔离实测（4K 单屏 3840×2160 窗，footprint）：`draw(in:)` 自绘 39.3 → 开 107.0 → 关后 42.2；`contents = IOSurface`（快照像素直接存 surface）39.3 → 开 41.7 → 41.8，`vmmap` 显示该 surface `shared with WindowServer`；旧路 `contents = CGImage` 关后仍 106.8（`Malloc Large (empty)` 31.6MB 不吐）
- 测试：删除 `SnapshotLayerTests`（65 项）；`ScreenSnapshotTests` 70 项照旧通过；全量 70 组 / 8897 项；`docs/TESTING.md` 已同步计数与说明

## [1.0.79] - 2026-12-28

### 优化（贴图窗口搬到子进程：贴图开着时不再占主进程内存）

- **贴图窗口整体搬到子进程渲染**（同一个可执行文件 + 隐藏参数 `--pin-helper` + 环境标记 `TSHOT_PIN_HELPER=1`，照 `--ocr-helper` 的做法）：新增 `Capabilities/Pin/PinHelper.swift`（`PinHelperServer`：从 stdin 收命令建 / 关 / 夹取贴图窗口、监听窗口移动与缩放回传位置、最后一个贴图关掉 0.3s 后退出）与 `Capabilities/Pin/PinHelperMessages.swift`（`PinHelperMessage` + JSON Lines 编解码 `PinHelperWire` + 增量切行 `PinHelperLineBuffer`，主进程与 helper 共用）；`PinWindowController` 本体在 helper 里原样运行，拖拽 / 四角缩放 / 滚轮 / 右键菜单 / 复制 / 保存 / 不透明度 / 鼠标穿透 / 无障碍 / 屏幕变化夹取全部不变（只为「主进程同步穿透状态」加了一个 `onClickThroughChanged` 回调）
- **主进程只剩镜像状态**：`PinManager` 重写为 helper 客户端（新增 `UI/PinHelperClient.swift`：懒启动 `Process`、串行写 stdin、后台读 stdout 解事件回主线程），只保留编号 / 像素与点尺寸 / 位置 / 不透明度 / 穿透 / `windowNumber` 的镜像记录，供状态栏「贴图」子菜单与截图 / 长截图把贴图窗口算进画面（`windowNumbers`）；对外 API（`pin` / `summaries` / `count` / `hasClickThroughPin` / `windowNumbers` / `close(id:)` / `closeAll()` / `setClickThrough(_:id:)` / `clearClickThrough()` / `screenParametersDidChange()`）保持原样，`pin(image:pointSize:near:)` 返回值由 `PinWindowController?` 改为贴图编号 `Int?`（调用方只看非 nil）
- **内存归属**：贴图开着时窗口 backing（每张 ~18.5MB 的 CA IOSurface）算在 helper 子进程头上，主进程不涨；最后一张关闭 0.3s 后 helper 退出，内存全部释放。**不留孤儿进程 / 不留死镜像**：helper 读到 stdin EOF（主进程退出 / 主动关管道）立刻退出；helper 意外退出时主进程清空镜像（它的窗口也没了）、删临时文件，下次贴图重新拉起一个
- **贴图来源改走文件 / 字节**（主进程不再先把整幅图解码进内存再重新编码）：`ShelfStore.fileURL(for:)` 新增；历史窗「贴到屏幕」、暂存菜单「贴到屏幕」、贴图最近一张的暂存分支都改成把 PNG 路径交给 helper 解码；剪贴板分支改 `clipboardImagePayload()`（只从 ImageIO 元数据读像素尺寸，PNG 优先 / TIFF 兜底，字节直接写临时文件）；`pin(image:)` 仍是「已在内存里的 RGB 图」入口（截图 / 长截图 / 文档编辑不变），PNG 编码放后台队列，编码或写盘失败只丢这一张、不崩
- **临时文件清理**：贴图字节写在 `tmp/tShotPins/`（`pin-<id>-<UUID>.png|tiff`），贴图关闭 / helper 退出时删对应文件；主进程启动（`PinManager` 初始化）与退出（`applicationWillTerminate` → `PinManager.shutdown()`：关掉 helper 的 stdin 让它立刻退出 + 删文件）时清空整个目录，顺带清掉上次崩溃留下的残留
- 测试：`bash scripts/test.sh` 全过（既有 70 组断言不变）；另用临时端到端脚本验证了 helper 进程的建 / 关 / 穿透 / 加载失败 / 空退出 / 重启与临时目录清理

### 优化（截图后那块 70MB 的抓屏位图不再常驻）

- **冻结屏快照不再触发整屏解码缓存**：`ScreenSnapshot.init(image:)` 遇 8 位 32bpp RGB 源图（`SCScreenshotManager` 抓屏就是）时改为逐行 `memcpy`（保留源图 alpha / 字节序 / 行填充），不再走 `CGContextDrawImage`——后者会让 CoreGraphics 在 purgeable zone 额外分配一块整屏解码缓冲（4K 约 36MB/屏），且该缓冲不随快照释放、逐次累加（之前 25×6.8MB purgeable 块就是这么来的）；格式不匹配时仍回退原 CG 重绘路径
- **遮罩底图改用图层自绘，不再让 CoreAnimation 复制整屏位图**：`baseLayer` 从 `CALayer` 换成 `SnapshotLayer`（在 `draw(in:)` 里直接画 `snapshot.previewImage`），不再给 `CALayer.contents` 赋整屏 `CGImage`——后者提交事务时会走 `CA::Render::copy_image` 再复制一份整屏位图，关遮罩后这份空闲块仍常驻 malloc zone 并计入 footprint（两屏实测 68MB，`malloc_zone_pressure_relief` 也放不掉）
  - 隔离验证（同尺寸图层测试）：`contents = CGImage` 时开窗 118MB / 关窗残留 46MB；改 `draw(in:)` 后 51MB / 关窗 15MB，无整屏副本残留
  - **朝向兜底**：`draw(in:)` 按 `ctx.ctm.d` 判断 context 的 y 轴方向——macOS 非翻转图层是 y 轴向上（CTM `d > 0`）直接画就正；翻转图层 / UIKit 那种 y 轴向下的 context 直接画会上下颠倒，所以先 `translateBy` + `scaleBy` 把坐标系翻回来再画。`SnapshotLayer` 挪到 `tShot/Domain/SnapshotLayer.swift`（可离屏单测），`SelectionView+Layers.swift` 只留用法
  - 离屏单测（`Tests/Domain/SnapshotLayerTests.swift`，56 项）：四角四色测试图（左上红 / 右上绿 / 左下蓝 / 右下白）渲染进 CGBitmapContext 逐像素核对——y 轴向上与 y 轴向下的 context 都不颠倒、不镜像；`CALayer.render(in:)` 离屏入口朝向也正确；`contentsScale = 2`（2x 位图）仍是原始像素 1:1；底图铺满 bounds（等价原 `contentsGravity = .resize`）、没图时不画、换图立即生效
  - 宿主侧隔离实测（本机锁屏、窗口不上屏，用 `displayIfNeeded()` 逼 CA 出图层 backing，4K 整屏 1920×1080pt@2x，3 轮）：`contents = CGImage` 峰值 136.0MB、摘图层后仍 136.0MB（`malloc_zone_pressure_relief` 返回 0，放不掉，第 2/3 轮基线还漂到 104MB）；`SnapshotLayer.draw(in:)` 峰值 136.2MB、摘图层后回落到 72.9MB（层 backing 全释放），3 轮不累加。同一次实测里 CA 交给 `draw(in:)` 的 CTM 是 `a=2.0, d=2.0`（y 轴向上、2x），与离屏单测一致
  - **端到端遮罩回归（2026-12-28 21:2x–21:5x，本机锁屏 + `CGVirtualDisplay` 造 1920×1080 虚拟屏）**：旧版（main，`contents = CGImage`）基线 20.2MB → 开遮罩 31.5MB（`phys_footprint_peak` 39.4MB，开遮罩期间 `vmmap` 里有 8112K 的 CoreAnimation 整屏副本）→ Esc 关后 23.9MB；本分支（A2+B）稳态 24.1MB，关后没有整屏块残留（`Malloc Large (empty)` 不随开关增长，无 36MB 未回收块）。同条件上一轮（21:22，单虚拟屏）对比：旧版 20 → 40 → 32，B-only 与 A2+B 都是 20 → 32 → 24（峰值 -8MB、稳态 -8MB）。锁屏下 SCK 抓屏 / 遮罩上屏本身不稳定（要多起几次才成功一次）、期间屏幕清单还从 3 屏变成 6 屏（2 物理 2x + 4 虚拟），逐轮绝对数字有噪声，只能作方向性结论：开遮罩峰值不高于旧版、关后不留整屏副本。测遮罩用的「自动允许 URL」「只列指定共享内容」两个测试 env 钩子只在临时源码副本里打过，未进本仓库

- **关掉选区遮罩 / 历史窗 / 设置窗后立刻把空闲大块内存还给系统**：新增 `MemoryRelief.relieve()`（公开 API `malloc_zone_pressure_relief`），在 `CaptureFlowController.closeMaskWindows()` 与历史截图窗 / 设置窗的 `onClose` 里各调一次
  - 实测（1.0.78，独立实例 + `footprint` / `vmmap`）：选区遮罩每开一次，`SCScreenshotManager` 会按屏给一张整屏原始像素图（3840×2160×4 = 31.7MB、4096×2304×4 = 36.0MB），两块都分配在 libmalloc 的 purgeable zone（`Malloc Large … PURGE=V DefaultPurgeableMallocZone`）；关遮罩后引用已释放，但块还挂在 zone 的空闲链表上（`vmmap` 可见 `Malloc Large (empty) 31.7M`），`footprint` 仍按脏页统计 —— 关遮罩后仍占 71MB（其中 68MB reclaimable），再开一次遮罩变 139MB，只有等进程里发生别的内存活动（如打开历史窗）才被回收（71MB → 32MB）
  - 现在关遮罩 / 关窗即请求 libmalloc `madvise` 掉空闲页，只动没人引用的空闲页、不影响正确性
- **关遮罩 / 关窗那一拍就把位图引用摘干净**（不等 AppKit 回收窗口）：
  - `SelectionView.releaseLayerContents()`：关遮罩前把 `baseLayer`（整屏冻结图）/ 标注 / 水印 / 叠加层 / 气泡各图层的 `contents` 置空、矢量层 `path` 置空并清渲染键，再 `CATransaction.flush()`；截图与录屏两条 `closeMaskWindows()` 都调用（窗口紧接着关闭，不改变显示行为）
  - 历史截图窗关窗：`windowWillClose` 里先把可见项（`HistoryThumbnailItem.clearThumbnail()`）的缩略图置空，再清缓存 / `reloadData()`，缩略图在关窗那一拍就放掉
  - 长截图 `finish()` 的 workQueue 清理块加 `autoreleasepool`，配准 / 画图产生的临时对象随这一拍放掉，不留到下一拍
- **`MemoryRelief.relieve()` 的实测说明如实标注**：普通 `malloc` 大块 free 后调用不降 `phys_footprint`（返回 0）；「关遮罩后那 71MB 立刻回落」**尚未实测确认**（本轮复测时机器锁屏、`SCScreenshotManager` 抓不到整屏图，遮罩打不开），注释里不再写成已证实的行为；函数改为返回 `Int`（本次请求回收到的字节数）便于后续实测

## [1.0.78] - 2026-12-28

### 优化（内存清理：本该释放的位图 / 视图 / 控制台不再被长生命周期对象留住，下次用到再重新加载）

- **ImageIO 读图一律带 `kCGImageSourceShouldCache: false`**（原来全项目 13 处读图只有 2 处设了）：暂存读图 / 读源图 / 读缩略图（`ShelfStore`）、水印资产解码与导入校验（`WatermarkAssetStore`）、桌面壁纸（`DesktopWallpaper`）、剪贴板贴图（`AppDelegate+Pins`）、动图逐帧裁剪（`RecordingTrimmer`）、OCR 输入解码（`OCRHelper`）都不再把解码结果留进 source 的 purgeable 解码缓存（默认会留一块整图位图，直到系统内存吃紧才回收）。缓存归属不变：水印资产仍走 `WatermarkAssetCache`，解码语义 / 输出像素尺寸全部不变
- **GIF 预览不再整帧解码再缩**：`GIFPreviewPlayer.frameImage` 改用 `CGImageSourceCreateThumbnailAtIndex`（`FromImageAlways` + `WithTransform` + 缩到 `maxPixelSize` + 不缓存），让 ImageIO 解码时直接出预览尺寸的小帧（一帧 4K 少 ~48MB 峰值临时位图）；帧尺寸不变（实测 2000×1200 → 960×576、1000×333 → 960×320、≤ `maxPixelSize` 的帧不放大）
- **历史截图窗口关窗即放手**：`HistoryWindowController` 新增 `onClose`，`windowWillClose` 清完缩略图 / 条目后异步回调，`AppDelegate.openHistoryWindow` 据此把 `historyController` 置 nil（原来只建不删，离屏窗口 + 整棵视图树 + 缩略图缓存永久常驻）；下次打开重新建，Quick Look 照样收起。`reload()` 的后台缩略图解码加「窗口可见」前置判断，`present()` 改为先上屏再 reload（同一轮 runloop 完成，不闪空态）
- **设置窗口关窗即放手**：`SettingsWindowController` 新增 `onClose`（`windowWillClose` 里先 `cancelHotKeyRecording()` 再异步回调），`AppDelegate` 收到后把 `settingsController` 置 nil（与首次引导窗 `guideController` 一致），下次打开重新建
- **水印资产缓存改成按字节预算 LRU**：`WatermarkAssetCache` 从「超过 32 张整表清空」改成按解码后像素字节（`宽 × 高 × 4`）算总占用、上限 24MB，超了淘汰最久未用的那张（`image(forKey:)` 算一次使用）；接口（`image / store / remove / removeAll`）与语义不变，刚存进来的那张永远留着，避免同一张大图反复重解码
- **多语言译文表按需解码**：`L10nCatalog` 原来启动就把 9 种语言的译文 JSON 全解成常驻字典，改成首次用到某语言才解码并缓存（带锁，解码在锁外做），`rawTables` 保持编译期常量不变
- **OCR 选区图不再跨轮滞留**：`OCRSelectionService` 的降级帧 `fallbackCropped` 除「面板关闭 / 精确识别出结果」外，新一轮识别开始时也一并放掉；若上一次的结果浮窗还开着（用户没关就又发起识别），`present()` 先收掉它再弹新窗，不再留一个没人管的孤儿浮窗
- **录屏遮罩关窗时断开视图回调**：`RecordingFlowController.closeMaskWindows` 对齐截图流程 —— 关窗前把 SelectionView 上所有回调置 nil、`closeWatermarkPanel()`、清 first responder、`contentView = nil`，让整屏快照（mmap 位图）随视图一起释放
- **修法不引入新文案、不改用户可见行为**（除「旧结果浮窗被新一次识别的浮窗取代」这一条：两个浮窗本就叠在同一位置，且服务层只跟踪一个）
- 测试：`WatermarkTests` 222 → 244（新增 `WatermarkAssetCache` 字节预算 LRU 断言：预算内保留 / 超预算淘汰最久未用 / 读算使用 / 同 key 不重复计费 / 单张超预算仍保留 / `remove` 与 `removeAll` 扣字节 / 共享实例 24MB 预算）；全量 70 组 / 8887 项；`docs/TESTING.md` 同步计数与说明

## [1.0.77] - 2026-12-28
### 修复（选区遮罩里按 `?`（⇧/）打不开快捷键速查、窗口高亮一闪一闪）

- 根因：速查默认键位是 ⇧/（带 Shift）。还没画选区时按 Shift 会先被「多窗口点选」的 Shift 监听接手（`beginMultiWindowPicking` + 高亮当前窗口），随后 `/` 的 `.help` 命令又被 `performShortcut` 里的「多窗口点选期间只放行取消」挡掉 → 速查不出现，只剩窗口高亮随 Shift 按下 / 松开闪一下
- 修法：`SelectionView+Keyboard.performShortcut` 在多窗口点选状态下对 `.help` 放行 —— 先 `endMultiWindowPicking()` 退出点选，再照常 `showShortcutHelp()`；其它命令仍只在取消（Esc）时放行
- 无文案 / 无布局变化


## [1.0.76] - 2026-12-28

### 优化（全局取色改用系统颜色采集器 `NSColorSampler`，删掉自绘取色遮罩）

- **全局取色（⌥⌘C / 菜单「取色」）改调系统颜色采集器**：`ColorPickerFlowController` 只剩「弹 `NSColorSampler` → 拿到 `NSColor` → 按当前取色格式（HEX / RGB / HSL）写剪贴板 → 记进最近取色 → 顶部轻提示『已复制颜色 …』」；不冻结画面、天然跨屏（原来只抓光标所在单屏，跟截图遮罩的全屏/跨屏体验割裂），能吸 hover 态 / 动画中间色，也不再需要屏幕录制权限；Esc / 右键取消由系统采集器处理；取色期间 `isBusy` 照样挡住截图 / 录屏（互斥不变）
- **删掉自绘取色遮罩**：`UI/ColorPickerOverlayView.swift`（`ColorPickerOverlayWindow` + `ColorPickerOverlayView`）与 `Domain/ColorPickerOverlayLayout.swift`、`scripts/test.sh` 编译项一并移除；`ColorMagnifier.sample(from: NSColor)` 新增（sRGB 8 位、四舍五入夹取）承接系统回调颜色
- **多入口不变**：全局热键 ⌥⌘C、状态栏菜单「取色」、截图遮罩内 `C`（复制光标处颜色，走遮罩内置放大镜，不经过系统采集器）都保留
- **文案**：新增 1 条「已复制颜色 %@」/「Color copied: %@」，9 份译文表 913 → 914 条
- 测试：`ColorToolsTests` 120 → 102（删掉取色遮罩底栏色块行布局断言 18 项，改测 `ColorMagnifier.sample(from:)`：sRGB 四舍五入 / 黑 / 白 / 小数分量 / 灰度 / 接 HEX 格式）；`L10nTooltipTests` 142 项不变（新增 1 条译文校验）；全量 70 组 / 8865 项；`docs/FEATURES.md`、`docs/USAGE.md`、`docs/TESTING.md` 同步

### 优化（录屏预览裁剪条支持按住拖动定位播放头）

- `RecordingPreviewWindowController.TrimBarView`：轨道空白处按下后进入 scrubbing 状态，`mouseDragged` 持续按鼠标 X 换算出时刻调 `onSeek`（原来只有 `mouseDown` 单点一跳）；松手结束；只改播放头，不改播放状态（正在播就接着从新位置播，暂停就停在那一帧），拖把手逻辑不变
- 拖动定位时在播放头位置显示时间气泡（`drawTimeBubble` 抽出与把手悬停 / 拖动共用）
- 拖动定位（`isScrubbing`）时播放头改画在把手上面（平时留在把手下面，不挡把手），扫过把手也看得见拖的是哪条；按下时命中规则不变：离把手中心 ≤ `handleWidth/2 + 4`（9.5pt）算拖把手，其余位置算拖播放头
- 常驻操作说明改「点或拖进度条把播放头移到该位置」；9 份译文表同 key 同步（只替换译文，条数不变）；`docs/USAGE.md` / `docs/FEATURES.md` 同步

### 修复（历史截图窗口里复制 / 贴图后不再顺手关窗）

- `HistoryWindowController.copySelected()` 复制成功后不再 `close()`；`pinSelected()` 贴到屏幕后也不再 `close()` —— 动作只做自己的事，窗口由用户点「关闭」或 Esc 关；连贴 / 连复制多张不用每次重开历史窗口
- 双击缩略图（无可编辑文档 → 复制）同口径：只复制，不关窗；`docs/USAGE.md` / `docs/FEATURES.md` 同步说明

## [1.0.75] - 2026-12-28

### 优化（「历史截图…」并入「最近截图」子菜单，状态栏主菜单少一行）

- 状态栏主菜单不再单列「历史截图…」；入口挪到「最近截图」子菜单底部，紧跟在「清空暂存」后面（暂存为空时显示在「暂无截图」下面）；菜单项对象、快捷键（默认 ⌥⌘H）与文案不变
- 无新文案 / 无布局逻辑变化；`docs/USAGE.md` / `docs/FEATURES.md` 同步菜单路径

## [1.0.74] - 2026-12-28

### 修复（橡皮擦 / 长截图两个工具图标重画，一眼认得出来）

- **橡皮擦图标**：原来那组斜四边形 + 折线在 24pt 按钮里看着像一块被折坏的多边形，单换个系统 `eraser` 符号也只是一个孤零零的斜块；改成带「正在擦」的动作 —— 斜放橡皮块（端部一道分界）+ 左侧一段波浪笔迹 + 右侧两小段越远越淡的残迹
- **长截图图标**：原来用 SF Symbol `scroll`（卷轴），卷起来的一页纸看不出「滚着截长图」；改成自绘竖长圆角页面 + 页内向下箭头（滚动方向）+ 右侧滚动条（浅轨道 + 白色滑块），`SelectionToolbarPainter.drawLongCaptureIcon`
- 无文案 / 无交互 / 无布局变化；`bash scripts/test.sh` 全量通过

### 优化（OCR 顺带识别二维码 / 条形码更显眼）

- **结果浮窗条码提示行**：识别到二维码 / 条形码时，结果窗顶部（提示行与文本区之间）多一行带 qrcode 图标的「识别到二维码（QR）」/「识别到条形码（EAN13）」/「识别到二维码 / 条形码（QR / EAN13）」；`OCRResult.barcodeNotice` 纯逻辑（码制去 `VNBarcodeSymbology` 前缀、去重、二维码 / 条形码分类），`OCRResultPanelController` 顶部行随 `applyAccurateResult` 同步刷新（传 `barcodeNotice`）
- **入口与说明**：全局 OCR 遮罩底部提示改「框选文字或二维码 · 松手自动识别 · ESC 取消」；OCR 命令悬停说明改「识别选区内的文字和二维码 / 条形码」；设置 → OCR 页说明补「会顺带识别图中的二维码 / 条形码（结果排在文字前面，链接可一键打开）」
- **文案**：新增 8 条（二维码 / 条形码 / 二维码 / 条形码 / 识别到%@ / 识别到%@（%@）/ 新提示与新悬停说明 / 设置页说明），9 份译文表 896 → 904 条
- **入口命名统一写二维码**：状态栏菜单「文字 / 二维码识别…」；工具栏悬停与速查标题「识别文字 / 二维码」；设置 → OCR 分区标题与快捷键槽位名、首次引导行「文字 / 二维码识别」；历史截图窗口按钮「文字 / 二维码」与右键菜单「文字 / 二维码识别」；识别中 HUD「正在识别文字 / 二维码…」（再补 5 条文案，9 份译文表 904 → 909 条）
- 测试：`OCRTests` 175 → 179（`barcodeNotice`：二维码带短码制名、无码为 nil、纯条形码、混合码型去重）；`SelectionShortcutsTests` 514 项不变（全局 OCR 提示与悬停说明期望改新措辞）；`L10nTooltipTests` 141 → 142（新增 8 条 9 种语言译文）；全量 70 组 / 8842 项；`docs/FEATURES.md`、`docs/USAGE.md`、`docs/TESTING.md` 同步

## [1.0.73] - 2026-12-28

### 优化（标尺标签透明背景 + 速查浮层卡片化（按页面分组）+ 底部操作提示键帽）

- **标尺（测量线）数值标签透明**：去掉标注色实心圆角底块，改标注色文字 + 反差色 8 向描边（halo），背景透明不挡画面；`MeasureAnnotation.labelOutlineWidth = 1.25`（halo 偏移半径）；`AnnotationPainter` 尺寸标签 / CTM 旋转仍照旧
- **快捷键速查浮层重做**（对齐 iShot 的卡片分组思路，但不照抄）：新增 `Domain/ShortcutHelpCatalog.swift` 内容目录，**11 张卡片覆盖所有页面**——选区工具 / 选区操作 / 遮罩微调 / 数值输入 / 文字编辑 / 贴图窗口 / 历史截图窗口 / 录制控制条 / 录屏预览与裁剪 / OCR 结果与译文 / 取色（遮罩两条键位实时取 `SelectionShortcuts` 当前绑定，其余为各窗口固定按键）；`ShortcutHelpLayoutBuilder` 改为两列等高卡片（面板最宽 840 / 圆角 16），卡片标题带 SF Symbol 图标、卡片内两列「白色键帽 + 说明」条目
- **底部常驻操作提示升级**：13pt 文字 + 键名画成白色圆角键帽（`SelectionShortcuts.operationHintSegments` 分「键帽 / 文字」两段，`operationHint` 纯文本保持不变），面板高 26 → 32、内边距 12 → 16、距底 20 → 24；小屏超宽退化回整条截断文字
- **文案**：速查新增 42 条文案，9 份译文表 854 → 896 条（卡片标题 + 各页面条目）
- 测试：`SelectionOverlayLayoutTests` 182 → 626（速查卡片式布局：卡片互不重叠 / 图标标题条目键帽都在面板内 / 11 个页面分组齐全 / 工具与操作 26 条命令不重不漏）、`SelectionShortcutsTests` 509 → 514（操作提示分段键帽）、`L10nTooltipTests` 140 → 141（速查 42 条 9 种语言译文）、`AnnotationPainterTests` 62 项不变（标尺标签改断言透明背景 + 描边文字）；全量 70 组 / 8837 项；`docs/FEATURES.md`、`docs/USAGE.md`、`docs/TESTING.md` 同步

## [1.0.72] - 2026-12-28

### 修复（标尺改成开关，不再像个「直线」按钮）

- **标尺不再是「直线」按钮**：直线工具属性区原来那个「直线 / 测量」文字按钮（关着时按钮上写着「直线」、开着变「测量」，看着就是个直线按钮）改成真正的**开关** —— 固定标题「标尺」+ 拨动开关（开启时轨道填实、圆钮拨到右侧；关闭时轨道描边、圆钮在左），点一下开关，整块可点，悬停有说明。行为不变：开着标尺拉出的线两端带短竖刻度 + 实时像素长度标签；选中已画的直线也能开关切换（几何不变、一步撤销）；开关状态跟直线工具记忆并持久化
- **无障碍**：属性区补上标尺开关元素（之前漏了，VoiceOver 读不到）；开启时值为「已选中」，标签 / 悬停说明都叫「标尺」
- **文案**：新增「标尺」+ 悬停说明 2 条（9 份译文表 855 → 854：删掉不再用的「测量」「直线 / 测量」与旧悬停说明 3 条，补上 2 条）
- **测试**：`AccessibilityItemsTests` 273 → 278（标尺开关元素标签 / frame / 动作 / 开启时值「已选中」）、`L10nTooltipTests` 142 → 140（标签 / 悬停说明 / 标题中英两语言）、`ToolbarLayoutTests` 断言直线属性区宽 498 → 528；`docs/FEATURES.md` / `docs/USAGE.md` / `docs/TESTING.md` 同步
### 移除（状态栏「拷贝诊断信息」）

- 删掉状态栏菜单的「拷贝诊断信息」：入口对普通用户不直观、点了也没反馈，容易让人误以为会「上报数据」。一并删除 `App/AppDelegate*` 里的菜单项 / `menuCopyDiagnostics` / `diagnosticsInput()` 与 `Domain/DiagnosticsReport.swift`，以及其单测（`LaunchGuideDiagnosticsTests` 去掉诊断段落、`OutputFormatTests` 去掉诊断相关 5 项）与 `docs/SANDBOX.md` / `docs/FEATURES.md` 相应说明；9 份译文表里的相关词条留在原处（目前仍有无 key 的旧文案，后续统一清理）

## [1.0.71] - 2026-12-28

### 修复（发现新版本面板被压到后面后「再也弹不出来」）

- **「发现新版本」面板点了别处就「消失」、再点「检查更新…」没反应**：面板是非模态普通层级窗口，点设置窗口 / 别的 App 就会被压到后面看不见；而它等用户选择期间 `isChecking` 一直是 true（continuation 没返回，`defer` 还没跑到 `isChecking = false`），再点「检查更新…」在 `guard !isChecking` 就被静默吞掉。现在面板改成 `floating` 层级 + `canJoinAllSpaces` / `hidesOnDeactivate = false`（不被压到后面）；手动检查时若已有面板在等选择，`UpdateNotesPanelController.bringActiveToFront()` 把它重新提到最前（`NSApp.activate` + `makeKeyAndOrderFront`），不重复开也不静默丢

## [1.0.70] - 2026-12-28

### 修复（补齐 9 份译文表缺失的 193 条文案）

- **补齐缺译文**：从全仓 `L10n.t("中文", "English")` 静态抽取 key（= 中文 + `\u001f` + English，含多行 `"""` 文案与 `%@` 占位符），与 9 份译文表做差，有 193 个 key 在 `L10nCatalog{De,Es,Fr,It,Ja,Ko,PtBR,Ru,ZhHant}.swift` 里没有条目 —— 非简中 / 英文界面这些文案原本一律回退英文。覆盖录屏权限提示（屏幕录制 / 摄像头 / 麦克风 / 输入监控）、录屏控制条（光标 / 声音 / 按键 / 镜头 / 倒计时 / 帧率 / 清晰度 / 实时标注）、录像裁切面板（裁剪区间 / 分割 / 剪掉此段 / 自动播放）、更新器（下载 / 校验 / 解压 / 安装 / 回滚失败 / 跳过此版本 / 不再提醒）、自动化 `tshot://` 确认与错误、打码类型（马赛克 / 高斯模糊 / 纯色色块）、OCR 识别结果与译文浮窗、动图（GIF / HEIC）采样率与写入器报错等
- **9 份译文表 662 → 855 条**（德 / 西 / 法 / 意 / 日 / 韩 / 巴西葡 / 俄 / 繁體）：新增条目沿用各语言既有术语（选区 / 标注 / 遮罩 / 长截图 / 暂存 / 钉选 / 录屏控制条 / 倒计时 / 裁切 / 拼接 …），占位符数量与编号跟英文侧逐条对齐，写入方式是在原 JSON 尾部追加（原 662 条译文逐字节未变），9 份 key 集合完全一致
- 一处原文瑕疵：`Microphone capture failed: 没权限` 的英文侧自带中文「没权限」，译文按「无权限」处理（英文侧未改，避免影响已发布的 key）
- 测试 / 文档：`L10nTooltipTests` 的 `keyCount` 断言 662 → 855；`docs/TESTING.md`「每语言 662 条」→「855 条」；`bash scripts/test.sh --check-docs`（70 组 / 8436 项）与 `bash scripts/fuzz.sh` 全绿

## [1.0.69] - 2026-12-28

### 修复（水印库弹窗被面板挡住）

- **「存为水印库条目…」/「删除条目」/「选择图片」弹窗看不见**：水印面板本身在 `aboveMaskLevel`（`screenSaver + 1`），它弹出的 `NSAlert` / `NSOpenPanel` 也设了同一层级，被面板压在后面——弹窗看不见，但模态会话仍吞掉回车（摸黑按回车居然生效，像卡住）。现在这几个弹窗（含「保存失败」提示、导入失败提示）统一抬到 `AlertPresentation.overlayLevel`（`screenSaver + 2`），盖在水印面板之上

### 修复（暂存索引并发 / 遮罩抢系统弹窗焦点 / 共享翻译宿主 / 快照尾部垃圾字节）

- **暂存索引不再被并发覆盖**：`ShelfStore` 的 `add` / `finalizeAdd` / `attachDocument` / `updateDocument` / `remove` /
  `clear` / `reclaimOrphans` / `prune*` 都是「整份读 `index.json` → 改 → 整份写回」，但写的人分两路 —— 后台截图 /
  长截图在 `CaptureOutputWork.shelfQueue` 上串行，历史重编辑（`DocumentEditFlowController`）、历史窗口删除
  （`HistoryWindowController`）、状态栏菜单增删（`AppDelegate+Menu`）、设置页清理（`SettingsWindowController`）
  都在**主线程**直调。两边并发时后写的会用自己读到的旧列表覆盖索引：刚截的图从历史列表 / 暂存菜单里消失
  （PNG 于是变孤儿、还会被 `reclaimOrphans` 挪进 `orphans/`），或丢掉 `revision +1` 让历史窗口缩略图不刷新。
  现在这些入口统一走 `ShelfStore` 内部一把**类型级的递归写锁**（`tShot/Domain/ShelfStore.swift` 的 `writeLock` +
  `withWriteLock`：`ShelfStore` 是 struct、每个调用点各建一个实例，所以锁必须挂在类型上；递归是为了让
  `entries()` / `document(for:)` / `pruneFinalsIfNeeded` 这些内部再入调用不自锁死），变更通知统一挪到**锁外**发
  （避免在锁里回调观察者）；只读查询（`entries()` / `image(for:)` / `thumbnail(for:)`）不加锁 —— 索引与文件都是原子写，
  不会读到半截，也就不让主线程刷菜单 / 历史网格时被后台写盘卡住。`updateDocument` / `attachDocument` 拆出
  「已持锁」私有变体（`updateDocumentLocked` / `attachDocumentLocked`），索引的读改写在同一个临界区里
- **遮罩不再抢系统弹窗的焦点（不再「卡死」）**：`MaskFocusKeeper` 原来**任何** `didResignActive` 都
  `NSApp.activate(ignoringOtherApps: true)`（最多 3 次），不看前台是谁 —— 系统权限授权框（TCC）、通知中心、
  登录窗、软件安装器授权框拿到激活时也被遮罩抢回去，用户点不动弹窗、整屏像卡死。判定抽成纯逻辑
  `tShot/Domain/MaskFocusPolicy.swift`：`shouldReactivate(frontmostBundleID:isSelfActive:selfBundleID:)` +
  系统弹窗白名单（`com.apple.UserNotificationCenter` / `systemuiserver` / `loginwindow` / `notificationcenterui` /
  `SecurityAgent` / `PackageKit.InstallationWizard` 等，精确匹配、大小写不敏感，不按 `com.apple.` 前缀一刀切）；
  `MaskFocusKeeper` 改成取 `NSWorkspace.shared.frontmostApplication?.bundleIdentifier` 喂判定，命中白名单时
  **跳过这一轮重激活且不消耗 3 次重试额度**，改为按 0.5 秒复查（弹窗关掉、焦点回到别处时把 Esc 收回来）
- **译文浮窗不再「偷走」主面板的翻译宿主**：`SystemTextTranslator.hostView` 原来是唯一实例，
  `OCRResultPanelController` 与 `OCRTranslationPanelController` 两边都 `content.addSubview(host)` —— AppKit 里
  第二次 `addSubview` 会把视图从旧父视图摘走，等于译文浮窗一开主面板的翻译宿主就没了（系统下载语言包提示
  跟错窗口 / 直接消失）。协议 `TextTranslating` 改成 `makeHostView()`（每次新建）+ `translate(_:direction:in:)`
  （会话挂在调用方自己那份宿主上），两个浮窗各持一份；宿主容器视图抽到
  `tShot/Capabilities/Translation/TranslationHostView.swift`（`TranslationHostViews.make()`）
- **快照解码拒绝尾部非空白垃圾**：`VersionedSnapshotStore.decode` 原来把「尾部字节是否合法」交给 `JSONDecoder`
  （它对尾随字节的容忍度随 macOS 版本不同）。现在自己扫一遍 payload（`trailingIsWhitespaceOnly`）：第一个 JSON 值
  之后只允许空白（空格 / 制表 / 换行 / 回车），**非空白垃圾一律当损坏返回 nil**；尾随空白是合法 JSON，仍照常解出同一份快照
- 测试：`ShelfStoreTests` 补**并发互斥**两组断言（6 线程同时 `add` 18 张 → 索引一条不丢、文件都在盘上；
  6 线程 `add` + `remove` + 对同一条目 `updateDocument` 混跑 → 新条目不掉、`revision` 恰好 `1 + 线程数`）；
  `VersionedSnapshotStoreTests` 补尾部垃圾（NUL / 文本 / 再一个 JSON / 空白后跟垃圾 → nil；空白 → 仍解出）与
  `trailingIsWhitespaceOnly` 纯逻辑断言；`LaunchGuideDiagnosticsTests` 补 `MaskFocusPolicy` 断言（自己已 active /
  普通 App / 前台是自己未激活 / 拿不到前台信息 → 重激活；5 个系统弹窗白名单项 → 不重激活；大小写、精确匹配、
  Finder / Dock 不算弹窗）；`TranslationTests` 补「两次 `makeHostView()` 不是同一实例 + 宿主不拦鼠标」；
  fuzz 的 `snapshot.truncated` 按新口径断言（尾部垃圾全空白 → 仍解出，含非空白字节 → 必须 nil），
  `bash scripts/fuzz.sh` 默认 seed 与 `--seed 12345` / `1` / `20261228` 全部 23 个案例通过；
  `docs/TESTING.md` 的「已修的历史问题」补上 seed `12345` 那一条；合入后全量 70 组 / 8436 项
  （`ShelfStore` 260 → 271、`VersionedSnapshotStore` 17 → 34、`LaunchGuideDiagnostics` 114 → 136、`Translation` 72 → 75）

## [1.0.68] - 2026-12-28

### 优化（更新检查更快：首源即出 + 启动延迟 1.5 秒 + 手动检查轻提示）

- **首源即出**：多源检查原来用 `withTaskGroup` 收齐 GitHub + Gitee 两源才选版本，耗时 = max(两源)；现在 `Domain/UpdateSources.swift` 新增 `UpdateSourceRace`——所有源并发查，**第一个验签通过的 feed 立即返回**（慢源卡满 5 秒超时也不再挡弹窗）；慢源继续后台查，迟到结果按 `UpdateFeedSelection.decideLate` 处理：更高版本 → 补提示（本轮弹窗结束后接着弹新版本；已开始下载则跳过）、同版本 → 合并下载镜像（弹窗期间合入的镜像在点「下载并安装」时直接生效）、同版本 `sha256` / `minOS` 不一致 → 只记日志（已采用的首源 appcast 验签通过，仍可用）、更低 / 版本号解析失败 → 忽略；全部失败才算检查失败，错误优先 `signatureInvalid`；发布页跟随先到的成功源
- **启动延迟 5 秒 → 1.5 秒**：`AppDelegate` 启动后 1.5 秒即自动检查更新（24 小时内仍只查一次、失败静默）
- **手动「检查更新…」轻提示**：菜单 / 设置点检查后居中显示「转圈 + 正在检查更新…」小浮窗（`Flows/UpdateCheckingHUD.swift`，非激活不拦鼠标；延迟 0.15 秒再出，结果 / 报错即收起；新增 1 条文案，9 份译文表 661 → 662 条）
- 测试：`UpdateTests` 394 → 419（`decideLate` 全部决策分支、`UpdateSourceRace` 首源即出不等的计时、全部失败错误优先 `signatureInvalid`、先失败不判死、迟到失败回调、空源兜底）；`L10nTooltipTests` 141 → 142（新增轻提示文案 9 种语言译文）；全量 70 组 / 8383 项；`docs/RELEASE.md`、`docs/TESTING.md` 同步

## [1.0.67] - 2026-12-28

### 重构（通用使用习惯排行框架：泛型引擎 + 颜色 × 大小样式组合）
- **通用泛型引擎**（`Domain/UsageRanking.swift`）：`UsageRanking<Key: Hashable>` / `UsageEntry<Key>` 管记录（总次数 + 最近使用时间 + 90 天时间戳）、去重合并、每桶 16 条 LRU 容量、三种排序模式（常用优先 / 最近使用 / 近期趋势）与窗口次数；`aggregated(by:)` / `merge` 可把 key 投影到另一维度（如样式组合 → 颜色）；`UsageRankingPreferencesStore` 改名为通用偏好（新键 `tShot.usageRankingPreferences.v1`，兼容读旧 `tShot.colorRankingPreferences.v1`）
- **样式组合按工具分桶**（`Domain/StyleUsage.swift`）：`StyleComboKey = (RGBAColor 1/1000 量化颜色, sizeHalfSteps 0.5 步长大小)`，`UsageHistory` 每个标注工具一个 `style.<tool>` 桶；颜色排行由所有桶按颜色聚合投影得出（单一数据源）；`UsageHistoryStore` 独立版本化快照 `tShot.usageHistory.v1`，旧 `ToolStyleStore` 的 `colorUsages` / `recentColors` 迁移进 `legacy.colors` 占位桶（只参与颜色聚合）；`ToolStyleStore` 只保留工具样式与上一色
- **记录时机 = 新标注落成**：拖完松手 / 序号点放 / 文本落字时记一次（工具 + 颜色 + 大小）；调色盘松手、拖滑块不计数；「恢复默认工具样式」同时清空使用历史
- **色盘面板 UI**：底部新增本工具常用样式胶囊（色点 + 大小，最多 3 个，点一下同时套颜色 + 大小，进撤销栈），常用色色块行由组合聚合（最多 6 个）；颜色 / 组合变化进渲染缓存键（仅色盘打开时计算）；VoiceOver 暴露「常用样式 N」（HEX · 大小）按钮项；宽度 144 不变，面板按行数加高（只有样式 144×144 / 两者 144×166）
- **设置与文案**：设置 → 标注改为「常用项排序」+ 新提示；新增「常用样式」并替换 2 条旧文案，9 份译文表 660 → 661 条
- 测试：新增 `UsageRankingTests.swift`（103 项：泛型引擎三模式 / 窗口边界 / LRU / 合并 / 投影 + key 量化 + 分桶 / 聚合 + 快照与迁移 + 偏好与旧键兼容）；`StylePersistence` 精简为只测样式与上一色（631 → 577）；`ToolbarLayout` 新增样式胶囊行断言（158 → 171）；`AccessibilityItems` 新增样式胶囊按钮项（265 → 273）；全量 70 组 / 8287 → 8357 项；`docs/FEATURES.md` / `docs/USAGE.md` / `docs/TESTING.md` 同步

### 修复（fuzz 抓到的 7 个边界问题 + 弹窗层级 / 安全按键 / 死参数）

- **非有限坐标不再出假裁剪框**：`CaptureGeometry.pixelRect` 原来只挡了屏幕尺寸，`globalRect` / `imageSize` 里的 NaN / ±inf 经 `CGRect.integral` / `intersection` 会变成一个「看着合法」的满宽矩形；现在屏幕 / 选区 / 图像尺寸必须全部有限且图像尺寸为正，否则返回 nil。`capturePixelSize` 同样补上有限性校验并把单边像素夹到上限（之前 `Int((pointSize.width * scale).rounded())` 遇 NaN 直接 `SIGTRAP`）
- **等比拉伸不再越出本屏**：`SelectionGeometry.resized(proportional:bounds:)` 的边中点手柄（`left/right/top/bottom`）只夹了「对称的那一维」，被拖的那一维能跑出 bounds；现在两个维度都夹
- **跨屏方案对 inf 设防**：`CrossScreenCompose.plan` 的 `pixelSize >= 1` 判不出 ±inf（会给出 `scale = inf` 的方案），现在屏幕 frame / 像素尺寸 / 选区必须有限，脏屏直接跳过；`CrossScreenCombine.plan` 丢掉点尺寸 / 像素尺寸非正或非有限的脏块，并按选择顺序建索引时改用 `uniquingKeysWith`（重复 `imageIndex` 不再 `Fatal error: Duplicate values for key` trap）
- **夹取函数补齐 `isFinite`**：`PinOpacity.clamped` 遇 NaN / ±inf 回退上限 100%（之前 `min/max` 直接透传 NaN，`title(for:)` 还会 `Int(NaN)` trap），`RecordingGeometry.evenPixelValue` 遇 NaN / ±inf 回退 2、极大值夹到上限（之前 trap）
- **错误弹窗不再「看不见却抢输入」**：截图流程的 `showError` / `showOCRError` 与退出确认 / 结束录制确认的 `NSAlert` 抬到 `screenSaver + 2`（比全屏遮罩与录制红框高一档），统一走新增的 `UI/AlertPresentation.swift`
- **回车真的落到安全项**：退出确认（`AppDelegate.applicationShouldTerminate`）与结束录制确认（`RecordingFlowController.requestStopWithConfirmation`）的注释写着「回车 / Esc 都走安全项」，但把 `buttons[0].keyEquivalent` 改成 `\u{1b}` 后没有任何按钮绑 `\r`；现在第一个按钮绑回回车、Esc 由本地键盘监听映射到同一个按钮（`AlertPresentation.runSafeConfirmation`）
- **死参数清理**：`MaskFocusKeeper.start(onEscape:)` 的回调存了从未调用（三个遮罩流程传的取消闭包都是死代码），删掉这个参数与三个调用点，注释改成「只管焦点看门狗，Esc 仍由遮罩视图的本地键盘事件处理」
- 测试：`GeometryTests` 补 NaN / ±inf / 负 imageSize → nil、`capturePixelSize` 脏输入、等比边中点手柄夹 bounds、跨屏脏屏与重复 `imageIndex`；`PinOpacityTests` 补 NaN / ±inf 夹取与 `title`；`RecordingTests` 补 `evenPixelValue` 的 NaN / ±inf / 极大值；`L10nTooltipTests` 补遮罩操作提示 5 条 + 长截图面板说明 3 条译文校验；`docs/TESTING.md` 的 fuzz「已知问题」清单清空（默认 seed 23 个案例全过）；合入后全量 69 组 / 8287 项（v1.0.66 发版时 8252 项）

### 修复（补齐 8 条缺失译文）

- 9 份 `L10nCatalog*.swift` 补上 8 条（分支内 591 → 599 条；与 main 的 652 条取并集后为 660 条）：选区遮罩常驻操作提示 5 条（录制选区 / Shift 多窗口 / 全局 OCR / 已框选 / 未框选）与长截图预览面板说明 3 条（无障碍 help、滚动即可自动拼接、退出请点「取消」· Esc 不生效）。之前这 8 条没有 key，9 种语言一律回退英文
- 全仓另有约 181 条 `L10n.t` 调用在译文表里没有 key（`Update*` / `Recording*` / 设置页说明等历史文案），**这批不动**，留给后续单独批量补

### 测试
- **纯逻辑层随机 fuzz / 属性测试套件**（`Tests/Fuzz/` + `scripts/fuzz.sh`）：固定 seed（默认 `4028768292` = 0xF0222024）
  的伪随机输入跑 23 个案例，`bash scripts/fuzz.sh` 几秒跑完；`--seed` / `--iterations` / `--case` / `--list` /
  `--fail-fast` / `--trace` / `--exclude` 可选。每个案例单独起进程，崩溃（trap）只丢那一个案例并汇报 seed、案例名与
  退出码；第 i 次迭代用 `(seed, 案例名, i)` 派生独立子流，失败打印「断言位置 + 迭代号 + 输入值 + 复现命令」。
  被测源码列表从 `scripts/test.sh` 解析（不进 `test.sh` 编译列表，测试组 / 断言计数不变）。覆盖：坐标换算与跨屏拼接
  （8 个案例：脏坐标 / 非有限值 / 嵌套单调 / 手柄命中 / 等比拉伸 / 跨屏放置不重叠）、版本化快照编解码
  （5 个：随机字节 / 前缀截断 / 未知版本 / 15 个 store 读脏数据回退默认 / 合法快照逐字段改坏后仍在合法值域）、
  布局几何（4 个：角标与提示条夹在屏幕内且不压选区、按钮不重叠、译文浮窗三级定位、预览等比、行 / 分区槽位不重叠）、
  数值夹取（3 个：NaN / ±inf 之后仍在承诺值域、帧率与采样率归一化、像素取偶、GIF 帧延迟一秒凑满）与本地化
  （3 个：随机模板与文档口径参考实现对拍、随机抽查 9 份译文表的占位符数量、首选语言解析）
- fuzz 首跑即在 `docs/TESTING.md` 的「已知问题」里记下 7 个真实问题（**同批次已全修**，见上面「修复（fuzz 抓到的 7 个边界问题…）」）：
  `CaptureGeometry.pixelRect` 非有限输入返回假矩形而不是 nil、`SelectionGeometry.resized` 的 Shift 等比边手柄
  不夹 bounds、`CrossScreenCompose.plan` 对 `pixelSize = inf` 不设防、`PinOpacity.clamped` 缺 `isFinite` 守卫
  （NaN 透传、`title` 还会 trap）、`CaptureGeometry.capturePixelSize` / `RecordingGeometry.evenPixelValue` 遇 NaN trap、
  `CrossScreenCombine.plan` 重复 `imageIndex` 时 `Dictionary(uniqueKeysWithValues:)` trap；每条都带一行复现命令

## [1.0.66] - 2026-12-28

### 新增
- **直线 / 测量（尺寸标注）**：直线工具的属性区新增**「直线 / 测量」切换按钮**（跟「线型」按钮同一套样式与布局；直线工具激活、或当前选中的标注含直线时才出现；开启测量模式时反色高亮，悬停气泡沿用遮罩自绘气泡）。测量线 = 线身 + **两端短竖刻度**（垂直平分端点，长度 = 线宽 × 3，下限 6 点）+ **水平数值标签 `<N> px`**（N = 两端视图坐标距离 × 当前出图口径的「每点像素数」，四舍五入取整，斜线按欧氏距离）；**数值永远从几何现算，不写进文档**。每点像素数复用现有换算、不另造：遮罩 = 屏幕 `backingScaleFactor`（与尺寸角标 / 选区数值编辑 / 放大镜同源）、历史编辑窗口 = 源图像素 ÷ 画布点、导出 = 输出像素 ÷ 点，统一取自 `AnnotationPainter` 的「视图坐标 → 源图像素」映射。文字**始终水平**（不随线角度转，画布 / 导出旋转翻转也不会带歪），底块为标注色实心圆角矩形 + 反差色数字（跟颜色 / 不透明度 / 线宽走）。**已画的线可在直线 ↔ 测量之间双向切换**（几何不变、不重画、一步撤销；多选时把选中的全部直线统一切换），切换同时改直线工具默认模式并持久化（下次用直线工具拖出来就是测量线；模式与线型互不干扰）。**标签位置可用户控制**：默认贴线中点、朝法线方向偏移（斜线也不压线），贴到选区 / 画布边缘自动翻到另一侧；选中测量线后标签上有可拖手柄（描边圈 + 角上小圆点），位置存成「沿线比例 + 垂直偏移」（默认态不写字段），拖两端点改线长时按比例跟随；**双击标签**复位到默认位置，拖动全过程只记一步撤销。命中优先级 **标签手柄 > 两端端点 > 线身拖动**（热区 ≥ 20 点，细线也好点中）；测量线没有箭头（「箭头方向」按钮本来就不出现在直线属性区），线型 / 颜色 / 线宽 / 不透明度照旧生效；⌘D 复制 / Delete / 方向键微调 / ⌘] ⌘[ 图层 / 撤销重做照常。**旧文档兼容**：文档里缺 `isMeasure` 字段 → 按普通直线解码（默认值 / 默认标签位置都不写进 JSON）
- 文案：新增 4 条（直线 / 测量按钮与悬停说明、测量模式名、无障碍「测量线 N 像素」），9 份译文表 591 → 595（与下面水印的 49 条、色盘常用色的 8 条合计 652 条）
- 测试：新增 `Tests/Domain/MeasureAnnotationTests.swift`（96 项：像素换算与取整 / 斜线距离 / 刻度 / 标签默认定位与贴边翻转 / 归一化位置往返与线长跟随 / 热区 / Codable 向后兼容）；`AnnotationPainterTests` 44 → 62（测量线刻度与标签像素断言、每点像素数取自 `viewToImage`、CTM 旋转 90° 时标签仍水平、导出路径同样烧进刻度与标签）、`ToolbarLayoutTests` 149 → 155（与水印断言合计 158）、`StylePersistenceTests` 582 → 595（与色盘常用色断言合计 631）、`SelectionInteractionTests` 115 → 128、`L10nTooltipTests` 132 → 140；全量 69 组 / 8252 项；`docs/TESTING.md`、`docs/FEATURES.md`（含已知限制：录屏实时标注暂不支持测量线、成品再缩放不改数字）、`docs/USAGE.md` 同步
### 新增 / 优化（色盘常用色：频次排行 + 三种可配置排序模式）
- **色盘底部从「最近用色」升级为「常用色」**：在色盘里调完松手才记一次使用（总次数 + 最近使用时间 + 时间戳；时间戳只留最近 90 天）；`ToolStyleStore` 快照新增 `colorUsages`（`count` / `lastUsedAt` / `uses`），最多跟踪 16 条（超出按 LRU 淘汰最久没用的）、色盘最多显示 6 个；旧 `recentColors` 只读迁移为 `count = 1` 并保留原顺序，新快照不再写旧字段；排序偏好独立存 `ColorRankingPreferencesStore`（避免样式写盘覆盖排序偏好）
- **三种排序模式**（`ColorRankingMode`；设置 → 标注 →「色盘常用色排序」，默认「常用优先」）：**常用优先**（总次数降序 → 最近使用降序）、**最近使用**（最近使用降序 → 总次数降序）、**近期趋势**（统计窗口内次数降序 → 总次数降序 → 最近使用降序）；**趋势统计窗口**可配置 7 / 14 / 30 / 90 天（默认 30 天，仅「近期趋势」下可改）；`rankedRecentColors(now:preferences:)` 支持注入时钟单测（窗口边界 / 打平 / 三模式）
- **无障碍与文案**：色盘底部色块 VoiceOver 标签改「常用色 N」，新增设置项 / 模式名 / 窗口格式 / 提示文案共 8 条，9 份 `L10nCatalog*` 640 → 648 条（与直线 / 测量的 4 条合计 652 条）
- 测试：`StylePersistence` 重写为使用记录 / 三模式 / 窗口边界 / LRU / 迁移 / 偏好快照断言（582 → 618；与直线 / 测量断言合计 631）；全量 69 组 / 8252 项；`docs/FEATURES.md` / `docs/USAGE.md` / `docs/TESTING.md` 同步

### 修复 / 优化（防返工 + 颜色手感）
- **整图旋转 / 翻转可撤销**：`R` / `H` / `V` 每一步进撤销栈，误按可 ⌘Z 恢复；撤销快照 `AnnotationDocument` 补上整图变换（`outputTransform`，老调用点缺省为恒等），撤销 / 重做 / 重新框选恢复时选区 + 标注 + 变换一起还原
- **误触小选区不再清空标注和历史**：拖框太小 / 单击误触会还原按下前的选区、标注与整图变换（之前会清空标注并 `history.reset()`，连撤销都救不回来）；重新框选 / 窗口单击也进撤销历史、不再重置旧历史（新截图流程仍以新选区 + 空标注 + 原始方向作当前文档，⌘Z 可回到框选前的整份文档）
- **最近用色**：色盘调出来的颜色自动记入最近用色（去重置顶、最多 6 条、`ToolStyleStore` 快照持久化、跨重启保留；老快照缺字段 / 坏类型回退空且不影响样式载入）；色盘面板底部多一行色块，点一下即套用并收起色盘（VoiceOver 作为按钮暴露，标签「最近取色 N」+ HEX 值）
- **点当前色换回上一色**：每个工具记着自己的上一色（色盘拖动中间帧不记，松手记拖动前的颜色），再点当前预设色点在两种颜色间快速切换（按工具独立、内存态不持久化）
- 测试：`StylePersistence` 新增最近用色 / 上一色断言、`ToolbarLayout` 新增色盘最近用色色块行布局、`AccessibilityItems` 新增最近用色色块无障碍项、`DocumentModel` 新增整图变换快照与重新框选撤销断言；`docs/FEATURES.md` / `docs/USAGE.md` / `docs/TESTING.md` 同步

### 优化
- **长截图预览面板常驻操作说明**：按钮上方新增两行说明「在选区内滚动页面即可自动拼接」/「退出请点「取消」· Esc 在此模式不生效」——长截图把焦点还给原 App 后收不到 Esc，明确告诉用户退出走面板「取消」按钮；面板高度 392 → 428（预览视口仍 240），无障碍 help 同步；`LongCapturePreviewLayoutTests` 88 → 93（新增操作说明区域在面板内、两行高 28、宽 240、位于状态与按钮行之间）；`docs/FEATURES.md` / `docs/USAGE.md` 同步

### 新增（水印：文字 / 图片，按图独立保存 + 水印库）
- **水印按图独立**：`AnnotationDocument` / `CaptureDocument` 新增可选 `watermark`（老文档缺字段解码为 nil，新图默认**无**水印）；水印跟着这张图的文档进撤销 / 重做快照与 `{id}.doc.json` 持久化，历史截图重编辑可继续改
- **`Domain/Watermark.swift`**：值类型配置 —— 文字（`{date}` → yyyy-MM-dd、`{time}` → HH:mm 占位符、字体、字号 = 图片**短边**百分比）、图片（`assetID` 内容寻址）、颜色、描边开关（描边色自动反色、线宽随字号）、透明度 0.05–0.5（默认 0.12）、角度 -90…90（默认 -30）、布局 平铺（水平 / 垂直间距 + 交错）/ 单条（九宫格锚点 + X / Y 偏移）；常量与夹取函数（损坏数据回退默认）+ 宽容 `Codable`
- **`Domain/WatermarkLayout.swift`**（纯算法，有单测）：占位符替换（注入时间）、项尺寸、平铺中心点（按旋转后外接矩形算步长、最少行列数铺满整张画布，旋转后也不露白角；项数上限防极端参数）、单条中心点（锚点取自画布内缩半个项尺寸的矩形）
- **`Domain/WatermarkPainter.swift`**：预览与导出唯一绘制实现（CoreText 排一行 + 墨迹居中 + 先描边后填充；图片等比缩放 + 透明度）；`AnnotationRenderer.render(...)` 新增可选 `watermark` 参数，画完所有标注后把 CTM 还原成输出像素坐标系再画水印（**永远在最顶层**，百分比按输出短边算，1x / 2x 一致）；复制 / 保存 / 贴图 / 历史缩略图自动带上
- **水印库 + 图片资产库**（`Domain/WatermarkLibrary.swift`）：条目列表存 `Application Support/tShot/watermarks/library.json`（`VersionedSnapshotStore` + 原子写 + 逐条容错）；导入的图片按内容 SHA-256 复制进同目录 `<sha256>.<ext>`（重复导入自动去重），文档只存 assetID；删条目时按「库条目 + 当前文档 + 暂存文档」合并引用清理没被引用的资产；应用条目 = 值拷贝（之后改条目不影响已应用的水印）
- **界面**：工具栏右侧新增显式**水印**按钮（水滴图标 + 悬停说明「水印（点击设置文字 / 图片水印）」+ 无障碍元素），点开 `UI/WatermarkPanelController` 浮窗：为当前图片加水印开关 / 水印库列表（名称 + 缩略图，点选即应用并可撤销；存为库条目… / 删除条目）/ 编辑区（类型、文本与字体、字号或宽度、选择图片…、颜色、描边、透明度、角度、平铺间距与交错、九宫格锚点与偏移）；改动即时进画布预览，拖滑块松手 / 关面板才记一步历史；面板预填上次用过的那套参数（`WatermarkPreferencesStore`）
- 文案：新增 49 条（10 份 `L10nCatalog*` 补齐译文，591 → 640 条；与直线 / 测量的 4 条、色盘常用色的 8 条合计 652 条）；无障碍清单同步工具栏水印按钮；测试新增 `Tests/Domain/WatermarkTests.swift`（222 项），`ToolbarLayoutTests` 140 → 143（与直线 / 测量断言合计 158）、`AccessibilityItemsTests` 255 → 258（合并后 265）；全量 69 组 / 8252 项，`docs/TESTING.md` / `docs/FEATURES.md` / `docs/ARCHITECTURE.md` 同步

## [1.0.65] - 2026-12-28

### 修复 / 优化
- **选区遮罩 Esc 退不出**：遮罩在屏期间 App 被别的 App / 系统弹窗抢走激活时，本地键盘事件到不了遮罩，按 Esc 完全没反应（实测 `open -a Safari` 抢焦点后遮罩卡死，之前移除全局裸 Esc 热键后失去兜底）。新增 `App/MaskFocusKeeper.swift`（**焦点看门狗**）：遮罩存续期间监听 `didResignActive`，把 tShot 重新激活（最多重试 3 次；不注册全局热键、不吞任何按键），截图 / 录屏选区 / 取色三个遮罩都在上屏时 `start`、关窗 / 弹保存面板前 `stop`（先停再还焦点）；裸 Esc 的取消匹配也接受 Shift / Option / Command / Control 修饰键（按住 Shift 多窗口点选 / 约束正方形时按 Esc 同样能退出）；取消改绑到别的键后 Esc 不再误取消
- **选区遮罩常驻操作提示**：遮罩底部居中新增悬浮小胶囊，随状态显示下一步操作——未框选「拖拽框选区域 · 单击选窗口 · 按住 Shift 选多窗口 · ? 快捷键 · ESC 取消」、已框选「↩ 确认 · ? 快捷键 · ESC 取消」、Shift 多窗口点选「点击窗口 / 桌面切换选择 · 松开 Shift 完成 · ESC 取消」、录制选区未框选「拖拽框选录制区域 · ESC 取消」（框好后尺寸角标已提示，不重复）、全局 OCR「框选要识别的区域 · 松手自动识别 · ESC 取消」；键位取当前自定义快捷键配置；文档编辑器 / 被动跨屏遮罩、文字 / 数值编辑、速查浮层打开时不显示；走 chrome 叠加层与渲染键缓存，不增加重绘负担
- 测试：`SelectionShortcuts` 490 → 509（Esc 带修饰键 / 取消改键不误触发 / 五种状态的操作提示中英文案）、`SelectionOverlayLayout` 176 → 182（操作提示底部居中 / 超宽 / 小屏夹取）；全量 67 组 / 7783 项；`docs/TESTING.md`、`docs/FEATURES.md`、`docs/USAGE.md` 同步

## [1.0.64] - 2026-12-28

### 移除（长截图自动滚动）
- **移除长截图自动滚动功能**：macOS 27 上自动滚动要往系统里发合成滚轮事件（`CGEvent.post`），会被 EventQuarantine 拒收——只有把辅助功能权限开到很大范围才生效，产品上决定整个功能直接砍掉（不是隐藏按钮）
- 删除自动滚动专属实现：`Domain/AutoScrollPlan.swift`（滚动节奏 / 停止原因 / 起点权限判定 / 坐标换算）、`Domain/AutoScrollTicker.swift`、`Domain/AutoScrollFeature.swift`（调试开关）、`Capabilities/LongCapture/AutoScrollEventPoster.swift`（合成滚轮 + 光标 park）、`Capabilities/LongCapture/AutoScrollTrace.swift`（遥测）、`App/AccessibilityPermission.swift`（仅自动滚动用）；以及 `Tests/Domain/AutoScrollPlanTests.swift`、`Tests/Domain/AutoScrollTickerTests.swift`、`Tests/Domain/AutoScrollLoopTests.swift`、`Tests/Capabilities/LongCapture/PixelClosedLoopTests.swift` 与整个 `scripts/autoscroll-trace/` 遥测脚手架
- `LongCaptureController` 去掉全部自动滚动状态 / 队列 / 计时器 / start·stop·tick / 反馈锁 / 光标 park / 权限提示 / 停止提示 / 调试自动开滚（`TSHOT_AUTO_SCROLL*`）与 `AutoScrollTrace` 的 frame、sync 遥测（`TSHOT_LONGCAPTURE_DEBUG_RECT` 调试选区直进一并移除，它只服务于自动滚动闭环）；`LongCaptureSession.lockDirectionDown()` 与面板高度里那一行按钮（426 → 392，预览视口仍 240）同步去掉
- 面板 / 无障碍 / 文案：`LongCapturePreviewView` 去掉自动滚动按钮的绘制、悬停、命中与 `showsAutoScroll` / `isAutoScrolling` 状态；`AccessibilityItems` / `AccessibilityLabels` 去掉 `autoScroll` 按钮项与权限 / 停止提示文案；首次引导里的「长截图自动滚动需辅助功能」删掉（只留麦克风按需说明）；9 份译文表删掉 13 条不再被引用的自动滚动词条（604 → 591）
- **保留**：手动滚动拼接（四向自动识别 + 中间帧补拼 + 流式 / 轮询抓帧）、选区滚轮方向提示（`ScrollWheelDirectionMonitor` / `scrollDirectionHint`，只读滚轮、不拦滚动、不需要任何授权）、还焦点给原 App（`restorePreviousApp`）与手动滚动相关的全部能力
- 测试与文档：`AccessibilityItemsTests`、`LongCaptureSessionTests`、`LongCapturePreviewLayoutTests`、`LaunchGuideDiagnosticsTests`、`L10nTooltipTests` 同步；`docs/TESTING.md`、`docs/FEATURES.md`、`docs/USAGE.md`、`docs/ARCHITECTURE.md`、README、SECURITY 权限说明同步

### 新增 / 交互改版（OCR 结果面板：翻译开关 + 译文浮窗）
- **OCR 结果面板只显示原文**：删掉底部「原文 / 译文」分段切换、「翻译」执行按钮与主面板上的方向下拉、翻译错误提示行；文本区永远只有 OCR 原文，「复制」继续复制原文
- **「翻译」开关按钮**：系统支持离线翻译且探测到可用方向时才出现在底部按钮条（`pushOnPushOff`，按下态 = 译文浮窗开着；悬停说明按开关状态切换）；关掉开关或关掉译文浮窗（红叉 / Esc）都收起浮窗并取消在飞的翻译任务，主面板关闭时一并收窗（不产生来回回调）
- **译文浮窗**（新 `UI/OCRTranslationPanelController.swift`）：紧挨主面板弹出（优先右侧 8pt、顶部对齐 → 右侧放不下贴左侧 → 两侧都放不下放主面板正下方左对齐，定位纯函数在 `Domain/OCRPanelLayout.swift`）；显示即自动翻译，状态行给「翻译中…」/ 失败原因；方向下拉（多方向时才显示，改动即重译）、失败后的「重试」、「复制译文」（还没有译文时禁用，1.2 秒「已复制」）都在浮窗里
- **精确识别替换原文后**：开关是按下态就用新文本自动重译；新文本下没有可用翻译方向则把开关拨回 off 并收起译文浮窗
- **按钮条宽度自适应**：最小宽度 = 左右边距 + 各可见按钮宽 + 间距（`OCRPanelButtonBar`），按钮显隐变化时更新 `minSize` 并把窗口加宽到放得下，窄到极限也不重叠
- 文案：新增 7 条（9 份译文表 597 → 604）；测试新增 `Tests/Domain/OCRPanelLayoutTests.swift`（98 项），`AccessibilityAuditTests` 180 → 208、`L10nTooltipTests` 130 → 132 项；全量 71 组 / 8472 项，`docs/TESTING.md` 同步

### 修复（发版脚本失败善后与静默失败）
- **`scripts/release.sh` 失败善后**：提交 / 打 tag / 推送 / GitHub Release / Gitee 推送与建 Release 各步失败统一经 `release_failed` 按已完成步骤处理；还没推到任何远端时自动撤销本地 release 提交与 tag（`git tag -d` + `git reset --keep HEAD~1`，撤不干净给出手动命令），已推送到部分远端时明确告知剩余人工收尾项；`finalize_doc` 归档失败与打包失败自动 `rollback_docs`（`git checkout HEAD --`，连带重置暂存区，回滚失败给出完整手动命令）；`gh` 预检前移到提交 / 打 tag 之前（`gh auth status`、`gh repo view`），`gh release view` 只有明确 "release not found" 才算未占用，其它错误不再误判为可发布；`read` 读版本号 / 确认输入遇到 EOF / 管道失败不再因 `pipefail` 静默退出（版本号读不到明确报错，确认按取消处理）；`release.conf` 的 `GITEE_REPO` 读取失败在 `make-release.sh` 里明确报错
- **`scripts/make-release.sh` appcast 产出**：`docs/RELEASE_NOTES.md` 读不到或没有任何 `## [x.y.z]` 版本说明时非 0 退出（否则 appcast 的跨版本 `history` 会整段缺失）；appcast 先写临时文件、签名成功后再原子落位 `build/release/appcast.json`，签名失败 / 签名为空 / 写入失败均报错且不留半成品

### 修复（退出确认 / 暂存失败可见 / 贴图归位）
- **退出确认与收尾清理**：`AppDelegate.applicationShouldTerminate` 在录屏或截图 / 长截图进行中先弹确认（Esc / 回车走「取消」，确认框层级抬到 `screenSaver + 2` 盖住录制红框与控制条）；`applicationWillTerminate` 清理本次进程未收尾的 `tShot-recording-*` / `tShot-trim-*` 临时文件并执行 `ShelfStore.reclaimOrphans()`
- **暂存 / 历史删除失败不再静默**：`AppDelegate+Menu` 的暂存复制 / 保存 / 删除 / 清空与 `HistoryWindowController` 的删除失败弹 `L10n` 错误提示；`ShelfStore` 两阶段提交的回滚抽成 `rollbackReplacedFiles`，回滚失败写 `Shelf` 日志并保留 `.tshot-shelf-bak-*` 备份（删新文件失败时不强搬备份，免连旧文件一起毁），坏索引备份失败 / 源图收紧 0600 失败 / 清理旧备份失败均记日志；`remove` / `clear` 删除失败返回 `false`
- **贴图归位与倍率**：`PinManager` / `PinWindowController` 贴图倍率按目标屏（`screenForPin`）取；监听屏幕配置变化把贴图窗口夹回可见范围
- **死代码清理**：删除 `MaskEscapeMonitor` 从未被读取的 `onEscape` / `isFallbackRegistered` / `hasActiveCallback`，随后移除整个 `MaskEscapeMonitor` 类型及 `CaptureFlowController` / `ColorPickerFlowController` / `RecordingFlowController` 的残留调用（Esc 完全由各遮罩视图的本地键盘事件处理）
- 文案：新增 9 条（9 份译文表 585 → 594，合并后续批次后共 597）；测试 `ShelfStoreTests` 242 → 260、`L10nTooltipTests` 130 项同步

### 修复（全局热键录制互斥 / 注册失败回滚）
- **录制互斥**：新增 `Domain/HotKeyRecording.swift`（`HotKeyRecordingArbiter` 全局唯一当前录制者），`HotKeyRecorderView` 开始录制前先取消旧录制者（移除其 local monitor）；`SettingsWindowController` 在全局热键录制开始时取消选区快捷键录制框，双向互斥
- **失焦恢复热键**：`SettingsWindowController` 补 `windowDidResignKey` → `cancelHotKeyRecording()`，取消录制经 `onRecordingStateChange(false)` 重新注册全部全局热键，不再永久 suspend
- **注册失败回滚**：`HotKeyCenter.register()` 返回 `HotKeyRegistrationResult`（含注册失败状态）；`update()` 按 `Domain/HotKeyApply.swift` 的纯逻辑在失败时回滚原配置并重新注册旧键，`AppDelegate` 仅在成功时落盘 / 刷新菜单，失败把 `L10n` 文案回传给录制框（红字 + 抖动），「恢复默认」改走统一 `resetHotKey` helper 同样失败回滚并提示
- 测试：新增 `Tests/Domain/HotKeyRecordingTests.swift`（`HotKeyRecordingArbiter` 42 项 + `HotKeyApply` 45 项），已加进 `Tests/Support/main.swift` / `tShotHarnessTests.swift` / `scripts/test.sh` / `project.xcproj`

### 修复（录屏链路审计）
- **停止 / 失败不重复弹窗**：`RecordingFlowController` 开录途中停止按正常取消处理（`notRecording` / `StartCancelledError` 不弹窗），`onRecordingDidEnd` 幂等、录制失败弹窗只弹一次；`cancelAll` 加 `isFinishing` 守卫避免与在飞 `stop()` 抢删成品；接入抓屏流异常回调，系统收流时立刻收尾报错
- **失败不再静默**：`ScreenCaptureKitStream` / `ScreenRecorder` 把 `didStopWithError` 与 `stopCapture` 失败经 `ScreenStreamReporting` 上报，`stop()` 抛 `streamFailed` 不静默截断；空 catch 记录并区分已停 / 真失败；`isCancellation` 识别正常取消；`RecordingTrimmer` 音轨拼接失败、动图解码失败显式抛错（不再静默丢帧 / 丢音轨）；`RecordingOutput` 0600 权限收紧失败记日志
- **性能**：`RecordingCompositor` 用 `CVPixelBufferPool` 复用输出缓冲；`RecordingAudioMixer` 读游标替代 `removeFirst`；`ScreenRecorder.pause()` / `resume()` 不在主线程 `frameQueue.sync`
- 文案：新增 2 条补齐 9 份译文表；测试 `RecordingTests` 203 → 245、`RecordingAudioTests` 288 项、`RecordingOverlayTests` 76 项同步；全量 70 组 / 8344 项，`docs/TESTING.md` 同步

## [1.0.63] - 2026-12-26

### 安全/健壮性（R2 评估剩余 P2/P3）
- **调试开关 Release 编译剔除**：`TSHOT_LONGCAPTURE_DEBUG_RECT`、`TSHOT_AUTOSCROLL_TRACE`（含 `_PATH`）、`TSHOT_AUTO_SCROLL`（含 `_AUTOSTART` / `_SECONDS`）、`TSHOT_CANVAS_RAM`、`TSHOT_LONG_CAPTURE_STREAM` 及对应调试 defaults 读取只在 Debug 生效，Release 编译剔除、恒走默认（自动滚动 / 流式抓帧恒开、画布恒 mmap、遥测恒关不做 IO、调试选区直进与自动起停不生效）；`AutoScrollTrace` 单文件 8 MB 上限，自定义路径 `O_NOFOLLOW` + `O_NONBLOCK` + `fstat` 只接普通文件
- **截图 / 长截图输出并发**：保存面板写盘、自动保存、暂存 PNG 编码与索引写盘全部移到后台（`CaptureOutputWork`：整图编码 / 写盘走 global，暂存索引走串行 `shelfQueue`），主线程不再整图编码；确认 / 复制 / 贴图 / 保存入口统一 `isFinalizing` 重入守卫 + 保存面板 `isSaving` 守卫（异步收尾期间连按只生效一次，失败恢复遮罩仍可重试）；截图 / 暂存临时文件 0600 独占创建（`O_EXCL | O_NOFOLLOW`）、失败 / 成功后清理无残留，录屏替换暂存文件收口 0600；启动清理超过 24 小时的 `tShot-recording-*` / `tShot-trim-*` 遗留
- **流式抓帧生命周期**：`ScreenRegionStreamCapturer.stop()` 置 stopped / 清回调 / 取消看门狗并返回停流任务，`waitForStop()` 等系统侧 `stopCapture()` 真正完成（含停流后才返回的起流回滚任务）后再起轮询；起流前 / `preparePlan` / `startCapture` / 重建 filter 各阶段取消与 stop 竞态统一静默回滚，迟到回调锁内丢弃；`LongCaptureController` 轮询抓帧源 / 流帧像素尺寸 / 屏幕 frame 缓存加锁，`workQueue` 不跨线程碰 `NSScreen` 与主线程状态
- **暂存存储加固（`ShelfStore` / `Annotation`）**：索引 `fileName` 收紧为合法 PNG 成品名（拒绝索引 / 文档 / 源图 / 隐藏临时名，重复成品名大小写不敏感去重）、`revision` 钳制到 `Int.max - 1` 饱和 +1；`updateDocument` 两阶段写盘（新成品 / 源图 / 文档 / 索引先写临时文件再逐个替换，任一步失败逆序回滚旧文件）；新增成品 PNG 容量预算（默认 2 GB，超预算从最旧淘汰并保护最新 / 本次条目，与源图预算独立）；`clear()` 先备份坏索引再清空并扫清顶层安全暂存文件；`reclaimOrphans` 把无引用旧成品 / 文档 / 源图移到 `orphans/`（坏索引跳过），启动自动执行；`Annotation` 解码 / 编码校验几何有限非负、线宽 1…512、步序号 1…999999、点数 ≤ 200000，构造处夹取线宽与不透明度
- **OCR 子进程与 helper 直启加固**：`VisionOCRRecognizer` helper 子进程 60 秒超时，超时 / 任务取消统一 `terminate`、0.5 秒宽限期后 SIGKILL，状态机锁保护覆盖启动前 / 运行中 / 读 stdout 阻塞期，continuation 只 resume 一次（复用「文字识别子进程被终止」文案，不新增词条）；`OCRHelper` 直启纵深防御（环境标记 + 父进程可执行文件与自身同 inode、请求文件位于当前用户 0700 私有目录且为 0600 单链接普通文件、输入须同目录、请求 ≤ 256 KB，`O_NOFOLLOW` + `fstat`）
- **Gitee 令牌不经 argv**：`scripts/release.sh` 把令牌写入 `umask 077` 创建的 0600 临时文件，`curl` 用 `--data-urlencode access_token@文件` / `-F access_token=<文件` 读取，`EXIT` trap 与失败路径清理（不落日志、不打印）；令牌文件权限过宽时警告并提示 `chmod 600`
- 测试：`OCRTests` 143 → 175、`ShelfStoreTests` 188 → 242、`DocumentModelTests` 231 → 253、`OutputFormatTests` 268 → 276、`OutputTests` 11 → 15、`CanvasBufferTests` 96 → 98、`LongCaptureStreamTests` 218 → 219、`AutoScrollPlanTests` 新增 50 项至 266；全量 68 组 / 8179 项；`docs/TESTING.md` 同步

### 安全（R2 评估 P0/P1 修复）
- **更新安全（TOCTOU / 验签 fail-closed / 输入上限）**：安装改为先复制到目标目录 staging 副本，暂存后与旧 App 移走后各验签一次（去掉 250ms sleep 空窗），回滚前先验备份；验签 fail-closed（`identifier + anchor apple generic + leaf[subject.OU] == Team` requirement、Team 策略、嵌套代码与全架构严格校验，拒绝非法字符注入、Release 下无 Team 不回退 ad-hoc）；元数据响应体积上限按 Content-Length 与累计字节拦截（`responseTooLarge`）；Gitee API / appcast 仅允许 https 且 host 限定 `gitee.com` 白名单（拒绝 user-info）；`unzip` 清单大小 / 条目数 / 解压总字节与文件数上限，超限整包拒绝
- **录屏并发与落盘安全**：`ScreenRecorder` stop 排空竞态修复（帧入队进锁、停止中到达的帧不再写入收尾文件、deinit 兜底停流取消）；`ScreenCaptureKitStream` 适配器加锁；start 状态机与回滚（启动中重复 start / stop / cancel 不发布 `recording=true`、不留幽灵录制，回滚停流 / 停麦克风 / 停摄像头 / 取消写入器）；保存面板取消 / 失败保留临时文件与预览窗（可重试或明确丢弃）；复制剪贴板校验 `clearContents` / `setData` 返回值，失败抛错不留半成品；`RecordingOutput.install` 失败路径提示真实保留路径
- **长截图完成顺序**：`LongCaptureController.complete` / `pinToScreen` 先编码 / 贴图成功再 `finish()`（编码或贴图失败保留画布与会话可重试，不丢未保存长图）
- **发布包签名**：`make-release.sh` 关闭基础 entitlements 注入（`CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO`）去掉 `get-task-allow`，工程 Release 开 `ENABLE_HARDENED_RUNTIME=YES`；打包前断言产物无 `get-task-allow` 且带 Hardened Runtime flag，不满足非 0 退出（仍 Apple Development 签名，未公证）
- **`tshot://` URL 来源确认**：URL 触发动作默认弹确认（拒绝默认 / Esc、允许一次、总是允许；仅「总是允许」持久化，拒绝不入队不执行）；快捷指令来源不变；纯逻辑 `AutomationURLPolicy`
- **隐私与健壮性**：`PrivacyInfo.xcprivacy` 补 `SystemBootTime` 访问声明；诊断信息路径脱敏（家目录 → `~/…`、其它路径 → `…`，不泄露用户名 / 目录名）；日志路径与错误详情改 `.private`；`PixelBuffer` / `ScreenSnapshot` 尺寸字节数乘法溢出检查；`CVPixelBufferLock` 返回值校验；`OCRHelper` 原始 RGBA 请求边界（尺寸 / 行步长 / 字节数上限与溢出拒绝）
- 测试：`UpdateTests` 319 → 394、`RecordingTests` 160 → 203、`OutputFormatTests` 249 → 268、`AutomationCommandTests` 96 → 177、`OCRTests` 127 → 143、`ScreenSnapshotTests` 53 → 60、`LaunchGuideDiagnosticsTests` 103 → 115、`StitchTests` 51 → 54、`BlockRegistrationTests` 57 → 50；全量 68 组 / 8040 项；`docs/TESTING.md` 同步

## [1.0.62] - 2026-12-26

### 修复（静态审计 P0）：录屏失败不再删唯一成品 / 更新验签加固 / 暂存索引抗损坏 / ScreenRecorder 数据竞争
- **录屏保存失败不删唯一成品**：`RecordingFlowController+Preview` 的 `saveDirectly` / `copyToClipboard` / `promptSave` 失败时不再 `removeItem(result.url)`（磁盘满 / bookmark 失效 / 外置卷拔出时那可能是唯一一份录像）；新增 `RecordingOutput.install`：目标不存在直接 move、已存在先 move 到同目录临时名再 `replaceItemAt` 原子替换（不再「先删目标再 move」，任何失败路径都不删源）
- **更新链路**：`TSHOTAppcastURL` / `TSHOTReleasesPageURL` 调试覆盖键只在 Debug 构建读取（Release 里连读都不读；Debug 下也只接受回环地址 `127.0.0.1` / `localhost` / `::1`）——它们曾让 `defaults write` 一下就能拉未验签 appcast；解压前 `unzip -Z1` 校验 zip 条目（拒绝 `/` 开头与 `..` 段）；解压后 `realpath` 校验 `.app` 没借符号链接逃出解压目录；安装前 `SecStaticCodeCheckValidity` 验签 + 与当前 App 的 Team ID 比对（当前 App 无 Team ID 时退化为「签名有效即可」），通过后才 `stripQuarantine`（`removexattr` 带 `XATTR_NOFOLLOW`）；`CancelableProcess` 增加标准输出收集（后台读管道到 EOF，`run()` 返回时输出完整）
- **暂存索引 `index.json` 当不可信输入**：逐条容错解码（坏条目跳过、`id`/`fileName` 必须是纯文件名否则丢弃、数值钳制、重复 id 去重保留先出现的）；`saveEntries` 覆写前把解不出的旧索引另存 `index.corrupt-<ts>.json`；写索引失败回滚刚写的 PNG 并返回 nil；`HistoryWindowController` 的 `Dictionary(uniqueKeysWithValues:)` 改 `uniquingKeysWith`（重复 id 不再 trap）
- **`ScreenRecorder` 数据竞争**：`stateLock` 保护 `writer` / `isRecording` / `isPaused` / `mixer` / `compositor` / 麦克风 / 摄像头等共享状态（`isRecording` / `isPaused` 等对外改为锁内读的只读属性）；回调路径在锁内一次性取本地强引用再入 `frameQueue`；`stop()` / `cancel()` 走「锁内置位并取走引用 → 停流/停外设 → `frameQueue.sync` 排空 → finish/cancel」
- 测试：`ShelfStoreTests` 146 → 180、`OutputFormatTests` 236 → 249；全量 68 组 / 7664 项；`docs/TESTING.md` 同步

### 修复（静态审计 P1/P2）：截图重入与保存 / 录屏守卫与动图上限 / 更新回滚与下载策略 / 画布内存安全 / 自动化互斥
- **W1 截图流程**：多窗口异步收尾（逐窗抓取 / 拼画布）加 `isFinalizing` 重入守卫（连按回车 / ⌘C / 贴图 / 保存 / OCR 只输出一次，结束 / 失败复位并纳入 `isBusy`）；保存面板写入失败改为恢复遮罩继续编辑（`SaveOutcome` 区分成功 / 取消 / 失败，跨屏逐张保存时取消即停、写失败只跳过当前张），不再关遮罩丢图；保存面板取消 / 写失败恢复遮罩时重装 Shift 监听并按当前修饰键对齐多窗口点选状态；跨屏拖动拉伸与建框松手统一夹回本屏（不再出现拖动期可越界、松手突然裁回的夹取不一致）
- **W2 录屏与系统监听**：`startRecording` 补 `recordingFlow.isBusy` 守卫，`RecordingFlowController.start` / 直达入口统一用 `isBusy`（含收尾中 / 权限等待 / 录后预览 / 红框），新预览替换旧预览前先收掉旧预览并删旧临时录像；HEICS 动图增加内存暂存上限（默认 3000 帧 / 256 MiB，可注入），超限停止收帧、清空暂存、`finish` 抛 `writerFailed` 且不留半成品；按键显示录制前预检输入监控授权（`CGPreflightListenEventAccess`，未授权只提示一次并继续只记 tShot 内按键），安全输入模式下不记录按键；`MaskEscapeMonitor` 不再在失活时注册全局裸 Esc 热键（避免吞掉系统权限弹窗 / 其它 App 的 Esc），只保留本地键盘事件与兼容接口
- **W3 更新安装链**：安装 / 重启新版本失败自动回滚旧版本；回滚失败必须保留备份并在错误 / 弹窗 / 日志里给出备份路径（`rollbackFailed`）；旧版备份带「待确认」标记与目标版本，新版确认启动前不被 60 秒清理，新版本启动后按版本自动确认（适配 App Translocation 延迟重启）；`cleanupStaleBackups` 顺带清目标目录（如 `/Applications`）崩溃残留的 `.tShot-update-staging-*`；延迟重启的 `/bin/sh` 改用位置参数传路径（不拼进命令串）；进入安装阶段后忽略取消（安装前取消清理解压目录并配对停止 security-scoped 访问）；下载生产路径只允许 https（Debug 覆盖才允许回环 http）并加 300 MiB 体积上限（Content-Length / 累计字节 / 落盘兜底，超限中止并删临时文件）；重启确认改为 bundle id + 可执行路径匹配；授权目录比对统一用 `isSameDirectory`（符号链接等价）
- **W4 画布 / 内存安全**：`CanvasBuffer` 底层存储抽为 `CanvasStorage`（ARC 持有），`makeCGImage` 导出快照后写时复制（`ensureUniqueStorage`），后续 append / `prepareUpward` memmove / 内存后端 realloc 不改写已导出 `CGImage`；`appendUp` 校验 `topBand <= height` 与 `startRow + topBand + newLines <= maxRows`，`ensureWritable` 防行数 / 字节乘法溢出并先写时复制再扩容，`replaceTransposed` 先确保可写再重置 `startRow`；`PixelBuffer.makeCGImage` 把指针获取收进数组借用闭包；`BlockRegistration` 热循环指针收进 `withUnsafeBufferPointer` 嵌套闭包不再逃逸；`ScreenRegionStreamCapturer.armWatchdog` 锁内复查 `stopped` 并在锁内激活定时器（修复停不掉的看门狗）；OCR 临时工作目录 0700 / 私有文件 0600（`O_EXCL` 不覆盖）；`AutoScrollTrace` 默认文件名带 pid 且 `O_EXCL` + 0600（自定义路径仍截断并收口 0600）
- **W5 自动化与工具样式**：`AutomationCommand.requiresIdleFlows` 所有动作都要求流程空闲（贴图 / 历史窗口在截图 / 录屏 / 取色忙时同样拒绝，避免共享屏幕期间弹窗泄露画面）；待发队列改为 `PendingAutomationQueue` 上限 8 条（超限丢最旧并记日志），保留命令原始来源（`.url` / `.shortcut`）与顺序并随补发传递；AppIntent 未就绪时返回 `.appNotReady` 不再假成功（命令仍入队等待补发）；`ToolStyleStore` 自定义解码逐条容错，单条工具记录类型 / 数值损坏只跳过该工具、未知 `lastTool` 回退默认工具矩形，其余样式 / 字体照常载入
- **W6 主线程与命名上下文**：剪贴板复制不再阻塞主线程（`ScreenshotOutput.copyToPasteboardAsync` 后台并行编码 PNG+TIFF、回主线程写剪贴板并返回 PNG 供暂存复用，7 处调用点迁移）；长截图导出 / 收尾不再主线程 `workQueue.sync`（`fetchCanvasImage` async + `finish` 走 `workQueue.async` + `streamSourceReady` 异步 + `isExporting` 防重复）；`uniqueFileName` 在 9999 个候选全部占用时返回 nil 明确失败，不再返回已存在名字导致覆盖；历史重编辑保存恢复 `{app}` / `{title}` / `{seq}` 命名上下文（`ShelfEntry.naming` 持久化 `FileNameContext`，旧条目缺字段 / 坏类型回退 `.empty`）
- 测试：`RecordingTests` 153 → 160、`UpdateTests` 319、`CanvasBufferTests` 96、`OCRTests` 123 → 127、`AutomationCommandTests` 84 → 96、`StylePersistenceTests` 546 → 557、`ScreenshotOutputTests` 8 → 11、`OutputPreferencesTests` 81 → 82、`FileNameTemplateTests` 63 → 68、`ShelfStoreTests` 180 → 188（`docs/TESTING.md` 同步条目并补录更新器 / 画布存储两组）；全量 68 组 / 7770 项

## [1.0.61] - 2026-12-26

### 修复：长截图自动滚动在真实流程里没反应（进长截图后前台还是 tShot、合成滚轮到不了底层 App）
- **根因 1 —— 焦点没真的还回去**：`restorePreviousApp()` 在 `NSApp.isActive` 时只调了 `NSApp.yieldActivation(to: previousApp)`。文档写明它只是「允许对方激活」，**不会**真的把前台切过去 → 进长截图后 tShot 仍是前台 App（实测菜单栏还是 tShot），自动滚动 `CGEvent.post(tap: .cghidEventTap)` 的合成滚轮被自己的全屏遮罩窗口吃掉、到不了 Safari；手动滚轮不受影响（所以手动长截图一直正常）。调试入口 `TSHOT_LONGCAPTURE_DEBUG_RECT` 里 tShot 从未激活（Safari 一直前台），所以自动滚动标定台一直测不出来
- **修法**：`yieldActivation(to:)` 之后紧接着 `previousApp.activate(from: NSRunningApplication.current, options: [])`（返回 false 退回 `activate(options:)`）；面板 `LongCapturePreviewView` 已有 `acceptsFirstMouse = true`，App 不在前台时第一下点击照样响应（实测 mouseDown 正常收到）
- **根因 2 —— 第一拍 tick 早于 `parkCursor`**：`parkCursor` 挂在主线程 `asyncAfter(0.08s)`，主线程忙时会延后，而第一拍 tick 在 `+0.15s` 就查 `cursorLeftSelection()` → 光标还在按钮上 → 误判「鼠标移出选区」立刻停机（实测真实点击流程第一拍 `stop(cursorLeftSelection)`）。修法：`AutoScrollTicker.Input.isCursorParked`（`parkCursor` 跑完才置 true），没停好先 `.wait(0.03s)`（不推进计划状态）
- 验证：按真实流程复现（⌥⌘A 热键 → 拖 980×678 选区 → 工具栏「长截图」→ 点面板「自动滚动」）：修前首拍 `stop(cursorLeftSelection)`、页面 scrollY 不动；修后前台自动回到 Safari、tick 正常发滚（scrollY 20481 → 23681+）
- 测试：`AutoScrollTickerTests` 补 4 项（26 → 30：`cursorParkRetryDelay` 0.03s、`isCursorParked == false` 先 wait 不判移出、「等」那拍不推进计划状态、停好后照常开滚）；文档同步 `docs/TESTING.md`（68 组 / 7617 项）、`docs/ARCHITECTURE.md`、本文件

## [1.0.60] - 2026-12-26

### 修复：发现新版本更新说明的鼠标滚动「一大跳一大跳」不丝滑（模态会话吞掉手势事件）
- 根因：`UpdateNotesPanelController` 用 `NSApp.runModal(for:)` 模态弹窗。妙控鼠标 / 触控板的**带 phase 的滚轮手势**（约 60–120Hz 的 `changed` + 惯性事件）在模态会话里大部分被延迟到手势结束才合并送达——`NSEvent` 本地监听每次手势只收到开头一个 `phase=began`、`delta=-1` 的小事件，clipView 的 `bounds` 只跳 1~2 下、每下几百点（60Hz 采样确认内容是一跳一跳，主线程心跳正常没卡）。换成普通窗口（去掉模态、用 continuation 非模态等待）后，同样的手势 60Hz 逐事件 1:1 平滑滚动（60Hz 采样到 30+ 次渐进位移）
- 修复：`UpdateNotesPanelController.run` 改成 `async`（`withCheckedContinuation` 非模态等待），`UpdateController.promptUpdate` 改 `async` 并 `await`；关闭窗口 / 五个按钮都走 `finish(with:)` 恢复 continuation 并关窗。滚动视图本身保持系统默认（不写死 scrollerStyle / 行步长）
- 验证：同一条带 phase + 惯性的合成手势流（16ms/帧）在旧模态面板上只触发 1 次 bounds 跳变（0→237），改成非模态后 60Hz 逐帧推进（0→1→2→5→10→18→…→233）；`scripts/test.sh --check-docs` 全过

### 加固：流式抓帧「停摆看门狗」+ 缓冲真被释放的回归测试
- `StreamWatchdog`（`Capabilities/LongCapture/StreamFrameBuffer.swift`，纯逻辑）：流式抓帧期间超过 `silenceTimeout`（2 秒）没有任何 sample 回调（含 idle 帧）就判「流停摆」。`ScreenRegionStreamCapturer` 在 `startCapture` 成功后挂 0.5 秒一跳的看门狗定时器、每个 sample 回调刷新时间戳；超时走 `notifyStop` → 控制器 `fallbackToPolling` 回退轮询抓帧（重建 filter / 停止时撤表）。即便再有系统侧原因把流憋停，长截图也不会卡死在首帧
- `LongCaptureStreamTests` 补 17 项（201 → 218）：`StreamWatchdog` 纯逻辑（起流 2 秒无回调判停摆、有回调重新计时、边界值与常量）；引用计数 payload 验**真的释放**——`TrackedPayload`（class，init/deinit 计数）接进 `StreamFramePipeline`：6 帧静止只留最新两帧时存活的 payload 恰好 2 个（旧帧的 `CVPixelBuffer` 真被放掉，不只是 `pendingCount` 变小）、选中帧拼完环里 0 个存活、`reset` 后全部释放
- 文档：`docs/TESTING.md`（68 组 / 7613 项）、`docs/ARCHITECTURE.md`、本文件

## [1.0.59] - 2026-12-26

### 修复：发现新版本更新说明面板恢复原生鼠标滚动
- `UpdateNotesPanelController` 去掉滚动视图上的硬覆盖：不再写死 `scrollerStyle = .overlay` 与 `autohidesScrollers = true`（改为跟随系统「显示滚动条」设置，鼠标用户也能看到、拖动原生滚动条）；不再放大 `verticalLineScroll`（正文行高 × 3 ≈ 57pt，是 NSScrollView 默认 10pt 的 5.7 倍，滚轮一格跳 2~3 行）与 `verticalPageScroll`；滚动步长 / 滚动条样式全部交回 NSScrollView 系统默认，不自建 scrollWheel 监听
- 验证：离线用合成滚轮 / 触控板像素增量（`CGEvent`）在假更新源面板上对比滚动位移与系统默认一致；`scripts/test.sh --check-docs` 全量通过

### 修复：长截图流式抓帧在静止画面下把 SCStream 憋停（方向出来了、图一直不拼）
- 根因：`StreamFrameRing` 里每帧都持有 SCStream 交来的 `CVPixelBuffer`，而 SCStream 的采样缓冲池只有几块；画面静止时所有帧位移都是 0、全被 `StreamFramePolicy.decide` 判为 `.skip`，一帧都不会被 `consume`，环里的像素缓冲只进不出 → 缓冲池被占满后 SCStream 直接停摆、再也不回调新帧（真机实测：开始长截图后只来了 4 帧 `complete` 就再无回调）。之后用户怎么滚、方向提示（滚轮监听 / 自动滚动锁向下）照常显示，画布却永远停在首帧
- `StreamFramePipeline.consumeNextReadyFrame` 在没有选中帧时立刻放掉旧帧：按 `StreamFramePolicy.maxPendingWithoutSelection = 2` 只留最新两帧（仍是相对上次已处理帧累计位移最大的候选帧，也给大跳时当中间补拼素材，补拼语义不变）
- 测试：`LongCaptureStreamTests` 补 15 项（静止画面连喂 6 帧位移 0 → 环里只留最新两帧、之后画面动了照常选中拼入；4 帧太密只留最新两帧后大跳仍补拼成功、画布逐像素一致），186 → 201；文档同步 `docs/TESTING.md`（68 组 / 7596 项）、`docs/ARCHITECTURE.md`

## [1.0.58] - 2026-12-25

### 新增：长截图选区内的滚轮方向提示（选区内滚一下立刻给方向，帧配准照旧兜底）
- `ScrollWheelDirectionMonitor`（`Capabilities/LongCapture/`）：用 `NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel])` 只听选区内的滚轮事件（`cgEvent.location` 与选区矩形按 CG 全局坐标比对）；滚轮属鼠标类事件，不需要辅助功能 / 输入监控授权（Apple 文档只要求按键类事件）；过滤掉自己进程投出的合成事件（自动滚动 `AutoScrollEventPoster` 的 `eventSourceUnixProcessID == getpid()`）；暂停 / 结束后不再收
- `ScrollEventDirectionResolver`（纯逻辑可单测）：按阈值累计增量并判主轴——`scrollingDeltaY < 0` → 向下、`> 0` → 向上，`scrollingDeltaX < 0` → 向右、`> 0` → 向左（系统已按「自然滚动」偏好自动翻转增量，不再乘 -1）；精细滚轮 / 触控板累计 4 点、普通滚轮 1 行才算数，反向抵消，同向不重复上报，`reset` 清累计
- 提示只排候选、不锁方向：`LongCaptureSession.directionHint` + `hintDirection(_:)`，`add` 里把提示方向排到候选最前（其它候选照旧都试一遍，提示不准也能锁对；已锁定方向后忽略提示）；预览面板在方向锁定前先显示提示方向，不再干等「滚动方向：检测中…」；`StreamFramePipeline.isHorizontal` 与 `stitchOnWorkQueue` 的位移估计在锁定前也按提示选行 / 列指纹，横向提示也能立刻按列指纹挑帧
- 兜底不变：拖滚动条、键盘翻页、点锚点跳转没有滚轮事件，照旧由帧配准识别方向并锁定；滚轮监听收不到事件 / 被系统拦下也不影响原流程
- 测试：`LongCaptureSessionTests` 补 26 项（方向提示不锁方向 / 提示与内容不符时帧配准照常锁对 / 锁定后提示忽略 / 横向提示锁向右；`ScrollEventDirectionResolver` 阈值、主轴、反向抵消、去重、`reset`、脏值忽略）；文档同步

## [1.0.57] - 2026-12-25

### 修复：长截图自动滚动一开就误停「连续 12 拍没新内容」+ 自动滚动直接锁定向下方向
- **无进度判停改为按时间算（`noProgressStopAfter` 默认 3 秒）**：原先按「连续 12 拍画布高度不变」判滚到底，可一轮里每拍只隔 70ms、轮间停顿 0.5s，12 拍只跨约 1.63 秒；而开滚后第一段内容要经过「页面动 → 流帧攒够位移被挑中 → 配准 → 画布快照同步到下一拍」才拼进画布（几百毫秒起），于是刚点自动滚动还没来得及拼出第一帧就被判成「已滚到底」直接停。现在由计划自己按排期的间隔累计「画布多久没长高」，到 3 秒才停（`AutoScrollStopReason.noProgress(Int)` 的关联值改为秒数，警告文案同步「连续 N 秒没有新内容」，9 份译文表补对应译文：每语言 585 条）
- **自动滚动开始时直接锁定向下方向**：`LongCaptureSession.lockDirectionDown()`（已有方向则不动）；控制器在 `startAutoScroll` 里经 `workQueue` 调一次。滚轮是我们只往下发的、方向本来就已知，不再走「四向候选逐个配准」——省掉多余的配准尝试，也不会被重复内容误锁成向上 / 横向
- 测试：`AutoScrollPlanTests` 补按秒窗口 / 旧 12 拍只走约 1.63 秒的回归断言（242 → 250 项）；`AutoScrollTickerTests` 补按秒判停与原因带秒数（24 → 26 项）；`LongCaptureSessionTests` 补 `lockDirectionDown`（首帧前/后锁定、已锁别的方向不改，72 → 85 项）；`L10nTooltipTests` 译文条数 585；文档同步 `docs/TESTING.md`（68 组 / 7555 项）、`docs/FEATURES.md`、`docs/USAGE.md`

## [1.0.56] - 2026-12-25

### 体验：录屏预览 / 录制中工具条 / 控制条的可读性与操作逻辑
- **「自动播放」和「进度条定位」彻底分开**：预览窗底部新增 `自动播放` 勾选框（存进 `RecordingPreviewPreferencesStore` 版本化快照，默认关）：勾上 → 打开预览自动开始播（勾的当下也立刻开始播）；取消 → 停在第一帧（若正在播则停下）；**点进度条只是把播放头跳到该位置，不改播放状态**——正在播就从新位置接着播，暂停着就停在那一帧
- **播放中不编辑**：新增显眼的「▶ 播放 / ⏸ 暂停」按钮（空格同效）+ 当前时间 / 总时长（`00:03.0 / 00:12.3`）；播放中「在此处分割 / 剪掉此段」置灰（只随播放 / 暂停切换，不再跟着播放头逐帧闪），暂停后按播放头位置可用；裁剪条上播放头所在的那一段加白描边，「此段」一眼可见
- **按钮和文字都放大**：预览窗主操作、裁剪按钮、区间文案从 11pt 小号统一改成系统默认 13pt / 12pt 常规按钮，窗口 480×448 → 520×490；裁剪条时间气泡 9.5pt → 11pt，摘要改右对齐、区间文案改用主文字色
- **一句人话说明操作**（新增两行说明）：拖动两端把手选片段 → 点进度条定位（不改播放状态）→ 暂停后用「在此处分割」/「剪掉此段」；「分割」更名「在此处分割」；裁剪条、把手、时间气泡保持原几何，单测不受影响
- **录制中实时标注工具条**：加高到 376×64，按钮 24 → 28 高、字号 11 → 12；高亮当前模式（「操作」也算当前模式，不再无指示）；底部加一行随模式变化的操作说明（「选一个工具后在录屏区拖拽画标注」/「正在标注：…Esc 或点「操作」恢复鼠标」），每个按钮带悬停说明
- **选区录制控制条**：胶囊文字 11 → 12（「开始录制」13），关着的开关不再用近透明禁用色（改次要白，仍是可点按钮）；每个按钮 / 开关加悬停 tooltip 说明用途（帧率、清晰度、倒计时、声音、麦克风、光标、标注、按键、镜头）

### 修复 / 重构：长截图流式抓帧的评审问题（死代码 / 启动竞态 / 统计口径 / 横向提示 / 位移重复计算）+ 抽出 `StreamFramePipeline`
- **删掉选帧决策里的死分支**：`StreamFramePolicy.decide` 的 `fraction >= maximumShiftFraction` 与下面的 `>= minimumShiftFraction` 判断完全等价，`maximumShiftFraction` 常量（3/4 帧高）没有任何实际作用 → 删掉常量与分支，决策简化为「位移 > 0 且 ≥ 1/8 帧长才处理，否则跳过；估不出 / 帧长 ≤ 0 直接处理」；位移再大也只交给会话判失败 + 中间帧补拼，不再保留虚假的「上限保护」语义
- **修 `streamPixelSize` 启动竞态**：`ScreenRegionStreamCapturer.start` 新增 `onReady: (CGSize) -> Void`，在 `preparePlan` 完成之后、`startCapture` **之前**把选区像素尺寸交给上层（首帧边框自检重建 filter 时同样会再交一次），控制器在回调里同步写进 `workQueue`。此前要等 `start(...)` 返回后才写，而帧可能在 `startCapture` 返回后立刻入环、消费任务先于那次写入执行 → `sourceRect` 没生效（拿回整屏）时的兜底裁剪因为尺寸还是 nil 而失效，整屏帧被当首帧拼进画布
- **修回退轮询后的诊断口径**：`LongCaptureStats` 新增 `polled`（轮询收帧数），`received` / `selected` / `skipped` 只表示流式收帧 / 选中 / 被跳过的帧，`skipped = max(0, received - selected)` 不再把每一帧轮询帧都算成「跳过」；`summary` 只在 `polled > 0` 时追加「轮询收帧 N」；收帧数直接取环的累计入环数（单调递增、`removeAll` 不归零），去掉 `stats.received = max(stats.received, enqueued)` 这种回读兜底
- **修横向滚动的位移提示**：`FrameChangeProbe` 新增按滚动轴选指纹的 `estimateShift(previous:current:horizontal:)`；`stitchOnWorkQueue` 的快速位移估计跟着会话锁定的方向走（垂直用行指纹、横向用列指纹，正 = 向下 / 向右），不再对横向会话固定用行指纹算出全是噪声的提示与位移比例；`AutoScrollTrace` 的 `hint` / `shiftFrac` 语义同步注明所在轴
- **流式路径不再重复算位移**：`stitchOnWorkQueue` 增加 `hintNewLines:` 入口，选帧时已经用指纹算好的带符号位移直接当配准提示传下去（流式选中的那一帧不再对 mmap 帧重算一遍指纹位移）；轮询路径、中间帧补拼与重试仍由 `stitchOnWorkQueue` 自己按轴向估（补拼后画布尾部换了帧，选帧时的基准已经不对）
- **抽出 `StreamFramePipeline`**（新文件 `tShot/Capabilities/LongCapture/StreamFramePipeline.swift`，纯逻辑不依赖 AppKit，payload 泛型）：持有 PTS 环、指纹缓存（按入环序号 + 轴向）、上次已处理帧的 PTS 与指纹、流式诊断计数，实现「入环 → 按位移选帧 → 喂帧 → 拼不上时按时间序补拼中间帧 → 重试原帧 → `dropUpTo`」的完整 drain 决策循环，依赖（取指纹 / 取帧长 / 喂会话 / 当前是否横向 / 是否该停手）全部闭包注入；环内部加锁、其余成员只在 `workQueue` 上读写（注释写明）。`LongCaptureController` 只留收帧转交、把像素画进 mmap 帧缓冲、主线程刷预览、回退轮询的生命周期（1343 → 1302 行；环的锁 `ringLock`、指纹缓存与选帧 / 补拼代码随之搬进管线）
- **统一状态重置**：`promptSave` / `resumeAfterSavePanel` / `finish` 三处手工清同一批帧状态 → 收敛成 `resetFrameState(clearingPreview:)`（暂停 / 结束顺带放掉预览缩略图，恢复保留它，否则恢复后第一帧拼不上会把预览面板清成「等待画面…」）；`discardStreamFrames`（回退轮询用，只清流式状态）保留并转调 `pipeline.reset()`
- 测试：`LongCaptureStreamTests` 不再在测试里照抄一遍 drain 循环，改成驱动**真实的** `StreamFramePipeline`（`StreamHarness` 接到真实 `LongCaptureSession`）：太密的帧跳过 → 大跳失败 → 中间帧补拼 → 重试成功、画布逐像素一致，喂帧顺序与提示复用可直接断言；补横向滚动端到端（锁 `.right` 后按列指纹选帧 / 换轴向当无基准 / 大跳补拼接上）与「流式 3 帧 + 轮询 5 帧 → 跳过仍只算流式 2 帧」的统计用例；`maximumShiftFraction` 相关断言改成「3/4 帧高与整帧照样处理」；135 → 186 项断言
- 文档同步：`docs/TESTING.md`（测试组描述与计数）、`docs/ARCHITECTURE.md`（文件与职责）、本文件

## [1.0.55] - 2026-12-25

### 修复：长截图自动滚动反馈滞后 / 单帧拼不上时卡死与闭环换算失真
- 闭环调速：同一失败数下试探滚动只发一次；按实测「画布高度增量 ÷ 已发滚轮行数」平滑缩放步长，底部截断 / 反馈滞后时不再失真；单帧没拼上且无在途滚动时不再误判「到底」而中途停滚
- 新增 `AutoScrollTicker` 把每拍接线（发滚轮 / 读反馈 / 判停）抽成可测层，`LongCaptureController` 改走该层；新增虚拟时钟闭环仿真 `AutoScrollLoopTests`（随机世界 + 参数扫掠）与 `AutoScrollTickerTests`，`AutoScrollPlanTests` 对齐闭环调速语义
- 测试：全量 `scripts/test.sh --check-docs` 通过

### 开发：本地 CI 脚本（与线上 CI 同口径）
- 新增 `scripts/ci-local.sh`：依次跑 `scripts/test.sh`（typecheck + 断言）与 `xcodebuild test`（验证 Xcode 工程 / `tShotTests` target 配置），零第三方依赖、不联网、`CODE_SIGNING_ALLOWED=NO`
- 自动定位 Xcode：优先 `DEVELOPER_DIR`，其次 `xcode-select -p`，兜底 `/Applications/Xcode.app`（系统仅装 Command Line Tools 时也能跑）
- `.githooks/pre-push` 改为执行 `scripts/ci-local.sh`；同步 `AGENTS.md`、`docs/TESTING.md`、`docs/DEVELOPMENT.md`

### 修复：摄像头画中画补 App Sandbox 摄像头 entitlement
- `tShot.entitlements` 增加 `com.apple.security.device.camera`（沙盒访问摄像头必需；配合 `Config/Info.plist` 的 `NSCameraUsageDescription` 与 11 份 `InfoPlist.strings`）
- 权限口径同步：`SECURITY.md` 补摄像头（录制画中画）与输入监控（按键显示 / 点击光圈等全局监听，未授权降级）；`docs/SANDBOX.md` 补 entitlement 与真机验证项（摄像头授权 / 拒绝降级、按键显示未授权只记 tShot 内按键）；`docs/USAGE.md` 新增「权限速查」表

### 开发：发版前事实源健康检查 + CI 小修
- README / README.en 功能摘要同步本轮：标注多选 / 图层 / 橡皮擦 / 线型 / 不透明度 / 文本装饰、历史重编辑、四向长截图与自动滚动、录屏增强 / HEVC / HEIC / 多段裁剪 / 全屏窗口直达、快捷指令与权限说明；选区快捷键补 `E` 橡皮擦与 `⌘]` / `⌘[` 图层
- `docs/FEATURES.md` 去掉重复的长截图已知限制条目，修正「长截图不支持标注」为模式内不支持、完成 / 保存入库后可在历史窗口补标注，控制条就绪宽度更新为 752；`docs/RELEASE_NOTES.md` 补本轮用户可见发版说明
- CI：`actions/checkout` v4 → v5（消 Node.js 20 弃用警告）；本地已验证 `xcodebuild -project tShot.xcodeproj -scheme tShot -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build` 通过

### 变更：长截图抓帧改用 SCStream 连续抓帧（PTS 环缓冲 + 中间帧补拼 + 自动回退）
- **流式抓帧（默认）**：长截图会话期间用一条 `SCStream` 连续抓选区（`sourceRect` 只抓选区 / 32BGRA / `captureResolution = .best` / 不拍光标 / `minimumFrameInterval` 1/60 / `queueDepth` 3），只取 `SCFrameStatus == .complete` 的帧并带上 `CMSampleBuffer` PTS；filter / 配置与轮询抓帧共用 `ScreenRegionCapturer.preparePlan`（同一套自家窗口排除：显式浮窗 windowNumber ∪ CGWindowList PID ∪ bundleID，贴图窗照常入画；等自家窗口被 SCK 列出；同样做首帧边框蓝线自检）
- **帧不逐帧全量拷贝**：流回调只把 `(PTS, CVPixelBuffer)` 塞进有界 PTS 环（`StreamFrameRing`，容量 8，满了挤掉最旧，避免滞留过多像素缓冲）；`workQueue` 上按需挑帧——用行指纹 / 列指纹估带符号位移（垂直滚动用行指纹、横向滚动用列指纹；直接在锁住的像素区抽样，不拷像素；正 = 向下/向右、负 = 向上/向左，按幅度挑帧），位移攒到约 1/8 帧高（目标仍是 1/4 帧高）才把那一帧画进两块轮换复用的 mmap 帧缓冲喂 `LongCaptureSession`，去重（逐字节相同 / `DHash` 近似静止）与配准判定与轮询路径完全共用
- **中间帧补拼**：某帧 `add` 返回 `.failed`（重叠不足 / 置信不足）且环里还有「上次已处理帧之后、当前帧之前」的未处理中间帧时，按时间顺序把这些中间帧逐帧喂给 `LongCaptureSession`（每帧都走正常配准 / 校验，不猜位移、不做链式位置推断），中间帧真的补上内容后再重试原来那帧；`ambiguous`（重复内容）/ `sizeMismatch` 不补拼。失败提示语义不变（仍是「滚慢一点」/「对齐存在风险」，未拼上的部分不入图）
- **自动回退 + 生命周期**：起流失败（权限 / 系统错误 / 首帧重建 filter 后仍失败）或中途 `didStopWithError` → 自动回退到原 `ScreenRegionCapturer` 轮询抓帧，画布与会话状态不丢；结束 / 取消立刻停流；暂停（保存面板）期间帧直接丢弃，恢复前清掉环里陈旧帧与「上一帧 / 已处理 PTS」状态，暂停期旧帧不会被拼进去；配准仍在 `workQueue`，主线程只刷预览
- **诊断**：每会话只在结束用现有 Logger 打一条汇总（收帧 / 跳过 / 处理 / 拼入 / 失败分类计数 / 中间帧补回 / 回退次数），不再逐帧打「这一帧没拼上」日志
- **隐藏调试开关**：`Domain/LongCaptureStreamFeature`（`tShot.longCapture.streamCapture` / `TSHOT_LONG_CAPTURE_STREAM`，优先级环境变量 > defaults > 默认 true），置 false 强制走原轮询路径做 A/B 对比；不新增用户可见设置项
- 测试：新增测试组 `LongCaptureStreamTests`（开关解析、PTS 环有界与中间帧挑选、选帧与补拼决策、会话诊断汇总、行 / 列指纹版位移估计（带符号、带行填充像素区），以及端到端模拟：太密的帧跳过 → 大跳失败 → 中间帧补拼 → 重试成功、画布逐像素一致无重复无错位，暂停后丢帧不拼旧画面）；文档同步 `docs/FEATURES.md` / `docs/ARCHITECTURE.md` / `docs/TESTING.md`

### 新增：录屏增强（实时标注 / 按键显示 / 摄像头画中画 / 麦克风设备选择 / 音量表）
- **实时标注**：控制条新增 `✓ 标注`（默认关）；开启后录制中出现小工具条（操作 / 箭头 / 方框 / 椭圆 / 画笔 / 撤销 / 清空），选绘图工具后可在录屏区拖拽画标注，`操作` 恢复点击穿透；标注通过 `AnnotationPainter` 烧进视频帧（录制期间可多笔累积 / 逐笔撤销）
- **键盘按键显示**：控制条新增 `✓ 按键`（默认关）；录制中用全局 + 本地 NSEvent 监听 keyDown，拼成 `⌘ C` / `⇧⌘ A` / `Space` / `←` 等键名，底部居中显示按键胶囊（停留 2.4 秒、最后 0.45 秒淡出、最多同时 4 个）；无输入监控权限时静默降级为只记 tShot 内按键
- **摄像头画中画**：控制条新增 `✓ 镜头`（默认关）；AVCaptureSession 采集默认摄像头，右下角圆角画中画（宽 24%、保持画面宽高比、竖构图限高 40%、浅色描边），首次开启请求摄像头权限，拒绝 / 失败降级为不叠画中画继续录；`Config/Info.plist` 与 11 份 `InfoPlist.strings` 补 `NSCameraUsageDescription`
- **麦克风输入设备选择**：设置 →「录屏」页新增「音频输入」分区，下拉列出当前可用麦克风（含「系统默认」）；选中的设备 ID 存进 `RecordingOptionsStore`（版本化快照新增可选字段，老快照回退默认），设备断开时自动回退系统默认；`AVCaptureMicrophoneCapture` 按设备 ID 启动
- **输入音量表**：录制中开了系统声音或麦克风（且格式支持音频）时，录屏区旁出现 12 段电平小浮窗（前 8 段绿、后 4 段警示色；-50dB 起算，上升快回落慢，点击穿透）；峰值由 `ScreenRecorder.onAudioLevel` 给出
- 架构：新增 `RecordingOverlayState`（线程安全叠加层状态）、`RecordingCompositor`（有叠加内容才复制帧并合成，32BGRA 像素缓冲 + CoreGraphics/CoreText，抓屏流固定 32BGRA）、`RecordingOverlayLayout` / `RecordingKeystroke` / `AudioLevelMeter`（纯逻辑），`CameraCapture`（摄像头采样）；`RecordingOptions` 新增 `microphoneDeviceID` / `liveAnnotation` / `displaysKeystrokes` / `showsCamera`；控制条就绪态加宽到 752（新增 3 个开关，键盘焦点顺序与 VoiceOver 同步）
- 测试：新增 `RecordingOverlayTests`（按键文字 / 淡出、叠加几何、音量表、状态柜、选项持久化与老快照回退、合成器像素级验证：标注方向 / 画中画 / 按键胶囊）；`AccessibilityItemsTests` / `AccessibilityAuditTests` 同步控制条新控件

## [1.0.54] - 2026-12-25

### 新增：箭头 / 直线样式（实线·虚线·点线 + 单向 / 双向箭头）
- `Annotation` 增加 `lineStyle`（`LineDashStyle`: 实线 / 虚线 / 点线；`ArrowHeadStyle`: 单向 / 双向）；`AnnotationPainter` 按线型设置虚线模式（点线用短实段 + 圆头），箭头头部始终实线，双向在尾端展开反向箭头翼；`AnnotationGeometry.arrowHeads` 统一计算两端头部，叠加层包围盒 / 无障碍 frame 同步覆盖尾端箭头
- 属性区：箭头 / 直线显示**线型**按钮（显示当前文字、点击弹菜单切换），箭头另显示**箭头方向**按钮（显示单向 / 双向、点击切换）；选中标注时作用于所有选中箭头 / 直线并可撤销，否则改当前工具默认；按工具记忆并持久化到 `ToolStyleStore`（老快照 / 未知值回退实线 + 单向）
- 测试：`AnnotationPainterTests` 补实线 / 虚线 / 点线间隙与双向箭头尾部箭头翼像素断言；`AnnotationToolsTests` 补 `arrowHeads` / 短划模式；`DocumentModelTests` / `StylePersistenceTests` / `ToolbarLayoutTests` / `AccessibilityItemsTests` / `L10nTooltipTests` 同步补断言（合并 main 后 63 组 / 6839 项）；9 份译文表补 9 条新文案（每语言 563 条）

### 新增：标注不透明度与文本装饰（背景 / 边框 / 阴影）
- **不透明度**：属性区新增不透明度按钮（显示百分比，点击弹菜单选 100% / 75% / 50% / 25%）；选中标注时同步改所有选中（多选联动，可撤销），否则改当前工具默认；打码 / 橡皮擦不显示该按钮，打码绘制固定不透明（避免淡开露出被遮挡内容）；`Annotation` 增加 `opacity`（0.2–1），`AnnotationPainter` 统一用 `context.setAlpha` 生效；按工具记忆并持久化到 `ToolStyleStore`（老快照缺字段回退 1，越界夹取）
- **文本背景 / 边框 / 阴影**：文本属性区新增三个独立开关（开启反色高亮）：背景用当前颜色铺圆角底并自动切换反差字色；边框画圆角描边；阴影给底色块或文字加柔和投影；`TextBoxRenderer` 统一渲染（预览与导出共用），原位编辑近似预览；`Annotation` 增加 `textDecoration`，按文本工具记忆并持久化（老快照缺失回退全关）
- 测试：`AnnotationPainterTests` 补透明度混合 / 打码不透明 / 文本背景·边框·阴影像素断言；`DocumentModelTests` / `StylePersistenceTests` / `TextEditingStateTests` / `ToolbarLayoutTests` / `AccessibilityItemsTests` / `AnnotationToolsTests` / `L10nTooltipTests` 同步补断言（合并 main 后 63 组 / 6196 项）；9 份译文表补 8 条新文案（合并 main 后每语言 554 条）

### 新增：标注系统增强（多选 / 图层顺序 / 画笔橡皮擦）
- **多选与批量操作**：**⌘ 点 / ⇧ 点**已有标注切换加入 / 移出选中集合（`AnnotationSession.selectedAnnotationIDs`）；多选时每个选中标注画浅蓝细框，整组拖动（按形状并集夹在选区内、保持相对位置）、方向键整组微调、Delete / Backspace 批量删除、⌘D 批量复制（各偏移 12pt 并选中副本）；属性区颜色 / 大小 / 字体 / 打码类型同时作用于全部选中标注（大小按各自工具类型的滑块范围夹取）
- **图层顺序调整**：新增 `SelectionShortcuts` 命令「上移一层」**⌘]** / 「下移一层」**⌘[**（可在设置 → 标注页改键）；`AnnotationDocument.reordered` 按选中集合逐层越过相邻未选中标注（连续多选作为整体、相对顺序不变），没选中标注时轻提示「先选中标注」；操作进撤销/重做历史
- **画笔橡皮擦工具**：新增第 10 个标注工具 `.eraser`（工具栏图标 + 默认快捷键 **E**，属性区只显示橡皮大小滑块 8–48 点、不显示颜色区，样式独立持久化）；沿拖动路径擦除画笔 / 高亮笔笔迹（`AnnotationGeometry.erasing`：剔除半径内点，擦断拆成多段并沿用颜色 / 线宽，整段擦空丢弃，方框/箭头/文本等不参与）；一次拖动从按下前快照重算、松手整体记一步撤销，支持点击擦除
- 本地化：新增橡皮擦 / 上移一层 / 下移一层 / 先选中标注 / 橡皮大小等 8 条文案，9 份译文表同步补齐（每语言 544 条）
- 测试：`AnnotationSessionTests` / `DocumentModelTests` / `AnnotationToolsTests` / `SelectionInteractionTests` / `SelectionDragStateTests` / `SelectionShortcutsTests` / `ToolbarLayoutTests` / `StylePersistenceTests` / `L10nTooltipTests` 同步补断言（合并 main 后 62 组 / 5685 项）

## [1.0.53] - 2026-12-25

### 新增：长截图支持向左 / 向右横向滚动（转置复用纵向管线 + 水平固定栏处理）
- `LongCaptureSession` 默认候选四向；水平方向在会话内把每帧裁掉原画面顶/底固定栏后转置成内部纵向帧（向右 = 内部 `.down`、向左 = 内部 `.up`），直接复用既有配准 / 追加 / 向上前插 / 反向忽略逻辑，锁定后保存内部条带高度与转置帧复用缓冲
- `CanvasBuffer.replaceTransposed` 把源帧裁边转置写入内部画布；原画面左/右侧栏在两帧转置指纹里表现为顶部/底部条带（左侧栏留最左一份、右侧栏从首帧裁掉且后续不追加）；`LongCaptureModels.ScrollDirection` 新增 `isHorizontal`
- 输出与预览换向：`LongCaptureSession.outputPixelWidth/Height`、`outputPixelBuffer()`、`makeOutputCGImage()`、`makePreviewCGImage()`（水平预览转置回原方向）；控制器快照尺寸 / 预览 / 完成·保存·贴图全部走会话输出；`ImageTranspose` 提供纯像素转置与 CGImage 换向
- 修复 `RegistrationScratch` 跨坐标系复用：新增 `cachedDirection` / `invalidate()`，并在 `fillIntegrals` / `fillTextureIntegrals` 每次清第 0 行/列，避免行列形状互换后积分图残留导致 ZNCC 误判 ambiguous
- UI / 文档：选区边框提示与预览空态改为四向提示；FEATURES / USAGE / ARCHITECTURE / README（中英）/ TESTING / CHANGELOG 同步；自动滚动仍只向下
- 测试：`LongCaptureSessionTests` 补向右 / 向左 / 水平反向忽略 / 水平左右侧栏 / 水平顶底固定栏；`CanvasBufferTests` 补 `replaceTransposed` / `makeTransposedCGImage` / `ImageTranspose` 往返与预览换向

### 新增：长截图支持向上滚动（吸顶栏留在最顶、新内容插在其下方）
- `LongCaptureSession` 允许候选 `.down` / `.up`（默认两者都试，带符号 hint 优先对应方向）；方向锁定后继续同向拼；向上时固定条带按锁定时高度维护画布顶部结构
- `CanvasBuffer` 支持活动首行偏移 `startRow`：`prepareUpward()` 把首帧挪到映射末尾预留头部空间（只搬一次），`appendUp(frame:newLines:topBand:trailingBand:crossShift:)` 把旧吸顶栏暂存后往前搬、新内容取帧顶部（吸顶栏下方）插到吸顶栏之后且不再移动正文，`view` / 导出 / 预览 / 相等比较全部按活动偏移读取；预览新增 `CanvasPreviewAnchor`（向上滚看顶部、向下滚看底部）
- `ScrollStitch` / `BlockRegistration` 支持 `.up` 镜像配准：向上取画布头部与帧底部前缘窄带、接缝 `newLines = nextBlockTop - baseBlockTop`、`RegistrationScratch` 区分 `noteAppended` / `notePrepended` 与 `cachedDirection`；`FrameChangeProbe` 的带符号位移提示接入控制器（负值 = 向上，速度按绝对值）
- 反向滚动：`LongCaptureSession.append` 在配准失败时用 `isAlreadyCaptured`（唯一行指纹投票找候选 + `ScrollStitch.regionsMatch` 全分辨率复核）判定帧内容是否已在画布中段，是则 `.ignored` 不重复拼、否则才计失败
- UI / 文档：选区边框提示与预览空态改为「支持向下 / 向上」；README / FEATURES / USAGE / ARCHITECTURE / TESTING 同步；横向滚动仍不支持
- 测试：`LongCaptureSessionTests` 补向上识别 / 续拼 / 反向忽略 / 带符号 hint 快路径；`LongCaptureCaptureTests` 补向上吸顶栏、底栏、双栏与反向滚回；`CanvasBufferTests` 补 `prepareUpward` / `appendUp` / 头部保持 / 顶部预览 / 内存后端向上前插

### 优化：长截图自动滚动默认显示 + 闭环步长 + 光标离开选区自动停止
- `AutoScrollFeature.isEnabled` 默认改为显示（`false` 仍可用 defaults / `TSHOT_AUTO_SCROLL=0` 隐藏），预览面板默认出现「自动滚动 / 停止滚动」按钮
- `AutoScrollPlan` 闭环步长：`Feedback` 增加 `canvasHeightPx` / `viewportHeightPx`；`AutoScrollPolicy.targetShiftFraction = 0.25`；用「画布高度增量 ÷ 已发滚轮行数」实测 lines→像素（1/2 平滑），按「选区帧高 × 目标比例 ÷ 每行像素」定步长；失败步长减半并退避，一轮后逐档恢复；未量到换算时保持原基准步长行为
- `LongCaptureController` 把画布高度 + 选区帧高同步进反馈；`AutoScrollEventPoster` 带选区矩形，`cursorLeftSelection()` 检测到用户鼠标移出选区即停滚；新增 `AutoScrollStopReason.cursorLeftSelection` 及中英文提示
- 测试：`AutoScrollPlanTests` 补闭环步长 / 实测换算 / 失败退避 / 最大步长夹取 / 默认开启 / 光标离开提示与选区矩形换算断言

### 修复：长截图补齐底部固定栏（底栏不再重复拼进长图 / 不再污染重叠区）
- `FixedBandDetector.trailingBand`：从尾侧检测逐帧不变的底部工具栏（与吸顶栏共用同一套判定：至少一条非纯色线、没在滚不算、超过半屏截半）；`StitchConfig` 新增 `trailingFixedBandLines` 与 `withFixedBands(leading:trailing:)`
- `ScrollStitch` / `BlockRegistration` 按「有效帧高 = 帧高 − 底栏高」配准（底栏不参与探针与整段比对）；`CanvasBuffer.appendDown(..., trailingBand:)` 从内容区底部追加新行、跳过帧尾底栏
- `LongCaptureSession` 同时检测顶部 / 底部条带（各自 miss 计数、连续 3 帧检测不到清零）；方向锁定前识别到底栏时裁掉首帧误收的底栏（`CanvasBuffer.dropTrailingRows`），后续追加都不含底栏
- 文档：`docs/FEATURES.md` 修正「底栏 / 侧栏」口径（当前支持顶部吸顶栏 + 底部固定栏，不含侧栏）
- 测试：`LongCaptureCaptureTests` 补底栏检测 / 配准 / 会话拼接断言，`CanvasBufferTests` 补带 trailingBand 追加与裁行断言

### 修复：长截图抓帧节拍把抓屏+配准开销叠加到间隔上（实际周期偏长）
- `CapturePacer.remainingDelay(target:workElapsed:)`：`CapturePacer` 给的是两次抓帧起点之间的目标周期，之前控制器在「抓屏 + 转像素 + 配准」之后又整段睡满目标间隔，真实周期 = 目标 + 开销（约 2 倍），快滚时更容易丢帧；现在睡眠只补 `max(0, 目标 - 本轮耗时)`，开销超过目标就立刻抓下一帧
- 测试：`LongCaptureCaptureTests` 补 `remainingDelay` 断言（扣开销 / 刚好用完 / 超支 / 负耗时）

### 优化：长截图帧间位移估计提速并带符号 + 快滚提示窗口自适应
- `FrameChangeProbe.estimateShift` 从「逐位移 × 整帧重叠扫描」O(行数²) 改为唯一行指纹投票 O(行数)（只对得票最高的少数候选用 overlap 比例复核；重复行过多时退回原逐位移兜底），并返回带符号位移（正数 = 向下滚，负数 = 向上滚）
- `BlockRegistration.focusRadius(forHint:frameLines:)`：帧间位移提示的搜索半径不再固定（旧 64 行），基准 96 行、按提示一半放大、最多半帧，避免快滚时提示超出窗口直接退化到完整搜索
- 测试：`LongCaptureCaptureTests` 补带符号位移与搜索半径断言

### 新增：录屏后期裁剪支持多段保留 / 剪掉中段 / 拼接
- 裁剪区间从「只留一段」扩为**多段保留**：`RecordingTrim` 改存 `segments: [RecordingTrimSegment]`（按时间升序、每段不短于 0.5 秒；相邻两段 = 切口还没拉开，拼满全程仍算未裁剪、不重复转码），`start` / `end` / `duration`（各段合计）等旧接口保持可用
- 多段编辑纯逻辑（`Domain/RecordingTrim.swift`）：`splitting(at:totalDuration:)` 在播放头处把所在保留段切成两段；`removingSegment(at:)` / `removingSegment(containing:totalDuration:)` 剪掉某段（其余段自动接起来，只剩一段时不可剪）；`dragging` / `nudging` 按 `(段下标, 起点/终点)` 把手调整、不越过相邻段并保持每段最短时长；`clamped` 多段夹取（越界夹回、重叠合并、太短补足）
- 预览窗裁剪条升级为多段：每段高亮显示、各有起止把手；新增「分割」按钮（在播放头处切开）与「剪掉此段」按钮（剪掉播放头所在的保留段）；刚分割开时贴合在接缝上的把手按拖动方向自动选择收左段终点 / 右段起点；`Tab` / `Shift+Tab` 在全部把手间依次切换，`←/→` 微调，`↑/↓` 上/下一个把手；VoiceOver 每段起止各暴露一个滑块（`recording.trim.<段>.<start|end>`，单段沿用旧 id / 标签）
- 预览播放按保留段跳过剪掉的空隙（MP4 周期观察者与 GIF 逐帧播放器共用 `playbackJump`：落到空隙 / 段尾跳到下一段开头，最后一段播完回到第一段循环）；点裁剪条跳转改走 `nearestKeptTime`（空隙里贴到最近一段）；GIF 预览也更新播放头时间并支持分割 / 剪掉此段
- 导出拼接（`Capabilities/Recording/RecordingTrimmer`）：MP4（H.264 / HEVC）把各保留段依次插入同一条视频轨 / 音轨后按对应编码器重编码导出（音轨按段截取并和视频对齐）；GIF / HEIC 动图按保留段顺序写出各段重叠帧（边界帧按重叠时长截断、输出延迟按容器精度量化不漂移），结果时长 = 各段时长之和
- 测试：`RecordingTrimTests` 补多段（时长合计 / 夹取合并 / 分割 / 删段 / 多段拖动与微调 / 播放跳转 / 最近保留位置 / 多段文案与帧数换算）；`RecordingTrimExportTests` 补真实 2 秒 GIF 多段导出（含边界帧切开）与 MP4 多段拼接导出（保留音轨）；`AccessibilityAuditTests` 补多段滑块 id / 标签 / 动作 / 几何

### 新增：全屏 / 窗口录屏直达
- 状态栏菜单新增「全屏录屏」「窗口录屏」，并新增两个独立全局热键槽位：全屏录屏默认 ⌥⇧⌘R、窗口录屏默认 ⌥⇧⌘W；不进选区遮罩，直接录鼠标所在屏整屏 / 鼠标下最前面的可见普通窗口（排除自家 App 窗口；窗口按所在屏上的可见交集录制，不随窗口移动）
- 直达入口沿用上次控制条保存的采集选项（帧率 / 清晰度 / 倒计时 / 光标 / 声音 / 麦克风），开倒计时会先显示红框并逐秒倒数、可点 ✕ 取消；停止确认 / 暂停 / 保存 / 预览与选区录屏共用同一链路
- 快捷键配置同步：`HotKeySlot` 增至 10 个槽位（含持久化 key 与默认值）、设置 → 快捷键新增两个录制框与恢复默认、冲突检测覆盖新槽位（⌥⌘R / ⌥⌘W 加 Shift 区分）、录制新快捷键时一并 suspend / 重新注册、状态栏菜单快捷键显示、首次引导（10 行热键 + 窗口高度按行数算）、诊断信息与 9 份译文表同步更新
- 权限引导：全屏 / 窗口录屏直达也接入「授权后自动继续」（`PermissionResumeAction.fullScreenRecording` / `.windowRecording`）
- 纯逻辑：`RecordingGeometry.fullScreenRegion` / `windowRegion`（窗口与所在屏可见交集 / 非法回退 nil）；`WindowCandidateProvider.topmostWindow` 新增 `includeOwnWindows`（窗口录屏排除自家窗口，窗口截图行为不变）
- 测试：`HotKeyConfigTests` / `HotKeyConflictTests` / `LaunchGuideDiagnosticsTests` / `L10nTooltipTests` 同步新槽位与译文计数；`RecordingTests` 补全屏 / 窗口录屏区域（完整 / 部分出屏 / 屏外 / 非法）

## [1.0.52] - 2026-12-25

### 新增：可编辑文档覆盖多窗口「独立截图」+ 源图容量预算 + 大图保护
- 多窗口「独立截图」：新增共用 `ComposedCanvasGeometry`（视图点 → 合成画布点，跨屏与多窗口共用）；`MultiWindowCompose.viewToCanvasTransform` / `canvasAnnotations` / `WindowMapping`：未标注网格平铺底图作源图，标注按「中心命中窗口（重叠取前）/ 无命中取包围盒交叠最大窗口 / 全不相交丢弃」归属后换算到平铺画布点坐标；`composeMultiWindowFinalImage` 独立分支携文档；确认 / ⌘C / 贴图 / 保存 / 通知编辑全链路生效
- 源图容量预算：`ShelfStore` 设置快照增可选 `sourceBudgetBytes`（默认 512 MB，选项 256 MB / 512 MB / 1 GB / 2 GB / 4 GB，与最多保存张数互不覆盖，旧快照缺字段默认）；`sourceStorageBytes` / `pruneSourcesIfNeeded` / `enforceSourceBudget`：超预算从最旧独立源图 / 合成底图开始清理（连 doc 一起删、成品保留降级只读），最新一张与刚挂载 / 更新条目始终保留；`attachDocument` / `updateDocument` 自动执行；设置 → 截图 →「截图暂存」加「源图容量上限」下拉，调整即清理
- 大图保护：`CaptureEditorPolicy`（源图面积 ≤ 6400 万像素且单边 ≤ 32768）；`ShelfStore.canEditDocument`（历史窗口 / 菜单用）；`DocumentEditFlowController.openEditor` 超限时提示「图片过大」只读；仍可复制 / 贴图 / OCR
- 通知「编辑」竞态：源图后台异步编码期间点击改为短轮询等待（约 1.5 s）再打开，仍失败才走缺文档提示
- 新增 3 条文案并补齐 9 份 `L10nCatalog*` 译文（每语言 556 条）
- 测试：`ShelfStoreTests` 补大图阈值 / 预算配置 / 优先级清理 / 大图只读（104 → 146 项）；`MultiWindowCaptureTests` 补独立截图文档映射（90 → 107 项）；合入 main 后全量 63 组 / 6041 项

### 新增：可编辑文档覆盖跨屏拼图与多窗口「按实际遮罩出图」
- 通用能力：`Annotation.mapped(by:)` 把 9 种标注几何按仿射变换映射到合成画布坐标（保留 id / 颜色 / 线宽 / 字号 / 格子大小 / 文本内容）；`CrossScreenCombine.viewToCanvasTransform` / `canvasAnnotations` 把某块屏的视图点坐标换算为拼接画布点坐标（按 placement + canvas 点尺寸，含 y 翻转；水平 / 垂直拼接均支持）
- 跨屏「拼成一张图」：`crossScreenResults` 额外拼一份未标注组合底图作源图，各屏标注换算到画布点坐标写入文档；`CrossScreenPiece` 增 `unannotatedImage`；重复上次选区的跨屏拼成一张也用成品本身作源图文档
- 多窗口「按实际遮罩出图」：`composeMultiWindowFinalImage` masked 分支携带未标注遮罩画布底图 + 平移后的标注文档（画布原点 = 视图选区左下）；多窗口确认 / ⌘C / 贴图 / 保存均把文档传给暂存并支持通知「编辑」；「独立截图」仍只读
- 测试：`DocumentModelTests` 补标注映射 / 跨屏画布变换（133 → 187 项）；全量 60 组 / 5418 项；文档同步（FEATURES / USAGE / ARCHITECTURE / TESTING / CHANGELOG）

### 新增：可编辑截图文档覆盖更多截图路径 + 确认通知直接「编辑」
- 重复上次选区：单屏（`startRepeatLastSelection`）确认时携带整屏源图 + 本屏视图选区 + 空标注 / 无变换文档；跨屏重复在「分别当两次截图」路径各自带文档（「拼成一张图」仍只读）
- 跨屏截图「分别当两次截图」：`crossScreenResults` 每张输出携带该屏整屏源图 / `canvasSize` / 该屏标注 / 该屏变换文档；确认 / ⌘C / 贴图 / 保存 / 跨屏保存各分支统一把文档传给暂存；`promptSaveCrossScreen` 逐张传文档
- 长截图：`LongCaptureController.addToShelf` 完成 / 保存写入暂存时挂无标注文档（源图引用长图成品，不额外占盘），历史里可补标注 / 重新裁剪
- 缩略通知：`ThumbnailNotificationPresenter.show(..., editEntryID:)`；带可编辑文档的本次截图右下角显示「编辑」按钮（`ThumbnailNotificationLayout.editButtonRect` / 细节文案让位），点击直接经 `DocumentEditFlowController.shared` 打开该条编辑器；点其余区域仍是原 Finder / 复制行为；`CaptureFlowController.addToShelf` 改为返回条目 id，`notify` 透传；编辑器输出的通知也带「编辑」
- 暂仍未连可编辑文档：跨屏拼成一张图、多窗口（独立 / 按实际遮罩）；旧条目仍只读
- 测试：`DocumentModelTests` 补整屏裁块草稿与全局 → 屏幕局部选区换算（128 → 133 项）；`ThumbnailNotificationTests` 补「编辑」按钮布局与细节让位（59 → 68 项）；全量 60 组 / 5364 项

### 新增：历史截图重新编辑 / 重新裁剪 / 直接 OCR（可编辑截图文档）
- 暂存新增「可编辑文档」`CaptureDocument`（`Domain/CaptureDocument.swift`，版本化 JSON `{id}.doc.json`）：未标注源图（`{id}.source.png`，全画布无标注无变换时直接引用成品 `{id}.png`）+ 选区裁剪框 + 矢量标注 + 整图旋转 / 翻转；成品 PNG 只是派生产物，历史编辑不会拿烧录过的成品当底图；`Annotation` / `OutputTransform` 补 Codable（颜色 sRGB 分量、`Annotation` 颜色相等改按 sRGB 分量比较）
- `ShelfStore`：`ShelfEntry.revision`（旧索引缺字段默认 1）；新增 `attachDocument` / `updateDocument` / `document(for:)` / `sourceImage(for:)` / `hasDocument(id:)`；删除 / 清空 / 超上限淘汰一并删除 doc + source；重编辑源图指回成品的条目先转存 `{id}.source.png` 再覆盖成品
- 截图确认写入文档：普通单屏截图（整屏冻结源图后台异步 PNG 编码，不阻塞确认 / 剪贴板）、全屏截图、窗口截图直达；跨屏 / 多窗口 / 重复上次选区 / 长截图暂不生成文档
- 历史窗口：底栏新增 **编辑 / 识别文字**（`E` / `O`、右键菜单同项），双击带文档条目进编辑器（无文档仍复制）；缩略图缓存改按 id + revision 失效；直接 OCR 复用 `OCRSelectionService` 结果浮窗（复制 / 翻译 / 条码链接照旧，关窗焦点还给历史窗）；`OCRSelectionService.restoreKeyWindow` 改为恢复打开前的 firstResponder
- 新增 `DocumentEditorWindowController`（普通可缩放窗口 + `NSScrollView` 缩放适配 + `SelectionView` 文档编辑模式）与 `DocumentEditFlowController`（读文档 / 源图 → 编辑 → 渲染更新暂存 → 复用确认动作输出）；`SelectionView` 文档模式关掉窗口候选高亮 / 吸附 / 多窗口点选 / 长截图（给提示），**改裁剪框移动 / 拉伸 / 重新框选都不清空标注**（标注锚画布坐标，导出按选区裁），有标注也允许数值改选区；工具栏 ✓ / ⌘C / 贴图 / 保存均原地更新同一条目并 revision +1
- 状态栏「最近截图」子菜单：有文档的条目新增「编辑…」
- 新增 15 条界面文案并补齐 9 份 `L10nCatalog*` 译文（每语言 551 条）
- 测试：`DocumentModelTests` 补标注 / 变换 / 文档 Codable、非法几何 / 版本 / 路径穿越拒绝、草稿干净判定（62 → 128 项）；`ShelfStoreTests` 补文档附着 / 源图读写 / 原地更新 / 删除与淘汰清理 / 损坏与缺源图降级 / 旧索引 revision 回退 / 文档渲染器（49 → 104 项）；全量 60 组 / 5350 项

### 优化：长截图抓帧与配准解耦（有界帧队列）
- 之前抓帧循环是串行「抓一帧 → 等 workQueue 配准拼接 → 回主线程刷预览 → 睡」，每帧几毫秒到几十毫秒的配准时间（转像素 / dHash / 位移估计 / 块级配准 / 拼接）全部串进采样间隔里，实际采样周期 = 抓帧 + 配准 + 间隔，稍重的页面就达不到 `CapturePacer` 定的节奏
- 现在抓帧循环只管按节奏抓选区画面（`ScreenRegionCapturer`），把帧 + 抓帧时刻投进**有界帧队列**（`Domain/BoundedFrameQueue`，容量 2），立刻睡到下一拍；`workQueue` 上按序取帧做配准/拼接，按每帧结果更新抓帧节奏（`CapturePacer` 间隔仍按「抓帧时刻之差」算位移速度，口径不变），再回主线程刷预览——抓帧与配准重叠进行，配准不再占用采样间隔
- 有界队列满（配准没追上）：抓帧循环等空位（3ms 轮询，期间照常响应暂停 / 结束 / 取消），**不丢帧也不覆盖旧帧**（相邻帧没重叠就拼不上了），同时把待配准帧的内存封顶在 2 帧
- 暂停（保存面板）/ 恢复 / 结束都会清空队列与上一帧抓帧时刻，不会把暂停前的旧帧拼进恢复后的画布；抓帧失败仍立即把节奏收紧，错误提示照旧
- 测试：`LongCaptureCaptureTests` 补有界帧队列 18 项断言（容量下限 / FIFO / 满队列投递返回 false 且不覆盖 / 取走后腾位 / removeAll / 空队列 dequeue 为 nil）

### 新增：权限引导「授权后自动继续」+ 设置页开关
- 屏幕录制权限未授权时仍是「首次系统弹窗 / 之后打开系统设置」；新增：用户点「打开系统设置」后记下这次被挡下的操作（截图 / 全屏 / 窗口 / 重复上次选区 / OCR / 录屏 / 全屏录屏 / 窗口录屏 / 取色），在系统设置勾选 tShot 授权生效、回到 tShot（或系统授权弹窗里直接允许）时**自动重新触发原操作**，不用再按一次快捷键；点「稍后」、改触发其它入口或 5 分钟超时即清掉等待，清掉后不会突然弹遮罩
- 设置 → 通用 新增「权限」分区：「授权后自动继续刚才的操作」开关（默认开，`PermissionResumePreferencesStore` 版本化快照，损坏 / 未知版本回退默认开）；关掉后恢复旧行为（只提示，不自动继续）
- 架构：新增 `Domain/PermissionResume`（`PermissionResumeAction` / 偏好存储 / `PermissionResumeState` 等待状态机，纯逻辑）+ `App/PermissionResumeCenter`（0.5s 轻量轮询 + App 重新激活监听，授权后异步回调 AppDelegate 现有入口）；截图 / 录屏 / 取色 / OCR 权限检查统一走 `ensureScreenRecordingPermission`（系统授权弹窗只弹一次的策略不变），`ScreenPermissionAlert` / 录屏权限弹窗返回用户是否点了「打开系统设置」
- 测试：新增 `PermissionResumeTests` 37 项（偏好默认值 / 版本化快照 / 损坏与未知版本回退 / 状态机 arm / 未授权保留 / 授权消费一次 / 取消 / 覆盖 / 超时边界）

### 新增：录屏格式增加 MP4 (HEVC) 与 HEIC 动图
- 视频格式从 MP4 / GIF 两选扩为四选：**MP4 (H.264)**（原 MP4，短名改为 `MP4 (H.264)`，兼容性最好）/ **MP4 (HEVC)**（快照键 `hevc`：AVAssetWriter 改用 `AVVideoCodecType.hevc`，容器仍是 `.mp4`，带 AAC 音轨；同画质通常比 H.264 更省空间，较老设备 / 软件可能放不了）/ **GIF** / **HEIC 动图**（快照键 `heics`，下拉短名 `HEIC`：ImageIO 写 HEIF 图像序列 `.heics`，实测同画面比 GIF 体积约小一半、色彩更好，无音轨，macOS / iOS 可直接预览）
- 写入器：`GIFVideoWriter` 泛化为 `AnimatedImageVideoWriter`（新增 `AnimatedImageContainer` 统一 GIF / HEICS 的 UTType、属性字典键、循环键与延迟量化单位：GIF 0.01 秒、HEICS 0.1 秒，延迟按累计单位取整避免漂移）；GIF 边录边写，HEICS 因 ImageIO 创建时必须给出精确帧数，录制期间把每帧压成 Still HEIC（体积小）暂存、收尾时一次性按精确帧数写成 `.heics`；HEIC 动图与 GIF 一样忽略音频帧、强制关闭系统声音 / 麦克风采集
- 采样率按格式归一化（`RecordingGeometry.normalizedSampleRate(_:format:)` 与 `sampleRateOptions(format:current:)`）：GIF 1–30 fps（默认 15），HEIC 动图 1–10 fps（默认 10，HEIF 每帧最短 0.1 秒）；设置页采样率下拉随当前格式换档位（HEICS 只有 5 / 10），`formatSummary` 同步按格式归一化
- 录后裁剪：MP4 按格式选导出预设（HEVC 源用 `AVAssetExportPresetHEVCHighestQuality`，不再被重编成 H.264）；动图裁剪泛化为 GIF / HEIC 动图共用一套（按容器精度量化延迟、循环次数沿用原动图）；录后预览的逐帧播放器同时识别 GIF 与 HEICS 两套属性字典
- 说明：WebP / AVIF 没有 macOS 系统原生编码器（ImageIO 仍不可写动图 WebP / 多帧 AVIF），App 保持零依赖、完全离线，不引入第三方编码库；GIF 体积大时可改用 HEIC 动图或直接出 MP4 (HEVC)（跨平台分享仍以 GIF / MP4 最稳）；另注：ImageIO 写 HEICS 时 LoopCount 固定读回 1（写不进 0）
- 测试：`OutputFormatTests` 补 HEVC / HEICS 格式属性（UTType / 扩展名 / 音轨 / 采样率说明）、HEICS 采样率归一化与档位、快照读写 `hevc` / `heics` 与 `formatSummary`；`RecordingTests` 补 HEICS 生命周期（采样率 999→10、不写音轨、不建麦克风）、HEVC 走录制帧率、HEIC 动图写入器真实编码（60 fps 源 10 fps 采样 10 帧 / 每帧 0.1s / 采样率 24→10 / 空录制回滚）；`RecordingTrimExportTests` 补 HEIC 动图裁剪（0.2–0.7 → 5 帧 0.5 秒）与 HEVC 裁剪（保留 `hvc1` 编码与音轨）

### 新增：下载更新进度面板与当前下载源提示
- 下载更新时显示进度面板：阶段（下载 / 校验 / 解压 / 安装）+ 进度条 + 已下载字节 / 百分比 + 取消；多源并发下载，候选失败自动剔除并切到其它源
- 面板左下显示「下载源：GitHub / Gitee」，切源时同步刷新；日志记录当前下载源、失败来源与校验通过来自哪个源；全部失败时提示已尝试的下载源
- 测试：`UpdateTests` 补下载源显示名、聚合器当前源、`onSourceChange` 与下载失败 / 校验失败切源断言；9 份译文表补 2 条（每语言 538 条）

### 新增：更新提醒「跳过此版本 / 不再提醒」
- 「发现新版本」面板底部新增次要操作行：**跳过此版本**（只跳过这一个版本，出了更高版本仍会提醒）、**不再提醒**（关闭自动检查与弹窗提示；手动「检查更新…」仍照常显示面板，已关闭时不再重复摆该按钮）
- 偏好存 `Domain/UpdatePreferencesStore` 版本化快照（`skippedVersion` / `autoRemindersDisabled`；缺失、损坏、未知版本、非法版本号一律回退默认，版本号按 SemVer 归一比较）；自动检查是否弹面板走纯逻辑 `UpdateReminderPolicy.shouldAutoPrompt`
- 设置 → 通用 → 更新 新增「自动检查并提醒更新」开关（「不再提醒」可在此重新打开），提示文案同步说明；回到设置窗口时开关跟随实际状态刷新
- 进度面板细节补齐：下载 / 校验 / 解压每个阶段都可取消（取消即终止下载连接与 `ditto` 子进程并清掉临时文件），进入安装后取消按钮置灰、阶段不再回退；校验 SHA-256 放后台线程
- 测试：`UpdateTests` 补偏好存取 / 容错 / 归一、跳过与不再提醒策略、单源 / 多源进度聚合与文案、阶段可取消矩阵、进度上报口节流 / 阶段推进 / 校验失败退回下载中

### 修复：长截图自动滚动到页面底部后空转
- 页面滚到底后画布高度不再增长，原先 `AutoScrollPlan` 只认「拼不上 / 到上限 / 对齐歧义」，会一直发滚轮事件空转；现在 `Feedback` 带上 `canvasHeight`，`AutoScrollPlan` 每拍比对——连续 `noProgressStopBeats`（默认 12 拍，约 1.6 秒）画布高度没有增长就自动停止（`AutoScrollStopReason.noProgress`，警告行提示「可能已滚到底」），中途画布长高则计数清零，拿不到画布尺寸（`nil`）不参与判断

## [1.0.51] - 2026-12-25

### 修复：Xcode 26.6 / 英文系统 CI 兼容
- `SystemTextTranslator` 的 continuation 统一为 `CheckedContinuation<[String: String], Error>`（与 VisionOCRRecognizer 相同写法）；Xcode 26.6 / Swift 6.3 的 `withCheckedThrowingContinuation` 要求 `any Error`，原先 `TranslationFailure` 导致 CI 类型检查失败（本地 Xcode 27.3 不复现），结束恢复改为 `switch` 分派 success / failure
- `RecordingAudioTests` 麦克风失败原因断言改用 `L10n.t("麦克风采集失败：没权限", "Microphone capture failed: 没权限")`，不再硬编码中文（CI 英文系统原先失败 1/280）

### 开发：开源协作基础设施与联网口径修正
- 联网 / 隐私口径统一：README、SECURITY、AGENTS、DEVELOPMENT 不再写「完全离线 / 无任何网络请求」，改为区分「不上传任何用户数据」（核心功能全部本机、无遥测/账号/SDK）、「App 主动联网只读公开信息」（检查更新读取 GitHub/Gitee `appcast.json`、仅在用户确认下载更新时下载 zip 并校验 SHA-256 + Ed25519 签名）与「系统按需下载资源」（OCR 翻译语言包由 macOS 系统弹窗下载，不是 tShot 上传服务）；README 新增「联网与隐私」表
- 新增 `.github/workflows/ci.yml`：push（任意分支）/ PR / 手动触发，macOS runner 跑 `swift --version` + `bash scripts/test.sh`，20 分钟超时、同 ref 自动取消旧任务
- README 门面：CI / License / Release / macOS 14+ badge、界面示意图（`docs/images/overview.svg`，约 10 KB 内联 SVG，非实机截图、纯虚构内容）、应用图标、GitHub + Gitee 下载入口（中英文 README 同步补 badge / 示意图 / 图标 / Gitee 链接与「联网与隐私」）；两张图片共约 23 KB
- 新增 GitHub issue 表单（Bug 报告 / 功能建议 / 安全私下报告链接）与 PR 模板；CONTRIBUTING 行为准则保留
- 文档同步：`docs/DEVELOPMENT.md` 上架待办里的「不联网」表述改为「联网说明」

### 新增：系统级自动化入口（快捷指令 App Intents + `tshot://` URL Scheme）
- URL Scheme：`Config/Info.plist` 注册 `tshot`（`CFBundleURLTypes`）；`tshot://<动作>` 支持 `capture` / `capture-fullscreen` / `capture-window` / `ocr` / `color-picker` / `pin-latest` / `history` / `repeat-last`。只接受单个动作，不带参数（带 query / fragment / 额外路径 / 未知动作会明确拒绝）；未启动时先缓存，`applicationDidFinishLaunching` 后补发
- 快捷指令：新增 8 个 App Intents（每个动作一个 `AppIntent`，`openAppWhenRun = true`）+ `AutomationShortcutsProvider` 中英短语；动作标题 / 描述由系统本地化资源（`en.lproj` / `zh-Hans.lproj` 的 `Localizable.strings`）提供
- 统一路由：`Domain/AutomationCommand`（动作表 + URL 解析 + `AutomationPolicy` 互斥策略）+ `App/AppDelegate+Automation`（复用现有 `startCapture` / `startOCR` / `startColorPicker` / `pinLatestScreenshot` / `openHistoryWindow` 等入口，不复制流程）；流程占用（截图 / 录制 / 取色）时除贴图与历史窗口外拒绝，URL 触发用顶部非阻塞轻提示（`UI/AutomationToastController`），快捷指令直接返回错误文案
- 范围：fire-and-forget 触发，不等待截图 / OCR 完成、不回传结果；不包含录屏控制（避免任意本地进程通过 URL 静默开录）
- 测试：新增 `AutomationCommandTests` 84 项（动作表 / URL 解析 / 互斥矩阵 / 中英错误文案）；`scripts/test.sh` 62 组 5541 项全过；同步 `docs/FEATURES.md` / `USAGE.md` / `ARCHITECTURE.md` / `TESTING.md`

### 新增：隐私打码补高斯模糊与纯色色块
- 打码工具（原马赛克）的「打码类型」菜单现可选 **马赛克 / 高斯模糊 / 纯色色块**：高斯模糊走 CoreImage（半径 4–40 点滑块，源图 clamp 扩展避免边缘透明），纯色色块用当前颜色实心填充（此时属性区显示颜色圆点 + 色盘、隐藏大小滑块）；三种打码统一预览与导出渲染，坐标手柄 / 拖动 / 复制 / 撤销 / 无障碍描述同步
- 打码样式存入 `ToolStyleStore` 版本化快照（老快照缺失或未知值回退马赛克），选中已有打码标注时显示/编辑它自己的类型
- 测试：`AnnotationPainterTests` 补纯色色块像素与高斯模糊平滑 / 边缘断言（预览与导出一致覆盖三种打码）；`ToolbarLayoutTests` / `AccessibilityItemsTests` / `DocumentModelTests` / `StylePersistenceTests` / `L10nTooltipTests` 同步补断言

### 文档：README 支持中英文切换
- 新增 `README.en.md` 英文版（与中文版内容同步：安装与首次打开、快捷键与用法、功能、自行编译、文档索引、许可证）；`README.md` 顶部加 `简体中文 | English` 切换链接，英文版顶部可切回中文
- 注：`docs/` 下详细文档目前仍为中文

### 调整：首次引导明确「菜单栏图标可显示 / 设置在哪 / 权限怎么给」
- 引导窗新增「设置与权限」卡片：屏幕录制权限状态下方直接写出授权方法（系统设置 → 隐私与安全性 → 屏幕录制 → 勾选 tShot，列表没有就点 ＋ 添加，授权后重新打开 tShot）；新增 **菜单栏图标** 分区（自带「在状态栏显示 tShot 图标」复选框，与 设置 → 通用 → 状态栏 共用同一文案 `StatusBarVisibility.checkboxTitle()`，两处双向同步）；新增 **设置入口**（菜单栏图标 →「设置…」⌘,，图标隐藏时双击 tShot.app；底部新增「打开设置…」按钮直达设置 → 通用）与 **其他权限**（辅助功能 = 长截图自动滚动、麦克风 = 录屏旁白按需）
- 引导窗高度按中英文文案实测行高动态计算（480 宽；快捷键行高收紧到 28，不再写死 572 高），中英文都不截断
- 测试：`LaunchGuideDiagnosticsTests` 补引导文案断言（菜单栏图标说明含 设置 → 通用 / 状态栏、设置入口含 ⌘, 与 tShot.app、屏幕录制步骤含 隐私与安全性 / tShot、其他权限含辅助功能 / 麦克风）；`StatusBarVisibilityTests` 补开关文案断言

### 文档：同步测试计数与上架待办，发版自动校验计数
- `docs/TESTING.md` 更新为当前 60 组 / 5254 项断言；`docs/SANDBOX.md` 上架前待办按现状重写（Bundle ID / 通用二进制已完成，剩余 Hardened Runtime / App Store 证书与物料 / TestFlight，并注明当前经 GitHub / Gitee Releases 分发）
- `scripts/test.sh` 新增 `--check-docs`：跑完断言后解析输出，校验 `docs/TESTING.md` 的「当前共 N 个测试组、M 项断言」与实际一致，不一致报错退出；`scripts/release.conf` 的 `TEST_CMD` 改为 `bash scripts/test.sh --check-docs`，发版时自动拦截过时计数（同步 `docs/RELEASE.md` 与 release skill）

### 新增：OCR 支持主流识别语言并可配置
- 新增 `OCRLanguage` 语言目录（20 种）：简体中文 / 繁體中文 / English / 日本語 / 한국어 / Français / Deutsch / Español / Português / Italiano / Русский / العربية / ไทย / Tiếng Việt / Bahasa Indonesia / Türkçe / Nederlands / Polski / Українська / हिन्दी；默认识别语言改为全部主流语言
- 识别前按当前系统 Vision `supportedRecognitionLanguages()` 过滤（`effectiveLanguages(requested:supported:)`）：不支持的自动剔除，所选全不支持时回退英文（再不行取首个支持语言），避免旧 macOS 传入不支持语言
- 设置「OCR」页新增「识别语言」分区：两列复选框网格，至少保留一种（取消最后一种会回弹并响一声）；`OCROptionsStore` 版本化快照新增可选 `languages` 字段（旧快照缺字段回退默认全部主流语言），保存精度保留语言、保存语言保留精度
- 测试：`OCRTests` 补语言目录 / 归一 / 系统过滤 / 持久化与旧快照回退（106 → 123 项）

### 新增：界面语言扩展到 11 种
- `AppLanguage` 新增 繁體中文 / 日本語 / 한국어 / Français / Deutsch / Español / Português / Italiano / Русский（设置里共「跟随系统 + 11 种语言」）；跟随系统按首选语种匹配，中文区分简繁
- `L10n` 译文机制扩展：带变量文案改为占位符 `%@`（支持 `%1$@` 位置参数调整语序与 `L10n.format` 替换）；新增 `L10nCatalog` 与 9 份译文表（key 为中文 + English 组合，缺译文回退英文）；颜色名等原先写死中英的文案改走 `L10n`；诊断信息界面语言显示原生语言名
- 各语言 `InfoPlist.strings`（显示名 / 麦克风用途）同步补齐
- 测试：`L10nTooltipTests` 补语言解析 / 占位符 / 9 份译文表完整性与占位符校验（53 → 110 项，并接入 `scripts/test.sh` CLI 运行列表）

### 无障碍：补一轮键盘焦点、Increase Contrast / Reduce Transparency 与录屏 / 历史 / OCR 浮窗 VoiceOver 检查
- **Increase Contrast / Reduce Transparency**：`PanelStyle` 新增可注入的 `DisplayOptions` / `Palette`（纯函数，有单测）；开启后浮窗统一改为更深的实色底、加粗加亮边框、去掉半透明顶部高光，按钮 / 次要文字 / 禁用态 / 滑轨 / 键盘焦点环对比度提高；`Reduce Transparency` 时面板与按钮填充不透明。系统设置切换时监听 `NSWorkspace.accessibilityDisplayOptionsDidChangeNotification` 即时重画所有浮窗（历史卡片、选择工具栏、色盘、长截图预览、缩略通知、录制控制条 / 预览 / 输出提示、OCR 进度与结果、取色放大镜等）。
- **键盘焦点**：录制控制条非激活但可成为 key，点一下 / 进入后 `Tab` / 方向键循环切按钮、空格 / 回车触发、`Esc` 取消，自绘焦点环在 Increase Contrast 下自动加粗；录屏预览裁剪条 `Tab` 在起点 / 终点间切换、`←/→` 微调（Shift 每次 1 秒）、`↑/↓` 选把手、空格暂停 / 继续、`Esc` 丢弃；OCR 结果浮窗显式 `Tab` 顺序（文本区 ↔ 关闭 / 复制 / 精确识别 / 打开链接 / 翻译控件），文本区不再把 Tab 吃成制表符；历史窗口网格补 `Home` / `End` / `PageUp` / `PageDown` 与网格 / 底部按钮间 Tab 循环；录屏预览补完整 key view loop。
- **VoiceOver**：录屏状态栏红色停止项播报暂停状态与当前计时值；录屏输出轻提示可读可操作；录屏预览裁剪条暴露起点 / 终点两个可增减滑块（与拖动共用 `RecordingTrim.nudging`），画面区域带标签与帮助；OCR 进度 HUD 暴露为状态文本，结果浮窗标题 / 文本区 / 提示行带标签与变化通知；历史网格条目播报时间与像素尺寸、操作帮助，空态可读；长截图预览面板补帮助说明。中英标签全部补齐（英文无中文残留兜底单测）。
- 测试：新增 `AccessibilityAuditTests` 164 项（调色板 / 面板路径内缩、历史网格导航、录制控制条键盘焦点顺序、裁剪微调与几何、录屏 / 历史 / OCR 浮窗中英文案）；`scripts/test.sh` 全部通过。

## [1.0.50] - 2026-12-25

### 调整：多窗口「独立截图」改为完整窗口网格平铺（互不重叠）
- 独立截图（默认）不再按原桌面位置 / 前后层级叠加：每个选中窗口用 ScreenCaptureKit 抓完整窗口图（含屏外 / 被挡部分），按网格平铺——按屏幕上→下、左→右排序，顶 / 左对齐；2 窗左右并排，3/4 窗 2 列网格，更多按 √N 列；放不满的格子透明；选桌面壁纸底板时画布至少整屏大小（窗口平铺在左上、空白露壁纸）
- 标注：独立截图把每块窗口的完整 frame 映射回原遮罩视图坐标，逐个窗口渲染标注后再平铺（窗口内标注落到对应窗口、不串格；跨窗口 / 落在空白处的标注不连接）；按实际遮罩出图保持整图映射
- `MultiWindowCompose.plan` 改为网格平铺方案（`Piece` 去掉 `sourceUnitRect` / `sourcePixelRect`）；`compose` 直接画完整窗口图；控制器缓存改为保存逐窗完整抓图，基础画布（OCR）与最终图（逐窗标注→平铺）复用；输出点尺寸按平铺画布像素 ÷ 像素比
- 测试：`MultiWindowCaptureTests` 更新平铺几何与像素级断言（含 2 窗并排、3 窗 2 列网格、完整屏外窗口、桌面底板、缺图留空，86 → 90 项）；`scripts/test.sh` 59 组全部通过

## [1.0.49] - 2026-12-25

### 开发：更新器支持 GitHub / Gitee 多源 + appcast Ed25519 签名
- 多源检查（`Domain/UpdateSources.swift` 唯一出处）：并发查 GitHub `releases/latest/download/appcast.json` 与 Gitee `api/v5/repos/gabinlin/tShop/releases/latest`（实测公开仓库免令牌 HTTP 200）→ 取 assets 里 `appcast.json` 下载地址；每个源先验签，任一源成功即可、都成功取最高版本，同版本 `sha256` / `minOS` 不一致整次拒绝；发布页跟随唯一成功源（`TSHOTReleasesPageURL` 可覆盖）
- 多源下载：`make-release.sh` 在配置 `GITEE_REPO` 时把 Gitee 同版本 zip 写进 `appcast.json` 的 `zipMirrors`；客户端并发下载 `zipURL` + `zipMirrors`，第一个 SHA-256 校验通过者胜出
- 防中间人：`appcast.json` 增 `signature`（Ed25519，`signingPayload` 长度前缀编码覆盖 version / minOS / zipURL / zipMirrors / sha256 / notes / history）；App 内置固定公钥，验签失败或缺签名拒绝该源（带签名的 feed 才可信，避免只靠 HTTPS + appcast 自带 sha256 被整包替换）；`scripts/appcast-sign.swift` 提供 keygen / sign（CryptoKit，零第三方依赖），私钥默认 `~/.config/tshot/appcast-signing-key`（已生成并备份提示写进 `docs/RELEASE.md`），`make-release.sh` 找不到私钥直接失败
- 调试覆盖 `-TSHOTAppcastURL` 保持单源、不查 Gitee、不要求签名；同步 `docs/RELEASE.md` / `docs/DEVELOPMENT.md` / `.opencode/skills/release/SKILL.md`
- 发版脚本：Gitee 镜像 git 命令改用独立 `GITEE_SSH_COMMAND`（默认 `ssh`，避免仓库本地给 GitHub 钉的 `core.sshCommand` 导致 Gitee Permission denied）；修复报错文案里 `$GITEE_PUSH_URL` 紧邻中文全角括号被当成变量名一部分的 unbound variable
- 测试：`UpdateTests` 补 Gitee Release 解析、zipMirrors 过滤去重、多源合并/冲突拒绝、Ed25519 签名验签与篡改（notes / zipMirrors / sha256 / history）拒绝（更新器共 144 项断言）

## [1.0.48] - 2026-12-25

### 新增：多窗口截图支持切换出图方式（独立截图 / 按实际遮罩出图）
- 触发多窗口选区期间（光标所在屏顶部）与定稿后显示顶部选择条：`[独立截图]`（默认）/ `[按实际遮罩出图]` 两段按钮，点一下立即切换；每次新遮罩默认独立截图（不持久化）
- 独立截图 = 原行为（逐窗 ScreenCaptureKit 抓完整窗口 + 原位 / 原层级拼，未选中遮挡窗口去掉、空缺透明或壁纸底板）；按实际遮罩出图 = 直接用冻结屏快照按画布裁剪，只保留选中窗口矩形内的实际像素（不用逐窗抓取、切换后确认即时生效；窗口外透明，选桌面底板 = 整屏所见）
- 纯逻辑：`MultiWindowOutputMode`、`MultiWindowModeControlLayout`（顶部居中两段按钮布局 / 命中）、`MultiWindowCompose.maskedImage`（选中矩形并集裁剪实际像素）；`SelectionView` 顶部选择条绘制 / 点击 / 光标；控制器 `composeMultiWindowMaskedBase` 接入确认 / 保存 / 贴图 / 复制 / OCR
- 测试：`MultiWindowCaptureTests` 补按遮罩出图（含桌面底板 / 透明空缺）与选择条布局 / 命中（60 → 86 项）；`scripts/test.sh` 59 组全部通过

### 开发：发版脚本支持 Gitee 镜像发布
- `scripts/release.sh` + `scripts/release.conf` 新增可选 Gitee 镜像（`GITEE_REPO` / `GITEE_PUSH_URL` / `GITEE_API_BASE`，本项目指向 `gabinlin/tShop`）：发版时同步 `git push` 分支与 tag，调 Gitee OpenAPI v5 创建同 tag / 标题 / 发版说明的 Release 并上传 `RELEASE_ASSETS`（zip + appcast），打印附件 `browser_download_url`；`dry-run` 展示 Gitee 镜像计划与令牌状态
- 令牌从环境变量 `GITEE_TOKEN` 或 `~/.config/tshot/gitee-token`（`GITEE_TOKEN_FILE` 可覆盖）读取，不落仓库；前置检查校验令牌存在、Gitee 仓库可达、tag / Release 未占用（401/403 直接提示 `projects` 权限）
- 文档：`docs/RELEASE.md` 新增「Gitee 镜像发布」；同步 `.opencode/skills/release/SKILL.md`、`scripts/release.conf` 注释

## [1.0.47] - 2026-12-25

### 修复：发现新版本更新说明经常滚动无效
- 根因：上一版引入的 `UpdateNotesSmoothScroller` 用本地 `scrollWheel` 监听吞掉系统原生滚动，改由自建计时器推偏移；计时器没启动（偏移增量小于 0.2pt 门槛被直接丢弃，触控板 / 妙控鼠标慢速轻扫经常命中）或单帧变化很小的时候，滚动事件被吞掉但画面不动，表现为「滚了没反应」
- 修复：`UpdateNotesPanelController` 删除自定义 `scrollWheel` 监听与缓动器（`UpdateNotesSmoothScroller` / `scrollMonitor` / 定时器），滚动交回 `NSScrollView` 原生处理：触控板 / 妙控鼠标使用系统精确增量与惯性，传统滚轮沿用 `verticalLineScroll = 正文 3 行高` 的步长

## [1.0.46] - 2026-12-25

### 新增：跨屏截图（两块屏各一个选区）
- 设置 → 截图新增「跨屏截图」分区（默认关）：关闭时拖框松手仍按原行为裁回起始屏并释放其它屏，**松手时按住 ⌘** 临时保留；开启后松手自动保留（仅普通截图选区；录屏选区 / 全局 OCR 不参与）
- 跨屏拖框越过本屏边缘时尺寸角标给提示（设置关：「按住 ⌘ 松手保留跨屏」；设置开：「松手保留跨屏（可到另一块屏再选一个区域）」）
- 保留其它屏后可到另一块屏再拖一个选区（最多两块屏、每屏一个选区；两块屏各有自己的选区 / 工具栏 / 标注；选满后其它屏暂时不响应新框选）
- 输出可配：默认「拼成一张图」（横向相邻屏左右拼、纵向相邻屏上下拼，顶 / 左对齐、空白透明；顺序默认按屏幕位置，可改按选择顺序；1x+2x 按最大像素比归一；各屏标注先烧进自己那块再拼）；可改「分别当两次截图」（逐张走同一确认动作 / 暂存 / 通知；保存面板逐张弹出）
- 两块屏选区都会记入「重复上次选区」（按当前跨屏偏好分别重截 / 拼接）；跨屏拼接几何 / 偏好 / 双选区记录单测新增 `CrossScreenCombineTests` 65 项
- 新增 `Domain/CrossScreenCombine`、`LastCaptureSelectionStore` 第二块选区可选字段、`OutputPreferencesStore` 跨屏偏好（老快照缺字段 / 未知枚举回退默认）；`scripts/test.sh` 59 组全部通过

### 新增：多窗口截图（iShot 式）
- 进截图遮罩后**按住 Shift**：点窗口切换选中（蓝框）、点桌面空白切换壁纸底板；**松开 Shift** 定稿，工具栏与标注 / 贴图 / OCR / 保存 / 复制 / 暂存 / 旋转翻转照常
- 每个选中窗口用 ScreenCaptureKit 独立抓完整窗口（被遮挡也能截全），按桌面原位置、原前后层级拼成一张图：没选桌面时空缺处透明；选了桌面先铺当前壁纸（`NSWorkspace.desktopImageURL` aspect-fill）；画布 = 窗口可见 frame 并集或整屏
- 定稿后几何锁定（不可移动 / 拉伸；没标注时点选区外可重新框选；再按 Shift 可加减窗口，改选清空标注）；不支持长截图；OCR 识别合成后的画布；一次多窗口点选只在起始屏生效；不记入「重复上次选区」
- 纯逻辑新增 `MultiWindowCapture`（选择模型）/ `MultiWindowCompose`（画布方案 + 像素级拼图），能力层新增 `ScreenCapturer.captureWindows` / `DesktopWallpaper`；`WindowCandidateProvider` 候选带窗口号与裁剪后全局 frame
- 测试：新增 `MultiWindowCaptureTests`（60 项）与 `SelectionCursorTests` 多窗口锁定光标断言；`scripts/test.sh` 全部通过

## [1.0.45] - 2026-12-25

### 新增：OCR 结果浮窗支持系统离线翻译（macOS 15+，方向可选）
- **入口与显示条件**：OCR 结果浮窗在精确识别提示行上方多一行翻译控件（**方向下拉 +「翻译」按钮 + 译文出现后的「原文 / 译文」切换**）；仅当系统提供 `Translation.framework`（macOS 15 及以上）且当前文本至少有一个系统可用方向时出现，macOS 14 浮窗保持原样不显示翻译入口；点「翻译」异步查方向可用状态（`LanguageAvailability`），全部不可用就不显示
- **方向可选**：预设 10 个方向（自动 → 简体中文 / English、简体中文 ↔ English / 日本語 / 한국어、繁體中文 ↔ English），下拉只列当前系统可用的方向；默认方向按本机 `NaturalLanguage` 识别出的文本语种自动选（中文 → 英文；英文 / 日文 / 韩文 → 简体中文；识别不出跟随界面语言），识别不出语种时还有「自动 → 简体中文 / English」
- **翻译与展示**：走系统设备端模型（语言包与系统「翻译」App 共享）：`installed` 直接离线翻译，`supported`（未下载语言包）时首次点击由系统弹下载授权 / 进度（系统联网下载，App 自身不发网络请求），之后离线可用，翻译按钮悬停提示区分两种状态；译文按行批量翻译（保留空行与行序，缺失 / 空译文行回退原文）；翻译成功后文本区切到译文并可切回原文，「复制」复制当前显示的文本；改方向作废旧译文回到原文，精确识别替换原文时作废在跑 / 已完成的译文；失败在提示行显示原因（优先于精确识别提示）
- **实现**：新增 `Capabilities/Translation/`（`TranslationModels` 语种 / 方向策略 / 可用状态 / 按行批量计划与回填 / 失败文案，`TranslationLanguageDetector` 本机语种识别，`TextTranslating` 窄协议，`TranslationService` 按系统版本造翻译器，`SystemTextTranslator` 借透明 SwiftUI `.translationTask` 宿主取得 `TranslationSession` 完成批量翻译并在取消 / 结束时移除宿主）；`OCRResultPanelController` 只依赖窄协议 + 纯数据，不 import Translation / SwiftUI；`OCRSelectionService` 给每个结果浮窗注入翻译器
- **测试**：新增 `Tests/Capabilities/Translation/TranslationTests.swift` 72 项（语种归一 / 方向预设与显示文案 / 默认方向 / 可用状态与方向筛选 / 按行批量拆分回填 / 语种识别 / 失败文案）；`scripts/test.sh` 57 组 4928 项
### 调整：状态栏菜单与设置侧栏按功能分组排序
- 状态栏菜单按使用路径分组并加分隔线：**截图**（截图 / 全屏截图 / 窗口截图 / 延时截图 / 重复上次选区）→ **录屏**（录制屏幕… / 暂停录制）→ **工具**（文字识别… / 取色）→ **贴图与历史**（贴图最近一张 / 历史截图… / 最近截图 / 贴图）→ **设置与应用**（设置… / 显示引导 / 拷贝诊断信息 / 检查更新…）→ 退出 tShot；「取色」不再插在截图组中间
- 设置侧栏分区顺序与菜单对齐，改为功能优先：**截图 → 录屏 → 标注 → OCR → 快捷键 → 通用**（`SettingsPage.allCases` 顺序即侧栏顺序）；打开设置默认停在第一项「截图」

### 新增：拉伸选区按住 Shift 锁宽高比
- `SelectionGeometry.resized` 增加 `proportional` / `bounds`：四角手柄以对角为锚点按主方向等比缩放（拖过对角沿轴翻转），四边中点手柄对边固定、另一维以中线为中心等比伸缩；等比结果按最紧一轴夹在屏幕内；零宽 / 零高 base 退回自由拉伸
- `SelectionSnap.resized` / `SelectionView` 拉伸路径接入 Shift（吸附后等比、`bounds` 约束，跨屏拉伸同样支持）；录屏选区复用同一套 `SelectionView` 交互自动生效；Option 关吸附、建框 Shift 正方形、Control 中心缩放均不变
- 测试：GeometryTests 补 13 项等比拉伸断言、SelectionSnapTests 补 3 项（吸附后等比 / bounds 夹取 / 不按 Shift 行为不变）

### 变更：沙盒默认保存目录改为真实 `~/Downloads`
- `tShot.entitlements` 新增 `com.apple.security.files.downloads.read-write`；沙盒下默认自动保存目录从容器内 `Documents` 改为真实 `~/Downloads`（取不到时回退容器 `Documents`），非沙盒仍为桌面；设置页不再显示容器长路径
- 同步更新 `OutputPreferencesTests` 沙盒默认目录断言与 `docs/SANDBOX.md` / `docs/FEATURES.md` / `docs/DEVELOPMENT.md`
### 修复：设置页图片格式旁的 `?` 点了没反应
- 根因：`?` 用的系统 `.helpButton` 外观，点击默认交给 Help Viewer 找帮助书，而本 App 没有帮助书、按钮也没绑 action——悬停虽有 tooltip，点击完全没响应
- 新增 `UI/HelpButton`：`.helpButton` 按钮统一绑点击 action，点击弹出 `NSPopover` 气泡显示同一段说明（宽固定、高按中英文文案实测换行；再点 / 点外部收起，切页 / 换语言重建时自动收起）；`setHelp` 同步更新 tooltip、读屏标签 / 帮助与气泡正文（nil / 空白视为无说明，点击不弹空气泡）；图片格式、视频格式、GIF 采样率三处 `?` 同源生效
- 离线验证 HelpButton 21 项（点击弹气泡、气泡正文、再点收起、`setHelp` 更新、nil / 空白不弹、移出窗口自动收起、长文案撑高）；`scripts/test.sh` 56 组 4840 项全绿

### 修复：设置页顶部长副标题贴线难看
- 去掉设置页页头的副标题说明行（快捷键页「八个全局快捷键：…」等 6 页长副标题），页头只保留大标题 + 分隔线，高度 44 → 34pt，不再出现文字贴着分隔线像下划线的观感

### 开发：一键发版脚本与面向用户的发版说明
- 新增通用发版脚本 `scripts/release.sh` + 项目配置 `scripts/release.conf`：校验发版说明 → 跑测试 → 升版本号 / 构建号 → 归档 `CHANGELOG.md` 与 `docs/RELEASE_NOTES.md` 的 `[Unreleased]` → `make-release.sh` 打包 → 提交 `release: vX.Y.Z（简述）` → 打 tag → 推送 → `gh release create`
- 新增 `docs/RELEASE_NOTES.md` 作为用户可见发版说明唯一出处：按 `功能 / 修复 / 优化` 分类、只写产品层面不提技术细节；GitHub Release 正文、App 内更新弹窗与 appcast `history` 都取它（`make-release.sh` 不再从 `CHANGELOG.md` 摘技术条目进 history）
- 新增项目发版 skill `.opencode/skills/release/SKILL.md`；同步 `docs/RELEASE.md`、`AGENTS.md`

### 修复：截图把自己的设置等窗口排除了（自己截不了自己）
- 根因：全屏冻结抓取一律按自家 PID / bundle 排除全部自家窗口（只有贴图窗例外），设置 / 历史 / 更新说明 / OCR 结果等自家窗口在遮罩里直接消失；窗口吸附候选和窗口截图也按自家 PID / 进程名过滤，鼠标划过 / 窗口截图都选不中自家窗口
- 修复：`captureFullScreen / captureFrozenScreens` 新增 `includesOwnWindows`——选区截图 / 全屏截图 / 重复上次选区 / 取色抓屏传 `true`（自家普通窗口照常入画）；录屏 / 录屏选区保持 `false`（继续排除自家窗口以隐藏控制条 / 红框，且录制本身也排除自家 App）
- `WindowCandidateProvider`：窗口吸附 / 悬停高亮不再过滤自家普通窗口（`layer == 0` 仍滤掉遮罩 / 浮窗 / 状态栏项）；窗口截图候选同样放开自家普通窗口；录屏选区显式排除并在设置 `isRecordingPicker` 后重抓候选
- 测试：`WindowCapturePickerTests` 补「调用方不排自家进程时保留自家普通窗口」断言；`scripts/test.sh` 56 组 4840 项

## [1.0.44] - 2026-12-24

### 修复：发现新版本更新说明滚动不够丝滑（对妙控鼠标 / 触控板更友好）
- 之前只调了 `NSScrollView.verticalLineScroll`（只影响传统滚轮按行滚动）；妙控鼠标 / 触控板直接吃原始像素增量，小增量会抖、惯性末端顿一下，仍不够顺
- 新增 `UpdateNotesSmoothScroller`：面板级本地 `scrollWheel` 监听（仅鼠标在正文滚动区内时拦截），把精确像素增量（妙控鼠标 / 触控板）和传统滚轮按行换算的增量统一累加到目标偏移，再以 60fps 指数缓动推进（时间常数 0.055s），两端夹紧并由 `reflectScrolledClipView` 同步滚动条；面板关闭 / 丢弃时移除监听并停掉计时器；不动 NSTextView / TextKit 2 布局配置，滚轮方向/天然滚动沿用系统 `scrollingDeltaY`

## [1.0.43] - 2026-12-24

### 修复：录屏后预览窗 MP4 黑屏（保存出来的文件正常）
- 根因：录后预览的 GIF 帧视图 `imageView` 默认可见且是黑底，层级叠在 `AVPlayerLayer` 的 `videoView` 上面；MP4 模式只附着了 player、没隐藏 `imageView`，预览区被黑色 `imageView` 整个盖住——临时 mp4 文件本身正常，所以保存后播放没问题
- 修复：`PreviewView` 默认两个画面都隐藏；`attach(player:)` 只显示 `videoView` 并隐藏/清空 `imageView`，`attachFrame(_:)` 只显示 `imageView` 并隐藏 `videoView`；`VideoView` 在 `attach / setFrameSize / layout / viewDidMoveToWindow` 同步 `AVPlayerLayer` 的 frame 与 Retina contentsScale（顺手排除子层零尺寸 / 发虚）

## [1.0.42] - 2026-12-24

### 修复：截图工具栏左侧工具按钮被横向拉宽
- 根因：`SelectionToolbarMetrics.toolWidth = 44`（行高 24）而右侧动作按钮是 30×24——左侧 9 个工具按钮显得宽扁、像被拉伸，和右侧不协调
- 修复：`toolWidth` 改为 30（与右侧动作按钮同宽）、`minToolWidth` 改为 26；9 个工具整行宽度 694 → 568pt，图标仍按按钮中心对齐；`ToolbarLayoutTests` 宽度 / 窄屏断言同步更新（91 项全过）

### 修复：弹出权限等系统提示后，截图遮罩按 Esc 退不出
- 原因：系统权限提示（屏幕录制 / 辅助功能等）或别的 App 抢走激活后，tShot 不再 active，遮罩窗口收不到 `keyDown`，Esc 被发到别的进程；遮罩铺满屏停在原处
- 新增 `App/MaskEscapeMonitor`：遮罩存续期间监听 `NSApplication.didResignActive / didBecomeActive`——失去激活时临时注册全局 Esc 热键（Carbon `RegisterEventHotKey`，不需要辅助功能权限），重新激活立即注销把 Esc 还给正常分发；截图遮罩 / 录屏选区 / 取色遮罩接入；保存面板临时隐藏遮罩期间停用，避免吞掉保存面板自己的 Esc
- `SelectionView` 补 `cancelOperation(_:)`：Esc 走 responder 链（控件持有焦点等）时同样按「数值输入 → 速查浮层 → 文本编辑 → 取消遮罩」优先级处理
- 验证：离线实例化验证失活/恢复时全局热键注册/注销状态切换、`cancelOperation` 触发 `onCancel`；`scripts/test.sh` 56 组 4839 项

## [1.0.41] - 2026-12-24

### 修复：遮罩仍然发虚 + 上屏像从中间铺开
- **发虚根因（抓屏尺寸只抓了 1x）**：`SCDisplay.width/height` / `SCContentFilter` 是**点**不是像素（实测 1920×1080 点 @2x），`ScreenCapturer.captureFullScreen` 直接把它当 `SCStreamConfiguration.width/height`，2x 屏只抓回 1920×1080 的 1x 图，铺满屏再放大 2 倍 → 整屏发虚（保存/裁剪也跟着只有 1x）。改为乘 `filter.pointPixelScale`（取不到回退 `screen.backingScaleFactor`）→ 3840×2160 原生像素；新增纯函数 `CaptureGeometry.capturePixelSize` + 单测 4 项
- **「从中间铺开」**：遮罩上屏前没提交首帧，且走 0.12s `fadeIn` + 窗口默认出现动画，画面在窗口出现后才提交、看起来像从中心往边角刷开。`MaskWindow` 禁用窗口动画（`animationBehavior = .none`）、init 里先 `layoutSubtreeIfNeeded + displayIfNeeded + CATransaction.flush` 预热首帧；`presentMask` 等所有屏建好再一起 `orderFront`，去掉淡入
- 验证：离线实例化 `MaskWindow` 校验 orderFront 前 `layerTreeReady=true` / `baseLayer.contents != nil` / 所有层 `contentsScale=2.0` / `animationBehavior=.none`；`scripts/test.sh` 56 组 4839 项

## [1.0.40] - 2026-12-24

### 修复：截图遮罩还是不够锐利——子图层 contentsScale 没跟 Retina 缩放
- 根因：`SelectionView` 只给宿主 `layer` 设了 `contentsScale`，手动建的子图层（底图 `baseLayer`、选区边框 / 手柄 / 十字线 / 参考线等 `CAShapeLayer`、标注 / 工具栏 / 气泡位图层）都还是默认 1.0；在 2x 屏上被按 1x 光栅化再放大——1pt 白边 / 手柄发虚，原始分辨率底图也可能被半分辨率采样
- 修复：`applyContentsScale(scale)` 统一把宿主 + 全部子层设成窗口 `backingScaleFactor`（底图原始像素 1:1、矢量层按 2x 光栅化、叠加位图 1:1 贴回）；`viewDidChangeBackingProperties` 换屏时重设缩放并重画
- 验证：离线实例化 `SelectionView` 校验 13 个图层 `contentsScale` 全部 = 2.0（与窗口 backingScaleFactor 一致）

### 修复：「发现新版本」更新说明滚轮发黏 / 阻力大
- 根因：`NSScrollView.verticalLineScroll` 默认只有 10pt（还不到一行正文高）。传统鼠标滚轮（`hasPreciseScrollingDeltas = false`）按「行」给增量，滚一格只挪约 10pt，长更新说明滚起来明显发黏；触控板 / 妙控鼠标走精确像素增量，不受影响
- 修复：`UpdateNotesPanelController` 按正文行高 × 3 设置 `verticalLineScroll`（13pt 正文 → 57pt/格，约 3 行）与 `verticalPageScroll`（按可视高度翻页）；不再手改 `scrollableTextView()` 的 containerSize（无穷高度）与 autoresizingMask，交回它自带配置，避免干扰 TextKit 2 视口布局
- 验证：离线实例化面板实测 `verticalLineScroll = 57pt`（原 10pt）、文档宽度仍为 472、正文按 444pt 换行无裁切、合成行滚动事件每行 57pt

## [1.0.39] - 2026-12-24

### 性能：放大镜取样缓存
- `ScreenSnapshot.sample(atPixel:)` 增加「同像素」采样缓存：光标在同一像素内微动时直接复用，不重复建 1×1 CGContext 取样；解码结果与源图逐像素一致
- 测试：`ScreenSnapshotTests` 53 项（含 3 项采样缓存一致性）；`scripts/test.sh` 56 组 4835 项

### 性能：遮罩叠加层重绘门控（光标移动 / 悬停不再重画整块 2x 位图）
- **拆三层叠加位图**：`annotationLayer`（标注 / 草稿 / 选中手柄）、`overlayLayer`（chrome：工具栏 / 色盘 / 放大镜 / 角标 / toast / 速查）、`tooltipLayer`（悬停气泡）各按 `Equatable` 渲染键跳过未变内容——标注层只在标注/草稿/选中/编辑态变化时重画（选区移动、工具栏悬停、放大镜移动都不动它）；chrome 层按工具栏/色盘/放大镜/角标/toast/速查输入键判断；气泡层按内容键判断
- **`mouseMoved` 只在光标跟随装饰可见（选区未定下来）时标脏**：选区定下来后移动鼠标不再触发 `updateLayer` → 整块叠加层重画；同时修复悬停气泡延迟到点 / 切换内容 / 收起时不主动标脏的隐患（之前依赖 mouseMoved 顺带重画）
- **矢量层差量更新**：暗化蒙层 / 十字线 / 参考线 / 选区边框与手柄 / 窗口高亮 / 被动跨屏边框按 `SelectionVectorKeys` 只更新变化的那类 path（带阴影的层不再每帧重设 path）
- **payload / 布局缓存**：`toolbarLayout()` 按状态键缓存；`magnifierRender` / `sizeBadgePayload` / `transformBadgePayload` / `shortcutToastPayload` / `hoverTooltipPayload` 增加输入键缓存，一次同步里包围盒计算与绘制复用同一份结果
- 验证：离线实例化 `SelectionView` 跑 37 项图层/门控检查（分层裁剪、同状态 contents 复用、悬停只动 chrome、拖框只动 chrome、暗化/边框 path 复用、气泡层开合、图层顺序）全过；`scripts/test.sh` 56 组 4852 项

### 截图遮罩清晰度与上屏性能（冻结快照原始分辨率 1:1 + 多屏并发抓取）
- **`ScreenSnapshot` 改为原始分辨率 mmap 快照**：整屏原图 1:1 画进已 unlink 的临时映射（4K 约 33 MB/屏，关遮罩随快照释放，不占堆常驻），`previewImage` 直接进 `CALayer.contents` 按原生像素显示；修掉此前降采样到最长边 ≤1920 再放大回 4K 导致的整屏发糊（iShot 等按原生像素 1:1 显示）；取色 / 放大镜 / 选区 OCR / 裁剪直接读同一份原始像素，删除 512×512 分块 PNG 编解码与方块 LRU 缓存
- **`ScreenCapturer.captureFrozenScreens`**：多屏冻结抓取共享一次 `SCShareableContent.excludingDesktopWindows`（原来每屏各枚举一次）、各屏并发 `SCScreenshotManager.captureImage`、拿到图立刻生成原始分辨率快照；`captureFullScreen` 增加可选 `shareableContent` 参数；选区截图 / 录屏选区铺遮罩改走该入口，取色遮罩同用原始分辨率快照
- 测试：`ScreenSnapshotTests` 53 项（长边 2100 不降采样、预览逐像素方向与颜色一致、越界裁剪夹取、放大镜取样窗、同像素采样缓存）；`scripts/test.sh` 56 组 4835 项全绿

### 修复：设置页文案截断 / 重叠（表单改「自动测高 + 自上而下堆叠」）
- **新增 `Domain/SettingsFormLayout`**（纯逻辑，43 项断言）：分区高度 = 标题区 + 上下留白 + 各行实测高度 + 行距；页面高度 = 页头 + 各分区 + 分区间距；行 / 分区槽位统一按「距顶边向下」计算，界面侧翻成 Cocoa 左下原点。布局常量（页边距 / 间距 / 分区标题区高度）收进这一处，`SettingsSectionView.headerHeight` 指向同一事实源
- **`SettingsWindowController+Pages` 删除全部手填 `height:` 与 `y` 坐标**：`makeSection` 收集行，`addPopupRow / addCheckboxRow / addHint / addLabelRow / addButtonRow / addPairRow / addDirectoryControls` 按 AppKit cell 实测内容高度（字体 / 换行与真实绘制一致）；说明小字不再限 2/3 行、标签按 110pt 列宽换行、复选框长标题可换行、版本号与「检查更新」按钮左右分列贴边、OCR 依赖 / 状态改两列对行、快捷键表统一行距。中英文文案各自撑高所在分区，后续行 / 分区整体下移，不再截断或重叠（顺带修掉英文长提示 4 行被裁 2 行、`Recognition accuracy` 标签 2 行被裁 1 行）
- `renderPage` 显式接收当前 `page`（不再依赖 `selectedPage` 赋值时序）；`SettingsWindowController` 上的旧布局常量删除
- 验证：`SettingsFormLayoutTests` 43 项；另用全量 App 源码离线实例化 6 页 × 中英文检查 652 项几何不变量（无越界 / 无行间重叠 / 同行无横向重叠 / 文字实测需高 ≤ 框高）全过；`scripts/test.sh` 56 组 4828 项、`xcodebuild test` 57 用例全绿

### 重构（减法）：复用层收敛（行为不变）
- **版本化快照传输层 `Domain/VersionedSnapshotStore.swift`**：`VersionedSnapshot` 协议（`currentVersion` + `version` 信封）+ `encode / decode / load / save / clear`；11 个版本化快照 store（OutputPreferences / ToolStyle / RecentColor / OCR / RecordingOptions / RecordingOutputPreferences / LastCaptureSelection / ColorCopyFormat / CaptureDelay / SelectionShortcuts / ShelfStore）改走同一份传输层；磁盘仍是各自原来的扁平 JSON + `version`，老数据完全兼容；字段映射 / 默认回退 / 越界夹取 / legacy key 迁移仍留在各 store
- **无边框浮窗 `UI/FloatingPanel.swift`**：`configure / make` 收口 9 处 NSPanel 的 borderless + nonactivating、阴影差异、`hidesOnDeactivate` / `isReleasedWhenClosed`、`collectionBehavior` 三件套；「`isFloatingPanel` 必须早于 `level`」的顺序坑固化一处
- **设置页表单行 helper**：`SettingsWindowController+Pages` 新增 `addPopupRow` / `addCheckboxRow` / `addHint` / `addLabel` / `addButton` / `addHelpButton` / `addDirectoryControls`，统一标签列 110pt、控件列 118pt（下拉行、复选行、提示行、目录段）；`NSButton.setHelp` 统一 `?` 说明按钮的 tooltip + 无障碍标签；保持每处像素坐标不变（`+Pages` 736 → 658 行）
- **测试侧**：5 个遗留测试文件（Geometry / OutputTransform / ColorTools / SelectionNumericEdit / FileNameTemplate）迁到 `TestBed`；`Tests/Support/main.swift` 改为 `testRunners` 数组；新增 `VersionedSnapshotStoreTests`（17 项）；补齐 `tShotTests` 目标缺的测试文件与显式 import（ColorPickerState / SelectionDragState / SelectionTooltipState / TextEditingState 测试 + `FrameChange.swift`）；`scripts/test.sh` 55 组 4785 项、`xcodebuild test` 56 用例全绿

## [1.0.38] - 2026-12-24

### 改动：有标注后仍可拖选区手柄调整选区大小
- **`SelectionInteraction.press` 选区手柄判定提前、只吃外侧**：新优先级 选中标注手柄 > 标注边缘/主体命中 > **选区手柄（只吃外侧 / 边框线）** > 工具激活 + 选区内画新标注 > 有标注锁定 > 选区内部移动 > 重新框选；手柄只从选区外侧（含边框线）起手，严格在选区内侧按下（含离边 8 点内）不算拉伸，仍按画标注 / 移动选区 / 锁定处理（新增纯函数 `SelectionGeometry.isStrictlyInside`，边界线算外侧）；有标注时点选区内部空白 / 选区外仍锁定
- **`SelectionView+Interaction` 的 `.resizingSelection` 分支不再清空标注**：标注不删、不缩放、不裁剪（坐标不动；缩到选区外照旧留着——预览画在选区外压暗区上、导出按选区裁掉超出部分，之后拖动/方向键移动会被现有夹取逻辑拉回选区内）；移动选区 / 选区外框选 / 方向键挪选区 / Tab 数值输入仍锁定，Tab 提示文案改为「已有标注时不能用数值输入改选区」
- 测试：SelectionInteractionTests 108 项、SelectionCursorTests 41 项、GeometryTests 补 `isStrictlyInside` 18 项（外侧/边框线 → 拉伸；内侧近角 → 画标注 / 移动 / 锁定）；55 组 4821 项

## [1.0.37] - 2026-12-24

### 修复：长截图自动滚动失效
- **滚动事件落点修正**：全局滚轮事件按真实光标所在窗口派发，之前光标停在预览面板上，事件落到 tShot 自己导致滚不动；现在开始自动滚动前先把光标临时停到选区中心（延迟 80ms 避开点击收尾），停止 / 完成 / 取消时若光标没被用户动过再挪回原位（`AutoScrollEventPoster` 释放时也有兜底恢复）
- 开始前再让出一次前台激活给进入长截图前的 App；首个滚动步延后到光标挪好之后（约 0.15s）

### 功能开关：自动滚动默认隐藏、后台可配置
- 新增 `AutoScrollFeature`：默认关闭，预览面板不再显示「自动滚动 / 停止滚动」按钮；面板高度相应 426 → 392，预览视口仍 240 高，无障碍元素清单不含该按钮
- 后台开启（二选一）：`defaults write io.github.gablinlin1990.tshot tShot.longCapture.autoScrollEnabled -bool true`，或启动环境变量 `TSHOT_AUTO_SCROLL=1`（环境变量优先，便于调试）；`docs/FEATURES.md` / `docs/USAGE.md` 同步说明
- 测试：AutoScrollPlanTests 补开关默认值/环境变量覆盖/隐藏布局/隐藏无障碍断言；55 组 4775 项

## [1.0.36] - 2026-12-24

### 系统集成：历史截图 Quick Look 预览
- 历史截图窗口选中缩略图后按**空格**（或右键「快速预览」）调用系统 `QLPreviewPanel` 预览原 PNG，再按空格/Esc 收起；不复制大图进内存，按需由 Quick Look 读取
- 方向键切换选中时预览面板同步 `reloadData()`；删空/关窗自动收起并断开 dataSource/delegate

### 重构：选区子状态收进 Domain 值类型（三块）
- **`SelectionTooltipState`**（`tShot/Domain/SelectionTooltipState.swift`）：工具栏悬停气泡的 4 个字段 + `updateHoverTooltip` 分支链收成三态状态机（隐藏 / 待延迟上屏 / 已显示），`hover(_:)` 返回视图要执行的 `Effect`（none / cancelPending / show / schedule / hide），延迟到点走 `pendingFired(_:)` 校验后上屏；`DispatchWorkItem` 仍留在视图；+47 项断言
- **`ColorPickerState`**（`tShot/Domain/ColorPickerState.swift`）：色盘的 `pickerHue` / `pickerSaturation` / `pickerValue` 收成值类型（`dragWheel` / `dragValueBar` / `rgb` / `step(_:bySteps:)`）；`openPicker` 的 NSColor→HSV 反推仍留在视图；+120 项断言
- **`TextEditingState`**（`tShot/Domain/TextEditingState.swift`）：文本编辑的 6 个值字段（框 / 重编辑标注 id / 左上锚点 / 字体 / 字号 / 颜色）收成值类型，带 `begin` / `fitRect` / `clamped` / `endEditing` 纯方法；`NSTextView` 本体与落成标注的编排留在视图；+79 项断言
- 三组共 14 个存储字段收成 3 个状态值（+1 个延迟任务）；测试 55 组 4762 项

## [1.0.35] - 2026-12-24

### 视觉优化（无新增图片/背景资源）
- **浮层/工具栏面板**：`PanelStyle.fillPanel` 增加顶部轻微白色高光渐变（纯矢量绘制），统一工具栏 / 录屏控制条 / 长截图预览 / 倒计时 HUD / 通知等深色浮窗的受光层次
- **设置窗口**：左侧导航加一层随深浅色变化的浅底色（与右侧表单拉开层次）；页头加细分隔线、标题微增字距；分区标题加字距、分隔线左端加短 accent 强调线；分区间距 18→20、顶边距 16→18
- **选区遮罩**：选区白边/被动跨屏白边加黑色柔影（白底页面也能看清边界）；八个小手柄加柔影；实时尺寸角标与旋转/翻转角标改圆角 6 + 细白边，和浮窗面板风格一致

### 重构：选区子状态抽成 Domain 值类型（行为不变）
- 悬停气泡状态机 `SelectionTooltipState`、色盘 HSV 状态 `ColorPickerState`、文本编辑状态 `TextEditingState` 分别从 `SelectionView` 抽成纯值类型并补单测

## [1.0.34] - 2026-12-24

### 重构：分层归位与手势状态收拢
- **分层归位（纯搬迁，逻辑零改动）**：`OCRProgressHUD` / `OCRResultPanelController` 从 `Capabilities/OCR/` 移到 `UI/`，`OCRSelectionService` 移到 `Flows/`，`ScreenCapturer` 从 `Domain/` 移到 `Capabilities/Capture/`；`scripts/test.sh` 编译路径、`tShot.xcodeproj/project.xcproj` 的 `tShotTests/compile-sources` 文件表、`docs/ARCHITECTURE.md` 目录树同步
- **`SelectionView` 手势临时状态收进 `SelectionDragState`**（`tShot/Domain/SelectionDragState.swift`）：`mode`（连同原 `DragMode` 枚举 → `SelectionDragState.Mode`）、`anchor`、`moveGrabOffset`、`resizeBaseRect`、`draftAnnotation`、`annotationDragBase`、`annotationDragStart`、`controlDragAnchor`、`controlDragStarted` 收成值类型，`isAdjustingSelection` 成为它的计算属性；`SelectionView` 存储属性 76 → 68，清理时机与判定顺序原样不变；新增 `SelectionDragStateTests` 30 项（模式分类 / 相等性 / 值语义），测试 52 组 4516 项

### 性能 / 内存
- **历史截图窗口缩略图异步解码**：打开 / 新截图入库时先出占位图标，后台串行按 480px 解码并逐张填入；关窗 / 刷新用 token 丢弃过期结果，避免暂存满时主线程一次性解码 30 张卡顿
- **长截图预览图采样提速**：`CanvasBuffer.makePreviewCGImage` 最近邻缩放改用预计算列偏移 + 原始指针整像素搬运，仍保持逐字节等价的底部视口裁切与约 1MB 内存
- **OCR 子进程输入改原始 RGBA**：主进程把裁剪图写成 sRGB RGBA8（预乘 last / 大端序）临时文件，helper 直接按宽高/行距/位图信息重建 CGImage，省掉 PNG 编码 + PNG 解码；旧 PNG 请求仍兼容，位图上下文失败时自动回退 PNG
- **GIF 预览改流式逐帧播放**：不再 `NSImage(contentsOf:)` 整段加载；用 `CGImageSource` 按需解当前帧并缩到 ≤960px，释放原帧，只保留当前显示帧；支持在裁剪区间内循环、空格暂停/继续、点裁剪条轨道跳转、裁剪导出时暂停
- **GIF 裁剪导出改两遍流式写**：第一遍只算「帧序号 + 厘秒延迟」，第二遍逐帧解码、写入、立刻释放（`autoreleasepool`），不再把保留区间的全部 CGImage 同时攒在内存里

## [1.0.33] - 2026-12-24

### 新增：椭圆/直线标注、选区中心缩放与数值输入、鼠标指针/旋转翻转/文件名模板、全局取色与色值格式
- **椭圆 / 直线标注**：新增两种标注工具（快捷键 **2 / 3**，工具栏 9 个工具 `方框/椭圆/箭头/直线/画笔/高亮/文本/序号/马赛克`）；椭圆：拖外接矩形画描边轮廓（四角手柄拉伸、可拖动/删除/复制/撤销）；直线：拖两端点、无箭头头部（端点手柄可拖）；样式/滑块/持久化/无障碍/包围盒同步；工具栏放不下时按可用宽度收窄按钮不溢出
- **选区 Control 中心缩放**：拖框按住 **⌃ Control** 以按下点为圆心对称扩展（可与 Shift 正方形、Option 关吸附叠加；跨屏/录屏选区同样生效）
- **选区数值精确输入**：选区定下来且无标注时按 **Tab** 或**双击选区内部**打开内联面板，填 宽/高(px)/X/Y(px，按屏幕左上角)，回车应用、Esc 取消、非法值 beep 还原、夹在屏内最小 4px、可撤销；纯逻辑 `SelectionNumericEdit` + 面板布局测试
- **截图含鼠标指针**：设置 → 截图 →「截图内容」开关（默认关）；开启后选区截图（含跨屏各屏）、全屏/窗口/延时/重复上次选区抓屏时把系统光标画进画面（长截图滚动帧不拍；录屏光标开关独立）
- **整图旋转 / 翻转**：选区确认前按 **R** 顺时针旋转 90°（连按 4 次回原）、**H** 水平翻转、**V** 垂直翻转（可进设置改键/速查）；选区左上角显示蓝色状态角标；作用于最终合成图（含标注），点大小在旋转奇数次时宽高互换；取消/重框选重置；`OutputTransform` 像素级单测
- **文件名模板**：设置 → 截图 →「文件名模板」支持占位符 `{datetime} {date} {time} {app} {title} {seq}`（默认 `tShot {datetime}` 与旧版逐字节一致）；`/ :`（含全角）自动换成 `-`、空白折叠、按 200 UTF-8 字节截断、空/非法回退默认；作用于保存面板/自动保存/长截图保存
- **全局取色热键**：新热键槽位「取色」默认 **⌥⌘C**（菜单「取色」，可在设置改键；共 8 个全局热键）：冻结鼠标所在屏 → 放大镜 + 坐标 + 色值 → 单击复制退出、Esc/右键取消；共用权限弹窗；与截图/录屏/长截图互斥
- **色值格式 + 最近取色**：设置 → 截图 →「取色」可选 **HEX（默认）/ RGB / HSL**；选区遮罩 `C` 键复制、放大镜信息行、全局取色都按当前格式；最近取色历史（最多 10 个去重最新在前）在全局取色遮罩底部色块行，点色块直接复制
- 测试：`SelectionNumericEditTests` 73、`OutputTransformTests` + `FileNameTemplateTests` 63、`ColorToolsTests` 120、几何/交互/工具栏/快捷键（23 条命令）/热键槽位（8 个）/引导诊断同步；`RecordingTrimExportTests` 夹具时序抖动顺带修稳；`CaptureCountdownHUD` 闭包挂载修到属性初始化之后（Release 编译）

## [1.0.32] - 2026-12-24

### 重构（减法）：长截图能力层单向化 + 测试断言统一
- **长截图只支持向下滚**：`ScrollStitch` 去掉向上/向左/向右与水平分支、`merged()`/`append()`/`appendInPlace()`/`PixelBuffer` 双入口（471 → ~280 行）；`BlockRegistration` 去掉向上接缝 `seamYLeading`/`deltaTop`、水平维度、`zncc()`/`textureScore()`/`windowStats()` 等只剩测试用/已死的公式（824 → ~700 行）；删除 app 零引用的 `LongImageStitcher` 与 `StitchOutcome`（−47 行）
- 测试侧：旧像素 API 的替身（`TestStitcher`/`StitchOutcome`/`ScrollStitch.align(PixelBuffer…)`）收进 `Tests/Support/TestBed.swift`，只供单测；删除四向/旧公式相关断言（StitchTests 等）
- **测试断言统一到 `Tests/Support/TestBed.swift`**：46 个测试文件原来各自复制 `xxxExpect/xxxExpectEqual/xxxExpectClose`（共 100+ 个私有函数）和 `xxxFailures/xxxChecks` 计数器，改成每文件 `private let tb = TestBed("文件名")` + `tb.expect(...)`；所有测试全绿（exit 0）
- 净减 **约 1100 行**（删 4740 行 / 增 3640 行，52 个文件）；剩余可继续减：`FixedBand`/`FrameChange` 的水平分支、9 个 `*Store` 的版本化快照模板

### 重构（减法·续）：FixedBand / FrameChange 也单向化
- `FixedBand.swift` 205 → 127 行：删掉水平方向列指纹（`columnLines` / `columnHashes` / `columnUniform`）、`frames:` 整帧重载、`trailingBand`（尾侧）——只留「行指纹 + 首侧吸顶栏」一条路；`FrameLineSignature` 两个 init 去掉 `includeColumns`
- `FrameChange.swift` 101 → 76 行：行指纹 / 位移估计去掉 `horizontal` 参数和 `PixelBuffer` 入口，只剩 `CanvasView` 垂直版；`LongCaptureController`、`LongCaptureSession` 调用同步简化
- 测试：删掉尾侧 / 水平侧栏 / 列指纹断言；旧像素入口（`leadingBand(frames:)` / `estimateShift(PixelBuffer)`）以测试便利扩展留在 `Tests/Support/TestBed.swift`
- 测试校验收尾：`expectBufferEqual`（PixelBuffer/CanvasBuffer 两版）、`expectRectEqual`、`expectContains` 并入 `TestBed`，删掉 3 个文件里重复的私有 helper（净 −44 行）
- 标注平移合并：拖拽（`SelectionView+AnnotationEditing`）与方向键（`SelectionView+Keyboard`）两处重复的 7 分支 switch 合成 `AnnotationGeometry.movedShape(_:delta:within:)`；删除未使用的 `PixelBuffer.makePreviewCGImage(maxSide:)`（净 −65 行）

### UI 打磨
- **首次启动引导**：权限状态在窗口重新激活时自动刷新（授权后绿点/文案即时变）；已授权时左下按钮改「屏幕录制设置」弱化文案，底部说明补「长截图自动滚动需辅助功能权限」
- **工具栏悬停说明**：首次悬停延迟 120ms 再出现，快速划过按钮不再闪；气泡已显示时切换按钮/滑块值立即更新，离开立即收起
- **录屏裁剪条**：拖动或悬停把手时，在把手上方显示该端时间气泡（`mm:ss.s`，起点/终点各自显示）；裁剪条高度 18→36 给气泡留位
- **历史截图窗口**：方向键 ←/→ 切换选中、↑/↓ 按 3 列网格跳 3 项、Delete/Backspace 删除选中；打开时把焦点放到网格，底部提示同步补快捷键
- **贴图窗口**：四角悬停显示白底深边角标；中间区域光标变抓取手型，拖动移动时变闭合手型；四角命中区不变
- **快捷键录制**：与其它槽位冲突时录制框轻抖 0.28s（±5pt 衰减），同时保留红边/红字/beep；开启「减弱动态效果」时不抖；未录制时悬停显示手型光标、录制中恢复箭头
- **录屏裁剪条播放头**：预览播放时裁剪条上显示白色细竖线（深描边），循环 / 拖动区间 / 恢复全程都跟着当前播放位置走；GIF 预览无播放头
- **缩略图通知**：底部加 2.5s 自动消失细进度条；鼠标悬停时倒计时暂停（进度条同步暂停），移出后按剩余时间继续；点击仍立即去 Finder 并关窗
- **贴图窗口**：松手后按当前鼠标位置重新判定角落角标，避免拖完缩放后角标/光标残留错位；滚轮缩放 / `[` `]` 或菜单调不透明度时底部显示 1.2s 百分比 HUD（小贴图自动缩字号）
- **录屏预览窗**：未裁剪时「恢复全程」禁用；裁剪后保存按钮变「保存裁剪…」；空格暂停/继续预览；点裁剪条轨道空白处预览跳到该时刻（裁剪中夹在保留区间内），仍可拖把手调区间
- **延时截图倒计时 HUD**：整块可点击取消（仍在热键取消路径上），提示改为「点击或再按截图热键取消」，光标手型
- **设置页保存目录**：自动保存 / 录屏保存路径标签悬停显示完整路径（`toolTip`）、右键可「复制路径」，长路径被截断也能看全
- **OCR 结果窗**：回车 = 复制全部（复制按钮为默认蓝色按钮 + tooltip 提示），Esc 仍关闭；文本内选中仍可正常操作
- **长截图自动滚动**：运行中状态行变「自动滚动中 · 已拼接 …」并带一颗绿点，按钮保持「■ 停止滚动」高亮；停止后恢复正常状态文案
- 测试计数同步：47 组、3805 项

## [1.0.31] - 2026-12-24

### 移除：美化导出
- 移除 v1.0.30 新增的「美化导出」（留白 / 圆角 / 投影 / 渐变背景）——属于后期图片编辑（PS 范围），性价比低、还要单独维护内存与渲染；删掉设置分区、`BeautifyOptions` / `ScreenshotBeautifier` / `BeautifyTests` 及文档/测试/工程引用，截图输出回到原图（复制 / 保存 / 暂存 / 通知行为与 1.0.29 一致）

### UI 打磨
- **历史截图缩略卡**：未选中行悬停时显示 accent 淡边 + 淡底（和选中态过渡更顺，提示可点/可拖）
- **设置窗口**：切换分区 / 换语言重建后表单轻微淡入（`effectiveDuration` 遵循「减弱动态效果」，关闭时直接显示）
- **录屏裁剪条**：把手悬停 / 拖动中提亮并加白色描边，更容易看清当前拖的是哪一端

## [1.0.30] - 2026-12-24

### 新增：窗口/全屏直达截图、美化导出、录屏后期裁剪、长截图自动滚动
- **全屏截图 / 窗口截图直达**：状态栏菜单「全屏截图」「窗口截图」+ 全局热键（默认 ⌥⌘F / ⌥⌘W，可在 设置 → 快捷键 改）；不进选区遮罩，直接捕获鼠标所在屏整屏 / 鼠标下最前面的可见窗口（SCK 独立窗口抓取），之后走现有确认动作链路（复制 / 保存 / 贴图 / 暂存 / 通知 / 上次选区记录一致）；窗口选目标纯逻辑 `WindowCapturePicker`，遮挡剔除复用 `SelectionSnap.visibleWindows`（`WindowCandidateProvider` 新增 `topmostWindow(at:)`）
- **美化导出**（默认关闭）：设置 → 截图 → 美化导出：开启后复制 / 保存输出的截图加留白（长边 5%，24–160px）、圆角、柔和投影、渐变 / 纯色背景（渐变蓝紫 / 渐变暖橙 / 纯深色）；纯函数 `ScreenshotBeautifier` + 版本化 `BeautifyOptionsStore`；关闭时输出与原图完全一致；贴图与长截图不做美化
- **录屏后期裁剪**：录后预览窗（自行选择保存路径模式）加双把手裁剪条（保留中段，最短 0.5 秒，实时显示区间 / 保留时长、「恢复全程」）；预览在区间内循环；保存时按区间导出（MP4 AVFoundation 重编码保留音轨 / GIF 按原帧延迟重写）后再进保存面板；未裁剪时行为与原来完全一致
- **长截图自动滚动**：长截图预览面板新增「▼ 自动滚动 / ■ 停止滚动」开关 —— 定时向选区中心发送向下滚轮 CGEvent（每 0.07s 8 行、一轮后停 0.5s 让配准追上；拼不上时自适应减速暂停，连续失败 / 到长度上限 / 对齐歧义自动停止）；**抓帧与拼接仍完全走原有抓帧循环 + `LongCaptureSession` / `ScrollStitch`，不另起一套**；点开关 / 完成 / 保存 / 取消 / 贴图立即停发；需要「辅助功能」权限，未授权只提示并引导系统设置、不发送事件（纯逻辑 `AutoScrollPlan`）
- 测试：`WindowCapturePickerTests` 23、`RecordingTrimTests` 47、`RecordingTrimExportTests` 41（真实 mp4/gif 导出校验含音轨）、`AutoScrollPlanTests` 178；快捷键槽位 7 个（HotKeyConfig / HotKeyConflict / 首次引导 / 诊断 / 设置页同步）

### UI 打磨
- **更新说明面板**：正文改圆角卡片底（去旧式 bezel 边框）、滚动条改 overlay、内边距加大；按钮区上方加分隔线
- **历史截图窗口**：空态加相册图标；左下角加统计/操作提示；缩略卡圆角 8，深浅色切换即时刷新选中边框；支持把缩略图**拖到 Finder / 其它 App**（拖出原 PNG 文件）、**双击复制**并关闭、**右键菜单**（复制到剪贴板 / 贴到屏幕 / 在 Finder 中显示 / 删除）
- **录屏控制条 / 长截图预览面板**：鼠标悬停按钮时底色提亮（开始录制、停止、各下拉/开关、✕、完成/贴图/保存）；移出即恢复
- **通知 / 设置小交互**：截图完成缩略图通知悬停整块轻微提亮 + 边框更亮、光标变手型（提示可点击去 Finder）；设置侧栏未选中行悬停显示淡胶囊底
- **OCR 精确识别中**：提示行左侧加转圈小菊花，按钮同步「识别中…」禁用；成功/失败/关窗都会停转
- **首次启动引导窗**重做：应用徽标圆角块、快捷键列表改圆角卡片 + 键帽胶囊 + 行分隔线、屏幕录制权限改状态卡片（绿/橙圆点）；窗口 460×470
- **设置窗口**：右侧每页加当前分区大标题 + 一行说明；左侧导航选中态改为内缩圆角胶囊（accent 淡底 + 细边，文字加粗），替代默认整行蓝条
- **OCR 结果浮窗**：文本区改圆角卡片底（跟随深浅色）、去掉旧式 bezel 边框，正文加 3pt 行距与更大内边距

## [1.0.29] - 2026-12-24

### 新增：高亮笔、序号标注、Shift 约束正方形
- **高亮笔**：新标注工具（工具栏 / 快捷键 **9**），按住拖动画半透明粗荧光笔线（alpha 0.35，默认黄色，粗细滑块 6–36）；可选中 / 拖动 / Delete / ⌘D，属性区独立
- **序号标注**：新标注工具（工具栏 / 快捷键 **8**），选区内点一下直接放圆形递增数字（= 现有最大号 + 1，撤销/删除后最大号跟着回退）；圆直径用滑块调（16–72），底色亮自动黑字 / 暗自动白字；可拖动移动 / 方向键微调 / 删除 / 复制
- **Shift 约束正方形**：建框时按住 Shift，拖动点按长边拉成正方形（约束在吸附之后，不破坏窗口/屏幕边吸附）；跨屏与录屏选区同样生效
- 快捷键表 `SelectionShortcuts` 增两条工具命令（8=序号、9=高亮笔，2/3 仍预留椭圆/直线）；工具栏图标 / 滑块提示 / 无障碍描述 / 叠加层包围盒 / 点击命中 / 样式持久化同步

### 修复
- **OCR「精确识别」返回空文本后无法重试**：`OCRSelectionService.refine` 空结果分支没清 `pendingAccurateTask`，再点按钮永远 await 同一个空结果；现在清掉后可重新发起
- **保存面板取消后也写入「上次选区」**：`performConfirm` 的保存分支原来在弹 NSSavePanel 之前就 recordLastSelection；改为保存成功（`promptSave` 写完文件）后才记录，取消保存不会把没确认的选区带给「重复上次选区」
- 测试：`SelectionShortcutsTests` 命令数 16→18、8/9 默认键位与预留位；`GeometryTests` 补 Shift 正方形 / 序号半径、递增号、圆命中；`SelectionSnapTests` 补 Shift 建框；`SelectionInteractionTests` 补高亮笔 / 序号命中与工具派发

## [1.0.28] - 2026-12-24

### 修复：跨屏重复选区 / 延时取消竞态 / OCR 多栏阅读顺序 / 最小贴图拖动
- **重复上次选区支持跨屏**：与原选区相交的每块屏各自整屏抓取，再按 `CrossScreenCompose.plan` 裁剪拼接（单屏仍直接裁片、逐像素一致）；跨屏选区重复时不再被截回起始屏丢掉另一半
- **延时倒计时收尾 80ms 内的取消**：倒计时走完到真正抓屏之间再按截图热键也真的取消（`sleep` 改成可取消并 catch 直接返回），不再出现「按了取消遮罩照样弹」
- **OCR 多栏文档阅读顺序**：`OCRGeometry.readingOrder` 先做两栏检测（所有行都不跨过的竖向宽栏缝、左右各 ≥4 行、两边行宽都参差）→ 先读完左栏再读右栏；表格（一侧单元格等宽）与短片段仍按行读，单栏行为不变
- **最小尺寸贴图可拖动**：贴图角落命中区按短边 1/4 收窄（32pt 最小贴图四角各 8pt，中间留 16pt 可拖动移动）
- 测试：`OCRTests` 补两栏文章 / 表格按行 / 短片段不拆栏（106 项）

## [1.0.27] - 2026-12-23

### 修复：几处判定误判（选窗顺序 / 小选区拖不动 / 长截图固定条带）
- **单击选窗改按窗口前后顺序**：`SelectionSnap.topmostWindow` 取「front → back 第一个包含该点的窗口」（不再按面积最小）——前面大窗盖住小窗时，点在大窗上不会再选中后面被遮住的小窗；悬停高亮 / 单击整窗同步生效
- **小 / 细长选区能拖动移动了**：`SelectionGeometry.hitTest` 手柄容差从固定 8pt 改为 `min(8, 短边 / 4)`（`AnnotationGeometry.rectHandle` 小标注方框同样处理）——宽或高 ≤16pt 的选区 / 小标注中心不再全被手柄带吃掉，内部可拖动、角落仍可拉伸
- **长截图固定条带**：
  - 纯色空白行（整行同一 RGB）不再算固定条带内容（`FrameLineSignature` 新增 `rowUniform` / `columnUniform`）：整段纯空白页边距返回 0；空白 + 真内容混在一起的条带仍按条带算
  - `LongCaptureSession.band(for:)`：滚动中连续 3 帧检测不到固定条带 → 清零旧高度（条带消失 / 滚到没有吸顶栏的段落不再一直跳过顶部）；条带变矮跟着更新；没在滚（重复帧）不误清
  - 固定条带一帧只检测一次（`append` 接已算好的 `bandLines`，不再一次未命中被记两次）
- 测试：`SelectionSnapTests` 70 项（选窗前后顺序）；`GeometryTests` 补细长 / 小选区与小标注手柄；`LongCaptureCaptureTests` 95 项（纯空白条带 / 混合条带 / 停住不误清 / 消失清零 / 变矮更新）

## [1.0.26] - 2026-12-23

### 修复：窗口吸附误吸（远处窗口的边 / 被遮挡的窗口 / 建框起点被拽走）
- **候选边带有效范围**：`SelectionSnap.Line` = 坐标 + 跨度，吸附只在「这条边垂向确实挨着光标 / 选区」时生效——窗口边不再当无限延长线用，屏幕上离得远的窗口不再把选区拽过去
- **候选窗口遮挡剔除**：`WindowCandidateProvider` 按 `CGWindowList` 前→后顺序交给 `SelectionSnap.visibleWindows` 扣掉被前景不透明窗口完全盖住的窗口（半透明 / 淡出中的不算遮挡，同 bounds 叠层只留最前面）——不再吸附到看不见的窗口边，悬停高亮 / 单击整窗选区也不会选到被盖住的隐藏窗口
- **建框起点不吸附**：按下位置保持原样，只吸拖动点（想贴着窗口边留边距起手不会再被拽到边上）
- **吸附阈值 8pt → 6pt**；按住 **Option** 拖动临时关闭吸附（参考线同步隐藏）
- 吸附参考线同样要求候选边与选区垂向跨度有交叠；拉伸的边中点手柄跨度按 base 矩形算（鼠标纵坐标漂了也不影响）
- `SelectionSnapTests` 扩到 69 项（远处窗口不吸 / 起点不吸 / 遮挡剔除 / base 跨度）

## [1.0.25] - 2026-12-23

### 优化：长截图配准再提速（连续滚动 150 帧实测每帧 ~10.9ms → ~8.2ms）
- `baseField`（画布尾部降采样）跨帧增量维护：上一帧成功追加 n 行 → 新 baseField = 旧 baseField 上移 n 行 + 上一帧 frameField 末尾 n 行（滚动方向 1:1 不降采样，逐位精确）——每帧省掉一次整幅画布降采样；没动 / 失败的帧直接复用缓存
- `sampledMeanDiff` 排序抽查 128 行 → 64 行（只用于候选排序，最终仍由全分辨率 `regionCost` 复核）
- 位移提示的块搜索窗口半径 96 → 64 行（没命中照旧回退完整搜索，结论不变）
- 剪贴板复制时 PNG / TIFF 两份编码并行（长图 1830×10981：各 ~300ms → 并行合计 ~330ms）

## [1.0.24] - 2026-12-23

### 优化：长截图 Context 构建再砍半（整帧管线 ~13ms → ~8.7ms）
- 候选块纹理分改用「baseField 梯度积分图」O(1) 查：原来 1700+ 个候选块 × 512 格逐格扫描 ≈ 90 万次；现在整张图建一次积分图（约 24.5 万格），每块 4 次查表
- `values` / 均值 / 方差只为最终选中的 ≤32 块才计算（原来每个纹理达标的候选位置都算一遍并各自建 512 元素的数组）
- 实测（1920×1024）：`Context init` 8.7ms → **4.5ms**；`ScrollStitch.align` 带位移提示快路径 12.6ms → **8.4ms**；整帧管线 48ms → **~8.7ms**（≈5.5×）

## [1.0.23] - 2026-12-23

### 新增功能
- **延时截图**：状态栏菜单 / 设置 → 截图可选 关闭 / 3 / 5 / 10 秒；截图前显示不抢焦点的倒计时浮窗，期间再按一次截图热键取消；`CaptureDelay` 版本化 JSON 快照（损坏 / 越界回退关闭）
- **重复上次选区**：记录上一次确认 / 保存 / OCR 的选区（屏幕 displayID + 全局矩形，`LastCaptureSelectionStore`），菜单「重复上次选区」直接按原位再截一次（不进遮罩，走当前默认保存行为）
- **二维码 / 条形码识别**：OCR 子进程顺带跑 `VNDetectBarcodesRequest`（本地离线），`OCRBarcode` 结果模型 + helper 响应扩展；结果浮窗把条码内容放最前、标题标「二维码 / 条码」，http(s) 链接显示「打开链接」按钮
- **标注删除 / 复制**：选中标注后 `Delete / Backspace` 删除、`⌘D` 复制（右下偏移 12pt 并保持选中），都进撤销/重做历史
- `ConfigRobustnessTests` 补 CaptureDelay / LastCaptureSelectionStore 断言；`OCRTests` 补条码模型与 helper 协议断言

### 清理：去掉自用 / 开发向说明
- 移除 App 内过时的「更新后重新授权屏幕录制」提示（`PostUpdateScreenPermissionNotice` + markPending + 启动检查 + 测试）——Apple Development 签名后 TCC 授权已跨更新保留
- 更新失败手动打开提示去掉「未签名 App」措辞
- `docs/USAGE.md` 去掉环境/ Xcode DerivedData / ad-hoc 调试版自签名说明；`docs/FEATURES.md` 删掉过时「未支持」清单、调试构建 TCC 提示与麦克风 QA 备注；`docs/SANDBOX.md`「自用用户」改「从旧版本升级」；`docs/RELEASE.md` 重写用户安装说明；`README.md` 去掉开发环境行

## [1.0.22] - 2026-12-23

### 优化：长截图每帧处理 ~48ms → ~13ms（实测 1920×1024 帧、Swift -O）
- `DHash` 改每格抽样（9×8 格内各抽 ≤4×4 点）：7.2ms → 亚毫秒，判定语义不变（同帧稳定 / 滚动后非静止 / 光标闪烁仍算静止）
- 配准接「位移提示」：复用 `FrameChangeProbe` 的 0.26ms 位移估计，块级预检先在提示 ±96 行里搜；照样走块投票 + 全分辨率复核，**没命中自动退回完整窄带 / 全图兜底（结论不变，只是快路径短）**
- `Context.search` 的 ZNCC 热循环内联 + 裸指针（每帧几百万次乘加去边界检查）；「第二峰」只保留可能达标的峰
- `regionCost` 加坏行上限早停（sameCost 限 1 行、候选复核限容差）——错候选不再扫完整个重叠段
- `downsampleGray` 垂直方向改顺序读指针、积分图改裸指针；Context 大数组用 `RegistrationScratch` 复用（每帧不再 malloc/free ~6MB）
- 实测 `ScrollStitch.align`：无提示 40.5ms → 36.5ms；带位移提示快路径 **12.6ms**；`LongCaptureSessionTests` 加 hint 猜对 / 猜错回退 / scratch 复用断言

## [1.0.21] - 2026-12-23

### 优化：长截图帧缓冲改 mmap 复用 + 只支持向下滚动；ScreenSnapshot / 保存编码也省堆缓冲
- 长截图抓帧不再每帧 `PixelBuffer(cgImage:)` 分配 10MB Swift 数组：改用两块轮换复用的 mmap 帧缓冲（`CanvasBuffer.replace(with:)`），配准/块级预检/dHash/位移估计/固定条带指纹都改吃 `CanvasView` 只读视图（零拷贝）；`Malloc Large (empty)` 的高水位和每帧分配掉下来
- 长截图**只支持向下滚动**：`LongCaptureSession` 只尝试 `.down`、删除向上/向左/向右的整幅重建分支，界面提示与文档同步说明；底层 `ScrollStitch`/`LongImageStitcher` 算法保留四向能力供单测（App 不再暴露）
- `ScreenSnapshot` 改 mmap 存储：预览图像素直接画进已 unlink 的临时映射（CGImage 零拷贝指过去），分块 PNG 写临时文件后只读映射、按需从映射切片解码；遮罩期间不再在堆上常驻预览图 + 压缩分块，关遮罩即释放映射
- 保存 / 暂存编码改 ImageIO 直写文件：`ScreenshotOutput.write` 与 `ShelfStore.add(image:)` 用 `CGImageDestinationCreateWithURL` 写临时文件再原子替换，不再把整张 PNG 先编码进内存 `Data`（写入失败仍区分 encodeFailed / writeFailed）
- `CanvasBufferTests` 补 `replace(with: CGImage)` / 视图版 `append` / `appendDown` 断言

### 改进：更新说明支持跨版本 + 原生滚动面板
- appcast.json 新增 `history`（`make-release.sh` 从 CHANGELOG.md 摘出全部已发布版本说明）；客户端 `UpdateFeed.notesSince(currentVersion:)` 把「当前版本之后到目标版本」之间所有版本的说明按新→旧列出（老 appcast 无 history 时退回只显示最新 `notes`）
- 发现新版本弹窗从 NSAlert 纯文本改为固定尺寸面板 `UpdateNotesPanel`（520×430，不随内容伸缩）：可滚动 NSTextView 正文 + 标题 / 「当前版本 → 目标版本（含 N 个版本说明）」/ 按钮（下载并安装 · 打开发布页 · 稍后），关窗 = 稍后
- `UpdateNotesFormatter`：CHANGELOG 风格 markdown-lite（`###` 小标题 / `-` 列表 / `**加粗**` / `` `代码` ``）→ NSAttributedString，系统字体颜色自动适配深浅色
- `UpdateTests` +20 项断言（history 解析 / 跨版本过滤 / 缺目标版补 notes / 排版不残留标记）

### 修复 / 优化：最近截图菜单不再常驻整张原图 + 大文件读取改内存映射
- 最近截图菜单原来对每条暂存 `store.image(for:)` 解码整张原图再包成 NSImage，菜单项会一直持有完整 CGImage（最多 10 张 4K/长图）；改为 `ShelfStore.thumbnail(for:maxPixel:)` 用 ImageIO 直接出 72px 缩略图，历史窗口网格复用同一接口
- 更新包 SHA-256 校验、录屏复制到剪贴板读取文件改用 `Data(contentsOf:options:.mappedIfSafe)` 内存映射，不整块拷进堆
- `ShelfStoreTests` +3 项（缩略图有效 / 最长边 ≤ maxPixel / maxPixel 0 → nil）

## [1.0.20] - 2026-12-23

### 修复：长截图偶发把选区边框蓝线采进画面
- 根因：`waitUntilOverlaysOnScreen` 等的是 CGWindowList，而 `ScreenRegionCapturer` 建 `SCContentFilter` 用的 `SCShareableContent` 窗口清单可能还没同步到刚创建的遮罩/预览面板 → 该轮排除漏了它，且 `prepared` 整轮缓存沿用
- 防护 1：建 filter 前等显式排除的自家窗口都出现在 `SCShareableContent.windows` 里（16ms 重试、上限 0.3s）
- 防护 2：首帧到手后抽检选区四边最外 2px 的「自家边框蓝」像素，任一边命中 ≥60% → 丢帧、重建 filter 重抓一次（每会话只检一次）
- `LongCaptureCaptureTests` +2 项断言（纯色不误判 / 顶边蓝线判命中）

### 优化：几处可主动释放的图像 / 缓存内存
- 缩略通知：通知窗只持有最长边 ≤ 320px 的缩略图，不再让整张 4K 截图 / 长图在通知显示期间被按住约 3 秒
- 历史截图窗口：关闭时清空缩略图缓存（最多 30 张 480px；控制器保留复用，之前关闭后也一直留着）
- OCR 降级窗口：点「精确识别」成功后立刻释放备用裁剪图 / 选项（之前等到结果窗关闭才释放）
- 长截图结束：`finish()` 改为在 workQueue 上同步清掉 CanvasBuffer / 上一帧 / 预览缓存（之前 async + weak self，控制器先释放时会被跳过或延迟）
- 复制到剪贴板后顺便复用刚编码出的 PNG 直接写暂存，复制一次不再整幅 PNG 编码两遍（`ScreenshotOutput.copyToPasteboard` 返回 PNG、`ShelfStore.add(pngData:...)`）
- 关遮罩时顺手清掉 SelectionView 的全部回调、`ScreenSnapshot` 已解码方块缓存并 `makeFirstResponder(nil)`，让整屏快照 / 预览图更快释放
- 长截图保存面板打开期间（暂停抓帧）先放掉上一帧、预览缩略图；结果浮窗 / 通知窗关闭时立刻清空文本、缩略图引用

## [1.0.19] - 2026-12-23

### 修复：长截图左侧预览变糊（细长画布的缩略图被压成几十像素宽再拉满视口）
- 根因：预览缩略图按「最长边 512」压缩，长图高度远大于宽度 → 缩略图只有几十像素宽，绘制时被拉满 240pt 视口（2x 屏 = 480px），糊成一片
- 改为按面板视口实际像素尺寸出图（视口宽 × 屏幕缩放）：画布比视口高时只输出底部视口高那一段（贴底显示最新拼上的内容），矮时输出整张比例缩略；不拷整幅画布，内存仍约 1MB
- `CanvasBuffer.makePreviewCGImage(pixelWidth:viewportAspect:)`；`CanvasBufferTests` 补 5 项断言（宽度不再被最长边压窄 / 高度封顶 / 底部切片取最新内容 / 矮画布不裁）

## [1.0.18] - 2026-12-23

### 优化：OCR 改子进程隔离（Vision 模型不再常驻主进程）
- 背景：首次 OCR 后 Vision/CoreML/Espresso 把 OCR 模型加载进进程（实测常驻 +40~60MB，无 API 可释放，等待/autoreleasepool 都不降）
- `VisionOCRRecognizer` 改为写临时 PNG + 请求 JSON，再拉起自己（隐藏参数 `--ocr-helper`，`main.swift` 在 `NSApplication` 之前拦截）跑 Vision，stdout 回传 JSON；子进程退出即把模型内存一起带走
- 任务取消会 terminate 子进程；一次性工作目录用完即删；`OCRHelper` 请求/响应编解码 + `OCRTests` 新增 12 项断言
- 实测端到端：识别 17 行、0.32s（含拉起），父进程 footprint 2.8 → 5.0MB（改前同进程直跑 +58MB）

### 优化：长截图固定条带检测改按行/列指纹，不再保留多帧整图
- `LongCaptureSession` 原来把最近 4 帧完整 `PixelBuffer`（每帧几 MB~几十 MB）留在检测窗口；改成只存每帧逐行/逐列 64 位哈希指纹（`FrameLineSignature`，每帧几十 KB）
- 固定条带判定规则不变（同一位置多帧逐像素一致 + 后面内容在变）；`FixedBandDetector` 新增指纹入口，整帧版内部转指纹走同一套逻辑
- 长截图期间常驻的完整帧只剩控制器手里「上一帧」（去重 / 位移探测用）+ 画布（mmap）；`LongCaptureCaptureTests` +5 项断言

### 优化：长截图画布改 mmap 临时文件（内存再降一截）
- 新增 `CanvasBuffer`：画布像素放临时文件 mmap（`ftruncate` 到上限的稀疏文件、建完立即 `unlink`），默认后端；`mmap`/写盘失败或 `TSHOT_CANVAS_RAM=1` 自动退回内存后端
- 算法层（`ScrollStitch` / `BlockRegistration`）改读只读视图 `CanvasView`（零拷贝，不再只认 `PixelBuffer`）；非向下方向保留旧的整块重建路径
- 实测（模拟 1200×1600 选区滚 200 步）：峰值 footprint 228 → 120MB；单测 48MB 画布内容 footprint 增量 +0.3MB（内存后端对比 +47MB）
- `currentCanvasImage()` 改在 workQueue 内同步取图（CGImage provider retain 画布，`finish()` 后仍可安全编码读取）

## [1.0.17] - 2026-12-23

### 优化：长截图内存占用
- 向下滚动改为就地追加画布（不再每帧重拷整幅）+ 预览改 512 缩略图 + 结束立即释放大缓冲
- CGImage 零拷贝（不再 Data(pixels) 整幅复制）、抓帧缓冲免清零
- 移除实测无效的 `malloc_zone_pressure_relief` 调用（基准返回 0MB、footprint 不降）

### 新增：精确档首次响应超时自动降级（先出快速结果 +「精确识别」按钮）
- 精确档等了 3 秒还没结果（首次识别要等系统一次性模型编译，实测几十秒）→ 自动先用快速档出结果：浮窗标题标「识别结果（快速档）」，按钮条上方提示「已使用快速识别；需要更精准可点「精确识别」」
- 复制按钮左边新增「精确识别」按钮：点击复用后台继续跑的精确档任务（失败过则重新发起），完成后替换文本、标题去掉「快速档」、收起提示与按钮；失败保留快速结果并提示原因（可再点重试）
- 新增 `OCRFirstResponsePolicy`（纯逻辑）：`fallbackDelay = 3` 秒、只有精确档走降级；`OCRTests` +3 项

### 修复：OCR「正在识别文字…」进度提示被截图遮罩盖住
- 根因：`OCRProgressHUD` 先设了 `level = screenSaver + 1`，随后又设 `isFloatingPanel = true`——后者会把 window level 改写回 `floating(3)`，反而掉到遮罩（`screenSaver=1000`）下面
- 调整为先设 `isFloatingPanel`、最后设 `level`；同类顺序问题一并修正：长截图预览面板（`LongCapturePreviewPanel`）、缩略通知面板（`ThumbnailNotificationPanel`）、录屏输出提示面板（`RecordingOutputToastPanel`）

### 移除：OCR 引擎启动后台预热
- 实测启动预热后，第一次按 OCR 仍然很慢（预热没带来可感知的收益，还白占启动后台 CPU / 内存）
- 删除 `OCRService.warmUp` / `warmUpIfNeeded` / `OCRWarmUpPolicy`、`OCRRecognizing.warmUp`、`VisionOCRRecognizer` 预热实现与 `AppDelegate` 启动延迟调用；`OCRTests` 去掉预热策略 6 项断言

## [1.0.16] - 2026-12-23

### 测试版：验证证书签名后「屏幕录制」授权跨更新保留
- 仅升版本号（无功能改动，继承 1.0.15）
- 用途：1.0.15（Apple Development 签名）重新授权之后，升到 1.0.16 看「屏幕录制」授权是否还保持、不再弹重新授权

## [1.0.15] - 2026-12-23

### 签名换成 Apple Development 证书：更新后「屏幕录制」授权跨版本保留
- 发布包改用个人团队 `47P7D42GZW` 的 `Apple Development` 证书签名（之前是 ad-hoc：每次构建 cdhash 变，TCC 对不上 → 每次更新都要删掉重新授权）
- 证书签名的 designated requirement 是「identifier + 证书」，换版本重建后仍然有效 → 以后更新不用再反复重新授权
- ⚠️ 从 ad-hoc 版切到证书签名的第一版，装上后要重新授权一次「屏幕录制」（系统把它当新 App 一次），之后更新不会再掉
- `scripts/make-release.sh` 默认改用证书签名（`TSHOT_ADHOC=1` 可退回 ad-hoc）

## [1.0.14] - 2026-12-23

### 长截图配准升级：块级 ZNCC 预检 + 全图兜底 + 全分辨率逐行复核
- 新增 `BlockRegistration`（`Capabilities/LongCapture/BlockRegistration.swift`，纯逻辑）：
  - 候选块几何校验（整块必须完全落在候选带内、不跨界/不碰底边）+ 梯度纹理筛选（纯色/无特征块直接剔除）
  - 顶部窄带 ZNCC 预检：`deltaBottom = frameLines - baseBlockTop`，`seamY = nextBlockTop + deltaBottom`；过滤置信不足、横向偏移超 `StitchConfig.maxCrossAxisShiftPx`、存在接近双峰
  - 接缝按位移投票（允许 ±1 像素量化误差）：有效块数不足、票数分散、成员离散或双峰 → 存疑
  - 存疑/预检失败 → 取消顶部范围限制，整帧多模板兜底匹配，再做同一套复核
  - 滚动方向 1:1 全分辨率、只沿横向灰度块平均，暗色细文字行不会因沿滚动方向降采样跨格丢失
- `ScrollStitch` 接入块级配准：预检/兜底结果都必须经过全分辨率逐行色差 + 坏行占比复核（`regionCost`，`maxMeanDiff` / `lineTolerance` / `badLineRatioLimit`）才落入画布；支持横向小偏移 `crossShift` 的复核与拼接补偿
- 新增 `StitchFailure.ambiguous`：双峰/多解时画布保持原样，`LongCaptureSession.hasAlignmentRisk` 标记风险并在预览提示「对齐存在风险」；不自动结束，破掉周期后下一帧可正常恢复拼接
- 新增 `DHash`（9×8 差分哈希 + 汉明距离）：仅用于近似静止帧（光标闪烁等）的空闲跳过与放慢抓帧，不触发长截图自动结束
- 保留 v1.0.13 的固定条带检测、四向自动识别、失败不破坏画布、蓝线/浮窗排除与首帧一致性修复
- 新增 `BlockRegistrationTests` 57 项（`ds=2` 量化精修、暗色稀疏页、全图兜底、dx 过滤、吸顶栏、周期内容歧义与恢复）；`StitchTests` 46 → 51；全量 42 组 / 3301 项断言
- 版本 1.0.13 → 1.0.14（build 15）

## [1.0.13] - 2026-12-23

### 修复：长截图重复拼接 / 文字被拦腰截断（回滚 v1.0.12 模板匹配方案）
- 根因：v1.0.12 的 `TemplateMatcher` / `LongCaptureOverlap` 用整块亮度平均绝对差当相似度；暗色 UI 页面 90% 以上是近黑背景，把错位差异稀释到 0.89~0.91（阈值 0.90 / 0.85），错误位移照样通过 probe / confirm / overlap 校验，导致大段内容重复、接缝处文字被横向切断
- 实测同一张暗色长页面：真实位移逐行配准色差 0、坏行 0%；错位 24~1200 行平均色差 23~26（阈值 8）、坏行占比 43%~48%（阈值 2%）→ 回滚长截图核心到 v1.0.11 的逐行配准方案（SCScreenshotManager 选区定时抓帧 + `CapturePacer` + `FixedBandDetector` + `LongCaptureSession`/`ScrollStitch`）
- 删除 v1.0.12 新增的 `TemplateMatch.swift` / `DHash.swift` / `LongCaptureSampler.swift` 与 `TemplateMatchTests`（117 项断言）
- 保留并加强蓝线修复：overlay/预览面板 `sharingType = .none`、边框/压暗外移选区外；启动抓帧前等浮窗上屏并把 `NSWindow.windowNumber` 显式传给 `ScreenRegionCapturer`（与 CGWindowList PID、bundleID 取并集，贴图窗除外）；保存面板关闭后等浮窗重新上屏再恢复抓帧，首帧基准与后续帧遮罩状态一致
- 新增暗色稀疏文字页回归断言 9 项（`LongCaptureCaptureTests` 65 → 74）：连续 96/118/116/120 行滚动逐像素一致、无重复无吞行，无重叠跳屏判失败不硬拼
- 版本 1.0.12 → 1.0.13（build 14）

## [1.0.12] - 2026-12-23

### 长截图方案调整：录屏流采样 + dHash + 原生模板匹配 + 定时拼接
- 新增 `TemplateMatcher`（`Capabilities/LongCapture/TemplateMatch.swift`，纯逻辑原生实现）：亮度化 + 抽样粗搜 + 局部细搜，输出 `(x, y, score)`；`LongCaptureCrop.crop` 小工具
- 新增 `DHash`（`DHash.swift`）：9×8 块均值差分哈希（64 位）+ 汉明距离 → 判「采样图是否静止没变」
- 新增 `LongCaptureTuning` / `LongCaptureShiftFinder` / `LongCaptureSampler` / `LongCaptureAssembler`（`LongCaptureSampler.swift`）：
  - 采样：第一帧基准；之后每 `sampleEveryFrames`（默认 2）帧取 1 帧先 dHash 对比（没变 → 丢弃）→ 变了用基准底部 `probeCount`（3）个小选区到当前图上面 `searchBandFraction`（15%，可配）模板匹配 → 最高分再用基准底部整块（`confirmBandFraction` 15%）确认 → 通过则当前帧晋升新基准（旧基准保留）；变了但模板没中 → 保留为 pending 临时帧（不晋升基准，后续新 rejected 或晋升帧会替换它）
  - 定时拼接：每 `stitchInterval`（0.8s，可配）读保留的采样图与 pending 临时帧，只拼新样本；晋升样本直接复用采样阶段缓存的位移（`sampleShifts`，不重复做局部模板匹配）；pending 走全区模板匹配，相对画布最底部的帧（可能是上一张 pending）算位移并把底部新增行接进画布，新 pending 继续往后拼，晋升帧到来时按稳定画布对齐并清掉 pending；模板匹配坐标缓存在 `matchedYBySample`；采样图没变不重拼；`maxLength` 封顶
  - 新增 `LongCaptureOverlap` 重叠区一致性校验：首帧→第二帧及后续每对样本 / pending 追加前校验 `base[shiftY..<H]` 与 `current[0..<H-shiftY]`，通过才只追加新增行，失败不追加，防止重复/错位拼接
- `LongCaptureController` 改用 SCStream 录屏流采样（`ScreenCaptureKitStream`）+ 定时拼接，替换原来的 SCScreenshotManager 轮询抓帧（`CapturePacer`/`FrameChangeProbe`/`LongCaptureSession` 不再被长截图使用）
- 首帧基准一致性：启动采集前等待选区边框/左侧预览浮窗在窗口服务器上屏并 `displayIfNeeded`，再把浮窗 `NSWindow.windowNumber` 显式传给录屏流；整段长截图只用一条 `SCStream` / 同一份采集配置，保存面板恢复时也先等浮窗重新上屏再解除暂停，避免首帧不带边、后续帧带边的状态差异
- 新增 `TemplateMatchTests` 117 项

### 修复：长截图结果混入 tShot 自身的蓝色选区边框
- 根因：长截图选区边框遮罩是 `.screenSaver` 层级的透明 overlay，ScreenCaptureKit 排自家窗口时漏掉它，边框边缘被逐帧采进画面，拼完变成两侧竖蓝线 + 每帧底部接缝处的横蓝线
- 修复（多层兜底）：
  - 选区边框整圈画到**选区之外**（内沿距选区 1pt），压暗镂空同步外扩 1pt（`LongCaptureOverlayGeometry`）：即使 overlay 被采进画面，选区内部像素也完全不受影响
  - overlay 与预览面板窗口 `sharingType = .none`，禁止被屏幕采集读取
  - 排除自家窗口三路取并集：显式浮窗 `NSWindow.windowNumber` + `CGWindowList` 按 PID 列出所有在屏窗口（覆盖 `.screenSaver` 无边框透明窗）+ `bundleID` 兜底；`ScreenCaptureKitStream` 优先按整个自家 App 排除，找不到再按窗口号排除
- `LongCapturePreviewLayoutTests` 88 项（含悬浮遮罩几何断言 16 项、自家窗口排除策略 8 项）

## [1.0.11] - 2026-12-23

### 修复：更新后弹「应用程序“tShot”无法打开 (-47)」
- 根因：更新时旧实例是从 AppTranslocation 只读副本跑的（挂载点还被自己占着）；新版本带 quarantine，LaunchServices 启动它时要重新 translocation，会先卸载旧挂载点 → `EBUSY(16)` → `LAUNCH: translocate failed` → -47
- 新增 `UpdateInstall.relaunchPlan(runningApp:)`：当前实例在 AppTranslocation → 用 `/bin/sh -c "sleep 2; /usr/bin/open …"` 起子进程延迟打开新版本，自己先退出把挂载点腾出来；当前实例在 /Applications → 照旧直接 `NSWorkspace.openApplication`
- `UpdateTests` +2 项

## [1.0.10] - 2026-12-22

### ⚠️ 更新后要重新授权「屏幕录制」
ad-hoc 签名每次构建 cdhash 都变，macOS 会把新版本当成一个新的 App，旧的「屏幕录制」授权就失效了（系统设置里的开关看起来还亮着，但其实没生效）。更新后请到 **系统设置 → 隐私与安全性 → 屏幕录制**：把 tShot 从列表里**删掉（点「−」）**，再点「**+**」把「应用程序」里的 tShot **重新加进去**。

### 修复：更新后「明明已授权还弹屏幕录制授权 + 遮罩照出现」三处
- 根因不是权限判断逻辑：ad-hoc 签名每次构建 cdhash 都变，更新后 TCC 记录对不上新二进制（`Failed to match existing code requirement ... kTCCServiceScreenCapture`），系统会重新要授权；而此时旧实例还活着还能出遮罩 —— 两套实例并存
- **quarantine 清不掉不再假装清掉**：实测 App Sandbox 里 `removexattr` 一律返回 EPERM（连本容器文件也不行），`stripQuarantine` 改为返回「还剩多少个文件带 quarantine」并写日志；`relaunch` 改为轮询等新实例（带 quarantine 等 120 秒、否则 5 秒），不再 1.5 秒就判失败
- **单实例保护**：`UpdateInstall.otherInstancePIDs(ourPID:bundleIdentifier:running:)`；`AppDelegate.applicationDidFinishLaunching` 启动时把同 bundle id 的旧实例 `terminate()`（1 秒不退再 `forceTerminate()`）
- **更新后重授权说明**：新增 `PostUpdateScreenPermissionNotice`（Domain，纯逻辑）；更新装完重启前记标记，新版本启动时若屏幕录制未授权就弹一次说明（教用户去系统设置把 tShot 删掉再重新加进去）；截图 / 录屏的权限提示补上同样一句
- `UpdateTests` +7 项、`LaunchGuideDiagnosticsTests` +5 项

### 修复：长截图「拼不上 / 拼歪」
- 配准逐行判定（`ScrollStitch.regionCost`：`lineTolerance` + `badLineRatioLimit`）：页面大片空白时整块平均差会被稀释，错位候选也能混过去、还会把「滚了」误判成「没动」→ 现在逐行比，错位整块文字会超标被拒
- 新增「快速对比画面变化」`FrameChangeProbe`（行指纹估位移，不精算）：每帧估出移动了几条线
- 采样间隔按实测速度自适应（`CapturePacer.interval(forShiftFraction:elapsed:)`）：目标每帧移动约 1/4 帧长（留 3/4 重叠找分界点）——滚快就密、滚慢就疏，中庸
- `StitchTests` +5 项（空白页滚 30/60 行不误判、累加拼完逐像素一致）、`LongCaptureCaptureTests` +17 项（速度自适应间隔、指纹位移估计）

## [1.0.8] - 2026-12-22

### 修复：自动更新装完后重启被 Gatekeeper 拦下（新进程没起来，旧进程已退出）
- 现象：更新装完、旧进程退出，但新版本第一次启动被 Gatekeeper 拦下（未签名 App 替换 bundle 后系统会重新打 quarantine），用户看到「打不开」或又被拉到只读的 App Translocation 路径
- `installAndRelaunch`：装完新 App 后**再清一次 quarantine**（`UpdateInstall.stripQuarantine(from: result.appURL)`），别让系统重新打的隔离属性带进首次启动
- `UpdateInstall.isRelaunched(ourPID:bundleIdentifier:running:)`：重启后隔 1.5 秒查进程列表，确认真的有同 bundle id 的新进程起来了才退出旧进程；没起来就留在旧进程里弹「新版本已安装 / 请到应用程序里打开 tShot」提示，不静默消失
- `UpdateTests` +4 项（只有自己一个进程 → 没起来 / 有另一个同 id 进程 → 起来了 / 只有别的 App → 没起来 / bundle id 为空 → 不算成功）

## [1.0.7] - 2026-12-22

### 修复：从下载目录直接打开（App Translocation）时自动更新失败「准备更新文件失败」
- 根因：从下载目录 / 磁盘映像直接双击带隔离属性的 App，系统会把它挂到只读的 `/private/var/folders/.../AppTranslocation/<uuid>/d/tShot.app`；自动更新往这个只读路径的同目录里建暂存目录直接失败 → 弹「准备更新文件失败（磁盘空间不足？）」
- 新增 `UpdateInstall.isTranslocated(_:)`（路径带 `/AppTranslocation/`）与 `UpdateInstall.installTarget(runningApp:applicationsFolder:)`：移植副本不能原位替换时，改为装到「应用程序」里的同名 App（存在且 bundle id 一致）；找不到就退回手动安装并说明原因（原来只说「磁盘空间不足？」）
- 下载解压完立刻删掉 URLSession 的临时 zip（`CFNetworkDownload_*.tmp`）；启动清理顺手清掉 60 秒前的这类残留（之前会一直攒在容器 tmp 里）
- `UpdateTests` +7 项（移植路径识别 / 普通路径原位替换 / 移植副本改装到应用程序 / 无同名 App → nil / bundle id 不一致 → nil / 下载残留清理）

## [1.0.6] - 2026-12-22

### 修复：拒绝屏幕录制权限后，每次按热键都重复弹系统授权弹窗
- 根因：`CaptureFlowController` / `RecordingFlowController` 每次入口都无条件调 `CGRequestScreenCaptureAccess()`；macOS 15+ 下用户点过「拒绝」后再调它还会重新弹系统弹窗，于是拒绝后每按一次截图 / 录屏热键就弹一次
- 新增 `ScreenPermissionPromptPolicy`（Domain，纯逻辑）：`tShot.screenPermission.requested.v1` 记「已经请求过系统授权」，同一状态下只允许弹一次系统弹窗；授权成功后清标记（权限被关掉还能再弹一次）
- `ScreenPermission` 增加 `shouldRequest` / `noteGranted()`；截图、录屏两条入口改为「没请求过才调 `request()`，之后只弹自家提示」
- `LaunchGuideDiagnosticsTests` +6 项（首次允许弹 / 已授权不弹 / 拒绝后不再弹 / 授权清标记 / 清标记后可再弹 / 键名带版本后缀）

### 优化：放大镜取色时提示「按 C 复制」

- 放大镜信息行（坐标 + hex）后面追加一条浅色提示「按 C 复制」（英文 `Press C to copy`，键位跟随「复制光标处颜色」的当前绑定）；录制选区时该快捷键被屏蔽，不显示提示
- 面板宽度按新文案自适应（沿用 `ColorMagnifier.panelSize(infoWidth:)`）

### 优化：设置窗口加「检查更新」入口；遮罩窗口收尾统一

- 设置 → 通用 新增「更新」分区：显示当前版本（如 `1.0.5 (6)`）+「检查更新…」按钮（与状态栏菜单同一入口，强制检查）
- `RecordingFlowController.closeMaskWindows()` 关闭遮罩后补 `contentView = nil`（与截图流程一致）；`LongCaptureController.finish()` 长截图收尾从 `orderOut` 改为 `close()` + 断开 `contentView`

### 优化：OCR 引擎启动后台预热，砍掉首次「精确」识别的约 29 秒冷启动
- 根因：Vision 精确识别首次会触发系统一次性的 ANE 模型编译（缓存在 `~/Library/Caches/com.apple.e5rt.e5bundlecache`，按系统 build 存放），新系统上第一次实测 ~29 秒；编译完之后同进程热识别 ~100ms
- `OCRRecognizing` 增加 `warmUp(options:)`（默认空操作）；`VisionOCRRecognizer` 实现：用 CoreGraphics/CoreText 画一张 320×96 中英文小图跑一次精确识别，提前加载模型
- `OCRWarmUpPolicy`（纯逻辑）：按系统 build 在 UserDefaults（`tShot.ocr.warmUpBuild`）记标记，同一个系统 build 只预热一次；换系统版本才重新预热
- `OCRService.warmUpIfNeeded()`：App 启动后延迟 3 秒在 `.utility` 后台队列跑，失败静默、不阻塞启动；预热完模型常驻约 +70MB，空闲时不占 CPU
- `OCRTests` +5 项（预热标记：没预热过要预热 / 同 build 不重复 / 换 build 重新预热 / 存的标记值 / OS build 标识非空）

## [1.0.4] - 2026-12-22

### 修复：工具栏悬停时整条工具栏「飘动 / 变形」
- 悬停气泡改走独立图层 `tooltipLayer`，不再计入工具栏那块叠加层位图的包围盒：换悬停按钮只重画气泡自己那一小块，工具栏位图的 frame 不再跟着变
- `syncSelectionLayers()` 用 `CATransaction.setDisableActions(true)` 关掉隐式动画：叠加层 frame / contents 更新即时生效，不再做过渡动画把工具栏「滑」走
- 离屏位图绘制抽成 `renderBitmap(box:scale:draw:)`，叠加层与气泡层共用

### 修复：更新后启动「打不开」（quarantine 隔离属性）
- 沙盒里 `URLSession` 下载的 zip 会被系统打上 `com.apple.quarantine`，`ditto` 解压后 `.app` 也带着它 → 替换安装（或从 Finder 拖进「应用程序」）后一启动就被 Gatekeeper 拦成「打不开」；手动从 Chrome 下载再覆盖之所以能开，是因为出现了「仍要打开」的放行弹窗
- 新增 `UpdateInstall.stripQuarantine(from:)`：解压校验完立刻递归清掉新 App（含内部文件）的 `com.apple.quarantine`（已实测沙盒内可移除）；`unzipAndValidate` 里调用
- 自动安装成功后删掉解压临时目录 `tShot-update-<uuid>`；启动时顺手清掉 60 秒前的 `tShot-update-*` 残留
- `UpdateTests` +4 项（bundle 本体与内部文件的 quarantine 都被清掉）

## [1.0.3] - 2026-12-22

### 一键更新：自动安装并重启（不再手动拖 Finder）
- 新增 `UpdateInstall`（Domain，纯 FileManager 可单测）：新 App 先拷到目标同目录的隐藏暂存 → 旧 App 挪进备份目录 → 新 App 挪回原位（失败回滚，不会「旧的没了新的也没装上」）；`cleanupStaleBackups` 启动时清理 60 秒前的旧备份
- `UpdateController`：下载 / 校验 / 解压完直接安装并 `NSWorkspace.openApplication`（`createsNewApplicationInstance`）重启、退出旧进程；抛错或用户取消授权时退回原来的手动流程（Finder 显示新 App + 提示拖动）
- 沙盒下写不了 App 所在目录：首次更新弹一次 `NSOpenPanel` 选 App 所在文件夹，授权存 security-scoped bookmark（`tShot.update.installFolderBookmark`），之后一键更新不再询问
- `UpdateTests` +9 项（假 App bundle 实测：正常替换 / 旧版进备份 / 暂存目录不残留 / bundle id 不一致不动旧 App / 旧备份清理）

## [1.0.2] - 2026-12-22

### 选区定下来后退出测量态、释放副屏遮罩
- 拖框 / 拉伸过程中不再摆工具栏（`toolbarLayout()` 在 `mode` 为 `.creating` / `.resizing` 时返回 nil）：工具栏不再跟着光标一路飘，松手选区定下来后才出现、固定在选区下方（放不下才翻上方）
- 拖框松手（选区定下来）后：十字线 / 放大镜取色（坐标 + hex）/ 尺寸角标这些「测量态」装饰收起（`SelectionView.hidesMeasuringChrome`，只在拖框 / 移动 / 拉伸选区时显示）；`ColorMagnifier.Visibility` 新增 `isSelectionSettled`，`ColorMagnifierTests` +1 项断言
- `SelectionView.onSelectionSettled`（拖框松手回调）：选区裁到起始屏 `bounds` 内并把 `allowsCrossScreenSelection` 关掉 → 之后只能在本屏内移动 / 拉伸，不再跨屏调整
- `CaptureFlowController.releasePassiveMasks(ownerView:)`：选区定下来后关掉其它屏的遮罩窗口、释放它们的 `ScreenSnapshot`，`maskTargets` 只留起始屏一项；回调一律按视图身份现查下标（`maskIndex(of:)`），释放后确认 / 保存 / 贴图 / 复制 / OCR / 长截图不受下标变化影响

### 遮罩窗口分层渲染（去掉 32 MB/屏窗口 backing）
- `SelectionView` 改为 `wantsUpdateLayer` 的 CALayer 分层渲染：冻结屏预览进 `baseLayer.contents`、暗化蒙层 / 选区边框 / 手柄 / 十字线 / 窗口高亮 / 参考线 / 被动跨屏边框全部走矢量 `CAShapeLayer`，不再让整屏窗口分配 4K 位图 backing（原 32 MB/4K 屏）
- 标注、选中手柄、尺寸角标、工具栏、色盘、放大镜、悬停气泡、toast、速查面板画进一块「按内容包围盒裁剪」的局部离屏 2x 位图（`overlayLayer.contents`），保持 2x 清晰；绝大多数情况只有几百 KB～几 MB
- `MaskWindow` 改透明窗口（`isOpaque = false` + clear）配合分层合成；实测 4K 单屏遮罩打开 + 选区 + 标注时进程 footprint ≈18 MB（此前 sRGB backing 方案约 58 MB），整屏 4K 窗口像素缓冲不再出现在进程内存
- 新增 `tShot/UI/SelectionView+Layers.swift`（分层树 / 矢量路径 / 叠加层包围盒与离屏渲染）；`SelectionView+Overlay` / `SelectionView+ShortcutHelp` 抽出尺寸角标、悬停气泡、toast 的布局 helper 供绘制与包围盒共用

### 低内存冻结快照（极致降内存）
- 新增 `ScreenSnapshot`（Domain）：整屏冻结图压成「降采样预览（最长边 ≤1920，约 8 MB/4K 屏）+ 512×512 分块 PNG 压缩数据（桌面场景典型几百 KB/屏）」；按需解码命中方块（LRU 4 块）、按像素取色、按矩形跨块裁剪（左上原点方向 / 像素颜色与原图一致），不把 4K 原图常驻内存
- `MaskWindow.colorSpace = .sRGB`：全屏遮罩窗口 backing 从 16-bit RGhA（63 MB/4K 屏）降到 8-bit BGRA（32 MB/4K 屏）；仅影响遮罩预览色彩转换，最终导出仍使用快照方块的原图颜色空间与像素
- 截图 / 录屏选区：逐屏抓屏后立刻生成 `ScreenSnapshot` 并释放整屏原图；遮罩显示降采样预览，放大镜/取色按需解码方块、选区 OCR 只解码选区、确认/保存/贴图/跨屏合成只从方块裁剪选区图；预览马赛克用预览图，最终导出用原分辨率方块重渲染
- 每块 4K Retina 屏遮罩期内存相关开销由 ~95 MB（原图 32 + backing 63）降到 ~40–45 MB（预览 8 + sRGB backing 32 + 分块压缩 + 少量缓存）；双屏由 ~190 MB 降到 ~85–95 MB；`ScreenSnapshotTests` 新增 46 项（总计 41 组 3141 项）

### 修复：截图遮罩窗口内存泄漏
- 修复 `CaptureFlowController` 的 `onLongCapture` 闭包强引用 `window` / 整屏冻结图导致的循环引用：`MaskWindow → contentView(SelectionView) → 闭包 → MaskWindow` 使每次截图的整屏遮罩窗口（含 4K 截图 + 两张 CA 位图）关闭后仍留在内存，占用随截图次数线性上涨（实测 3 次截图约 560 MB）
- 闭包改为只弱引用 `window` 并只捕获 `ownerScreen`；`closeMaskWindows()` 关闭后立刻把 `contentView` 置 nil，及时释放整屏截图与遮罩位图

### 历史截图实时刷新
- `ShelfStore` 新增 `didChangeNotification`：新增截图、删除单条、清空暂存成功后发通知（删除不存在的 id 不发）；历史截图窗口监听通知并在主队列实时刷新网格
- `HistoryWindowController` 刷新时保留仍然存在的选中项（被淘汰 / 清空则回退最新一张），缩略图按 id 复用缓存、只为新截图解码；关闭状态下不刷新，再次打开仍自动选中最新一张
- `ShelfStoreTests` 新增变更通知断言（42 → 49 项），总计 40 组 3095 项

### 新图标（小篆「汀」）
- App 图标换成《说文》小篆「汀」字形（开源字库 Shuowen Seal，OFL-1.1）：深灰圆角底 + 珊瑚色「水」 + 白色「丁」 + 顶部取景角，`AppIcon.appiconset` 16–1024 全尺寸重出
- 状态栏主图标改为同一小篆「汀」字形的单色 template 版（`Domain/StatusBarIcon.swift` 内嵌字形轮廓矢量重画，18 pt 下略描边加粗保形）；`StatusBarIconTests` 断言改为「水」「丁」两处有墨 + 中间留白
- 文档：README 精简为使用说明（细节归 docs/）；新增 `AGENTS.md`；FEATURES / TESTING 同步状态栏图标描述

### 录屏 GIF 与采样率
- `VideoFormat` 新增 `.gif`（扩展名 `gif`、UTType `gif`、`supportsAudio = false`、`supportsSamplingRate = true`、中英 `helpText` / `samplingRateHelpText`）；`RecordingOutputPreferences` v1 快照新增可选 `gifSampleRate`（默认 15，归一化范围 1...30，旧快照回退 15），新增诊断格式摘要 `formatSummary`（如 `GIF 15 fps`）
- 新增 `GIFVideoWriter`（ImageIO `CGImageDestination` 增量写 256 色动图：无限循环、按 PTS 以采样率抽帧、帧延迟按累计时间量化到 0.01s 防漂移、忽略音频帧）；`ScreenRecorder` 写入器工厂改为 `(VideoFormat) -> VideoFrameWriting`，GIF 不启动麦克风 / 系统声音采集、不写音轨；`VideoFormat.avFileType` 对 GIF 返回 nil，与 `AVAssetWriter` 路径隔离
- `RecordingFlowController` 开始录制即固定本次输出偏好（格式 / GIF 采样率 / 保存行为 / 目录），临时文件扩展名、停止确认、预览 / 保存 / 剪贴板全程一致；GIF 剪贴板只写 GIF 类型，不附加 `public.movie`
- 设置「录屏」页新增「采样率」下拉（仅 GIF 显示 / 启用，5/10/15/20/30 fps + 兼容非标准当前值；旁带中英 `?` 说明），MP4 时隐藏；提示补充 GIF 不含声音；录后预览对 GIF 改用 `NSImageView` 播放动图（MP4 仍 `AVPlayer`）
- 测试：`OutputFormatTests` 扩展至 201 项、`RecordingTests` 129 项（含 GIF 写入器真实 ImageIO 编码 / 采样与帧延迟 / 循环 / cancel 与 `ScreenRecorder` GIF 音频禁用断言）；总计 38 组 2541 项；文档同步（README / FEATURES / USAGE / TESTING / ARCHITECTURE / SANDBOX / CHANGELOG）

### 输出格式与保存行为配置
- 截图默认保存行为 `ConfirmAction` 扩展为 4 项：直接保存到目录 / 复制到剪贴板 / 自行选择保存路径… / 贴到屏幕上（保留旧 rawValue 与旧 v1 快照可读，未知值回退默认）
- 新增 `ImageFormat`（PNG / JPEG / HEIC / TIFF，含扩展名、UTType、`supportsQuality`、中英 `helpText`）与通用质量档 `ImageQuality`（低 0.5 / 中 0.75 / 高 0.9；PNG / TIFF 无损忽略质量）；`ScreenshotOutput` 支持多格式编码 / 按格式命名 / 按格式与质量写文件与自动保存；`OutputPreferences` v1 快照新增可选 `imageFormat` / `imageQuality` 字段（老快照回退 PNG + 高质量）
- 新增录屏输出偏好 `RecordingOutputPreferencesStore`（独立 key `tShot.recordingOutputPreferences.v1`）：默认保存行为 `RecordingSaveBehavior`（直存目录 / 复制到剪贴板 / 自行选择保存路径…，默认沿用弹保存面板）、默认保存目录（复用 security-scoped bookmark 解析与过期刷新）、视频格式 `VideoFormat`（MP4 / GIF，GIF 采样率见上）
- 新增 `RecordingOutput` 纯逻辑：直存默认目录（默认文件名 / 重名 `-2` / 移动临时文件）与按格式 UTType + `public.movie` 写剪贴板；录屏流程按保存行为分流（自行选路径保留预览小窗，直存 / 剪贴板不弹面板并显示右上角非阻塞轻提示，点提示可在 Finder 显示）
- 设置窗口：截图页「输出」分区改为默认保存行为 / 自动保存与目录 / 图片格式 / 图片质量；新增「录屏」分区（默认保存行为 / 目录 / 视频格式）；每种文件类型旁加国际化 `?` 说明按钮（tooltip / 无障碍标签随当前格式与界面语言刷新），PNG / TIFF 质量下拉置灰并加提示；设置分区增至 6 个
- 长截图「保存…」与截图工具栏保存面板按配置的图片格式 / 质量 / 默认目录 / 默认文件名走；诊断信息新增图片格式 / 质量与录屏输出行；停止录屏确认文案按当前保存行为与视频格式生成；工具栏保存悬停说明改为「保存…」
- 新增 `Tests/OutputFormatTests.swift`（初始 136 项，GIF 扩展后 201 项）并同步既有断言（`OutputPreferencesTests` 81 / `L10nTooltipTests` 46 / `AccessibilityItemsTests` 185 / `LaunchGuideDiagnosticsTests` 70）；文档同步（README / FEATURES / USAGE / TESTING / ARCHITECTURE / SANDBOX / CHANGELOG）

### 历史截图与全局 OCR 快捷键
- 新增历史截图窗口 `HistoryWindowController`（菜单「历史截图…」/ 快捷键 **⌥⌘H**，可在设置里改）：基于 `ShelfStore` 暂存网格展示缩略图，打开自动选中最新一张，支持复制到剪贴板 / 贴到屏幕 / 关闭（回车复制、Esc 关闭），暂存为空有提示
- 新增全局 OCR 入口（菜单「文字识别…」/ 快捷键 **⌥⌘O**，可在设置里改）：直接进入截图选区，框选松手自动识别并弹结果浮窗（一次性，无需再按 `t`）；复用 `OCRSelectionService`，结果浮窗改为显式携带屏幕避免关遮罩后定位丢失
- 新增 OCR 运行依赖模型 `OCRDependency`：`Vision.framework`、最低系统版本 `macOS 14.0`，版本比较 / 展示文案 / 不满足提示；`OCRService` 调用前校验并抛 `OCRError.dependencyRequirementUnmet`；系统版本不足时 `AppDelegate.startOCR()` 直接弹升级提示不进入选区
- 设置窗口：快捷键分区扩为 5 个录制框（截图 / 录屏 / 贴图 / 历史截图 / 文字识别）并做 5 槽位冲突检测；OCR 页新增「运行依赖」分区（依赖库 / 最低版本 / 当前系统 / 状态与提示）
- 首次启动引导、诊断信息快捷键行同步扩展到 5 个；新增 / 更新单测（`HotKeyConfig` 44 / `HotKeyConflict` 42 / `OCR` 77 / `LaunchGuideDiagnostics` 66，总计 37 组 2304 项）

### 选区工具区快捷键
- 对齐 iShot 的选区快捷键，统一收口到 `SelectionShortcuts`（Domain 唯一事实源）：方框 **1**、箭头 **4**、画笔 **5**、马赛克 **6**、文本 **7**（2 / 3 / 8 / 9 预留给椭圆 / 直线 / 步骤 / 高亮）；贴图 **T**、OCR **O**、长截图 **S**、保存为文件 **U**（单一键位，不再同时绑 ⌘S）、确认 **↩**、复制 **⌘C**、取色 **C**、撤销 **⌘Z**、重做 **⇧⌘Z**、快捷键速查 **?**、取消 **ESC**
- **可编辑 + 持久化**：设置 → 标注页改为键帽样式录制控件（修饰键逐个拆开），点击录制新键位（可无修饰键、Esc 取消、冲突红框拒绝并继续录制、不支持的键提示），支持单条重置与全部恢复默认；版本化 JSON 快照存 UserDefaults，损坏 / 版本不符 / 冲突回退默认
- **快捷键速查浮层**：选区任意时刻按 **?**（文本编辑中不触发）打开两列速查（工具 / 操作，键位实时同步）；按取消键 / 再按 **?** / 点击任意处关闭
- **工具栏悬停说明**：遮罩自绘气泡（不依赖系统 `toolTip`，在 screenSaver 层级遮罩下也可见）即时显示「标题 (当前快捷键)」+ 本地化工具说明，贴在悬停按钮上方、放不下自动翻到下方并夹在屏幕内；确认按钮标题与说明跟随当前「确认动作」设置（直接保存到目录 / 复制 / 保存到文件… / 贴图）；无障碍标签同步适配
- **上下文与反馈**：文本编辑中屏蔽全部快捷键；录制选区模式只允许确认 / 取消 / 方向键微调（角标提示跟随自定义键位，方向键微调同步上报录制区域），其它键顶部轻提示 + beep + VoiceOver 播报；无有效选区 / 无可撤销等同样给反馈而不是静默失败
- **VoiceOver 播报**：键盘切工具、复制取色、OCR 开始 / 完成 / 失败、速查打开、快捷键不可用原因等发 announcement
- **减弱动态效果**：系统开启 Reduce Motion 时 `PanelStyle` 淡入 / 淡出跳过动画（时长归零并立即完成）
- `SelectionView+Keyboard` 只做「事件 → 命令 → 现有方法」分发；文本编辑框 Esc 同源匹配；悬停说明 / VoiceOver 标签 / OCR 提示 / 速查浮层 / 设置页快捷键表共用同一份键位与显示串；全部快捷键名称与提示走 `L10n.t` 中 / 英国际化（英文单测兜底无中文残留）
- 新增 **⌘C** 强制复制（无视确认动作设置）、**U** 保存为文件；OCR 键位由 `t` 改为 **O**、**T** 改为贴图（文本编辑中与录制选区模式不触发工具快捷键）
- 新增 / 扩充 `SelectionShortcutsTests` 344 项断言，新增速查布局 / toast / Reduce Motion / 播报文案断言（合并后总计 39 组 3004 项）

### App Sandbox 适配
- 开启 App Sandbox（`tShot.entitlements`：app-sandbox / files.user-selected.read-write / files.bookmarks.app-scope / device.audio-input）
- 自动保存目录改 security-scoped bookmark（选目录时同时保存；写前 startAccessing、写完 stopAccessing；过期自动重造；沙盒默认目录改为容器 Documents，非沙盒仍桌面）
- 新增沙盒单测（沙盒检测、默认目录、bookmark 快照往返、坏 bookmark 回退、空 bookmark 当没设过等）与 `docs/SANDBOX.md` 手动验证清单

### 上架通用准备（不上架也受益）
- 修正最小系统版本：`MACOSX_DEPLOYMENT_TARGET` 27.3 → **14.0**（Xcode 构建 + 测试按 14.0 通过）
- 新增 `tShot/PrivacyInfo.xcprivacy`（无追踪 / 不收集数据；UserDefaults `CA92.1`、FileTimestamp `C617.1`/`3B52.1`），已随 App 打入 Resources
- `INFO` 补 `LSApplicationCategoryType=public.app-category.productivity`、`NSHumanReadableCopyright`
- 新增 `tShot/zh-Hans.lproj/InfoPlist.strings` + `en.lproj/InfoPlist.strings`（显示名、麦克风用途本地化）

- 无障碍（VoiceOver）：自绘工具栏（5 工具 / 贴图 / OCR / 长截图 / 撤销重做 / 保存 / 确认 / 色点 / 字体 / 类型 / 滑块 / 色盘）、长截图预览面板、录制控制条、贴图窗口全部接入 NSAccessibility；新增 `AccessibilityItems` / `RecordingControlLayout` 纯逻辑与 185 项断言（总计 37 组 2242 项）

### 自建更新器（轻量）
- `SemVer` / `UpdateFeed` / `UpdateController`：GitHub Releases 的 `appcast.json` 作为更新源；启动后延迟 5 秒自动检查（24h 一次、失败静默）+ 状态栏菜单「检查更新…」
- 新版流程：弹窗更新说明 → 下载 zip → SHA-256 校验 → ditto 解压 → bundle id 校验 → Finder 显示新 App 让用户拖进「应用程序」（沙盒下不自替换）；失败降级「打开发布页」
- `scripts/make-release.sh`：一键 Release 构建（通用二进制 + ad-hoc 签名）→ zip → `appcast.json`（sha256/zipURL/notes）；`docs/RELEASE.md` 发布与调试说明；`UpdateTests` 45 项断言

### 工程 / 开源基础
- Bundle ID 改为 `io.github.gabinlin1990.tshot`（测试 target：`io.github.gabinlin1990.tshotTests`）；自用版切换后配置 / 暂存 / 屏幕录制授权会重置一次
- 新增 **Apache-2.0** 许可证（LICENSE）
- 源码按职责分目录：`tShot/App`、`tShot/Domain`、`tShot/UI`、`tShot/Flows`、`tShot/Capabilities`；拆分 5 个超长文件（SettingsWindowController / AppDelegate / RecordingAudioMixer / SelectionView+Interaction / RecordingFlowController）
- 测试接入 Xcode：新增 `tShotTests` XCTest target 与共享 scheme（⌘U / `xcodebuild test`），与 `scripts/test.sh` 共用同一份断言代码（36 组 2047 项）
- 新增 `.githooks/pre-push` + `scripts/install-git-hooks.sh`；`.gitignore` 补 Xcode/SwiftPM 规则并移出已跟踪的 xcuserdata
- 文档拆分：`README.md`（简介/快速开始）+ `docs/{FEATURES,USAGE,ARCHITECTURE,TESTING,DEVELOPMENT}.md` + `CONTRIBUTING.md` / `SECURITY.md`

### 打磨（P0/P1/P2）
- 选区体验：窗口候选高亮、8pt 吸附 + 参考线、全屏十字线、尺寸角标、放大镜取色（`c` 复制 hex）、光标形状
- 跨屏选区：拖框可跨屏延伸，确认/保存/贴图按屏逐块裁剪合成（1x/2x 混合）
- 贴图：不透明度（右键 / `[` `]`）、状态栏多贴图管理、鼠标穿透与恢复、全屏 App 层级修正
- 长截图：预览面板「贴图」出口、后台抓帧 + SCContentFilter 缓存 + 自适应间隔、固定条带检测
- 录屏：暂停/继续（时间轴扣减、状态栏计时冻结）、点击光圈、录后预览、系统声音 + 麦克风混音
- 输出行为：确认动作（复制 / 保存 / 贴图）、自动保存目录、缩略通知浮窗
- 配置健壮性：OCR / 录屏 / 暂存上限版本化快照 + 损坏回退；快捷键冲突检测；开机自启；首次引导；诊断信息拷贝
- 视觉：面板统一（PanelStyle）、遮罩/贴图淡入、工具栏 hover 高亮

## [1.0.0] - 2026-12-21

初始版本（完整功能面）：

- 截图：冻结屏遮罩、拖选/移动/八向拉伸、五种标注（方框/箭头/画笔/文本/马赛克）、色盘、撤销重做、标注再编辑、PS 式历史
- 选区文字识别（本地 Vision，按 `t` 或工具按钮），进度提示 + 结果浮窗，精度可配置
- 长截图（滚动监测 + 帧间配准拼接 + 实时预览）
- 贴图（工具栏 pin / ⌥⌘P；二次截图包含贴图）
- 截图暂存（最近 1–30 张，状态栏「最近截图」）
- 选区录屏（MP4；帧率/清晰度/倒计时/光标/系统声音/麦克风；状态栏停止与暂停；角标闪烁；录后预览）
- 多屏与跨屏合成、中英界面切换、设置窗口分区、快捷键可配置、开机自启、首次引导、诊断信息
