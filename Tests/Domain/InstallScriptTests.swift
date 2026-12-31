import Foundation

private let tb = TestBed("InstallScriptTests.swift")

/// 发布辅助类型（只用于本文件）：跑一个命令行子进程，返回退出码 + 合并后的 stdout/stderr。
private struct InstallShRun {
    let status: Int32
    let output: String
    var ok: Bool { status == 0 }
}

private func runInstallShTool(_ executable: String, _ arguments: [String], env extraEnv: [String: String] = [:]) -> InstallShRun {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    var env = ProcessInfo.processInfo.environment
    for (key, value) in extraEnv { env[key] = value }
    process.environment = env
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do {
        try process.run()
    } catch {
        return InstallShRun(status: -1, output: "launch failed: \(error)")
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return InstallShRun(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
}

/// 一行 curl 安装脚本（direct 首次安装）的静态自检 + 行为测试：
/// - 模板 `scripts/install.sh`（占位符版本）与渲染器 `scripts/render-install.sh`；
/// - 发版脚本接线（`make-release.sh` 生成 `build/release/install.sh`、`release.conf` direct 资产、
///   `release.sh` 发布前校验、store 变体不生成 / 不发布）；
/// - 用临时目录里的假 `tShot.app` zip 实跑生成出来的 install.sh：`--version` / `--dry-run` /
///   SHA-256 不匹配 / 版本不一致 / bundle id 不对 / 覆盖安装 / 去 quarantine / 安装目录不可写 / 未知参数。
/// 不碰真实 `/Applications`，也不启动任何 app（`--no-open`）。
func runInstallScriptTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    func repoFile(_ relativePath: String) -> String {
        (try? String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)) ?? ""
    }
    let fm = FileManager.default
    let baseTmp = fm.temporaryDirectory.appendingPathComponent("tshot-install-script-tests-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: baseTmp) }
    do {
        try fm.createDirectory(at: baseTmp, withIntermediateDirectories: true)
    } catch {
        tb.expect(false, "无法创建临时测试目录：\(error)")
        return tb.failures
    }

    // MARK: - 1) 模板 scripts/install.sh 静态检查

    let templatePath = repoRoot.appendingPathComponent("scripts/install.sh").path
    let template = repoFile("scripts/install.sh")
    tb.expect(template.hasPrefix("#!/bin/bash\n"), "install.sh 模板以 #!/bin/bash 开头")
    tb.expect(template.contains("set -euo pipefail"), "install.sh 有 set -euo pipefail")
    tb.expectEqual(template.components(separatedBy: "@@TSHOT_VERSION@@").count - 1, 1, "模板里 @@TSHOT_VERSION@@ 恰好 1 次")
    tb.expectEqual(template.components(separatedBy: "@@TSHOT_SHA256@@").count - 1, 1, "模板里 @@TSHOT_SHA256@@ 恰好 1 次")
    tb.expect(template.contains("TSHOT_VERSION=\"@@TSHOT_VERSION@@\""), "模板内嵌 TSHOT_VERSION 占位行")
    tb.expect(template.contains("TSHOT_SHA256=\"@@TSHOT_SHA256@@\""), "模板内嵌 TSHOT_SHA256 占位行")
    tb.expect(template.contains("https://github.com/${TSHOT_GITHUB_REPO}/releases/download/v${TSHOT_VERSION}/${ZIP_NAME}"), "默认下载地址 = GitHub Releases")
    tb.expect(template.contains("https://gitee.com/${TSHOT_GITEE_REPO}/releases/download/v${TSHOT_VERSION}/${ZIP_NAME}"), "回退下载地址 = Gitee 镜像")
    tb.expect(template.contains("GITEE_REPO=\"gabinlin/tShop\""), "Gitee 镜像仓库与 release.conf 一致（gabinlin/tShop）")
    tb.expect(template.contains("TSHOT_BUNDLE_ID=\"io.github.gabinlin1990.tshot\""), "校验 bundle id = io.github.gabinlin1990.tshot")
    tb.expect(template.contains("TSHOT_TEAM_ID=\"47P7D42GZW\""), "校验签名 Team = 47P7D42GZW")
    tb.expect(template.contains("curl -fsSL --retry 3"), "curl -fsSL --retry 下载")
    tb.expect(template.contains("mktemp -d"), "mktemp -d 临时目录")
    tb.expect(template.contains("trap cleanup EXIT"), "trap EXIT 清理临时目录")
    tb.expect(template.contains("shasum -a 256"), "shasum -a 256 校验")
    tb.expect(template.contains("ditto -x -k"), "ditto -x -k 解压")
    tb.expect(template.contains("defaults read"), "defaults read 读 Info.plist 版本")
    tb.expect(template.contains("osascript -e"), "osascript 请求 tShot 退出")
    tb.expect(template.contains("pkill -x"), "必要时 pkill -x 结束 tShot")
    tb.expect(template.contains("xattr -dr com.apple.quarantine"), "清除 com.apple.quarantine")
    tb.expect(template.contains("codesign --verify --deep --strict"), "codesign --verify --deep --strict 校验（失败只警告）")
    tb.expect(template.contains("open -g \"$DEST\""), "装完 open -g 启动")
    tb.expect(template.contains("${HOME}/Applications"), "~/Applications 回退")
    tb.expect(template.contains("uname -s"), "非 macOS 退出提示")
    tb.expect(template.contains("--dry-run") && template.contains("--local-zip") && template.contains("--install-dir") && template.contains("--version"),
             "支持 --dry-run / --local-zip / --install-dir / --version")
    tb.expect(template.contains("restore_old"), "安装失败还原旧版")
    // 守护层（watchdog）running 标记兼容
    tb.expect(template.contains("Library/Application Support/tShot/watchdog/running.json"), "清理的守护层标记路径 = ~/Library/Application Support/tShot/watchdog/running.json")
    tb.expect(template.contains("cleanup_watchdog_running_marker"), "有清理守护层 running 标记的步骤")
    tb.expect(template.contains("/usr/bin/plutil") && template.contains("-extract pid raw"), "用系统自带 plutil -extract pid raw 解析标记 JSON（不依赖 jq / python）")
    tb.expect(!template.contains("jq ") && !template.contains("python"), "install.sh 不依赖 jq / python")
    tb.expect(template.contains("TSHOT_BUNDLE_ID=\"io.github.gabinlin1990.tshot\""), "bundle id 常量（守护层 label 基于它）")
    tb.expect(template.contains("TSHOT_WATCHDOG_LABEL=\"${TSHOT_BUNDLE_ID}.watchdog\""), "守护层 LaunchAgent 标签 = <bundleid>.watchdog")
    tb.expect(template.contains("launchctl bootout") && template.contains("\"gui/${uid}/${TSHOT_WATCHDOG_LABEL}\""), "停掉守护层用 launchctl bootout gui/<uid>/<label>")
    tb.expect(template.contains("stop_watchdog_agent"), "有停守护层 LaunchAgent 的步骤")
    // 原子替换：同卷 staging（INSTALL_DIR 里的 .tShot.app.installing.$$）→ ditto → mv 就位；失败 restore_old
    tb.expect(template.contains("STAGED=\"${INSTALL_DIR}/.${APP_NAME}.app.installing.$$\""), "新 app 先 ditto 到同卷 staging 目录（INSTALL_DIR/.tShot.app.installing.$$）")
    if let dittoRange = template.range(of: "if ! ditto \"$NEW_APP\" \"$STAGED\""),
       let mvRange = template.range(of: "if ! mv \"$STAGED\" \"$DEST\""),
       let restoreRange = template.range(of: "restore_old\n  die \"放入新版本失败") {
        tb.expect(dittoRange.lowerBound < mvRange.lowerBound && mvRange.lowerBound < restoreRange.lowerBound,
                 "替换顺序：staging 复制 → 原子 mv 就位 → 失败回滚旧版")
    } else {
        tb.expect(false, "install.sh 里找不到 staging → mv → restore_old 的替换顺序")
    }
    if let quitCallRange = template.range(of: "\n  quit_running_app\n"),
       let backupRange = template.range(of: "# ---------------------------------------------------------------- 6) 备份旧版") {
        tb.expect(quitCallRange.lowerBound < backupRange.lowerBound, "退出旧 app + 清 running 标记在备份/替换旧版之前")
    } else {
        tb.expect(false, "install.sh 里找不到 quit_running_app 调用或第 6 步备份段落")
    }

    let templateSyntax = runInstallShTool("/bin/bash", ["-n", templatePath])
    tb.expect(templateSyntax.ok, "模板 bash -n 通过：\(templateSyntax.output)")

    let templateVersion = runInstallShTool("/bin/bash", [templatePath, "--version"])
    tb.expect(!templateVersion.ok, "直接跑模板 --version 非 0（模板不是发布脚本）")
    tb.expect(templateVersion.output.contains("模板"), "模板 --version 提示这是源码模板")

    // MARK: - 2) 渲染器 scripts/render-install.sh

    let rendererPath = repoRoot.appendingPathComponent("scripts/render-install.sh").path
    let rendererSyntax = runInstallShTool("/bin/bash", ["-n", rendererPath])
    tb.expect(rendererSyntax.ok, "render-install.sh bash -n 通过：\(rendererSyntax.output)")
    tb.expect(repoFile("scripts/render-install.sh").contains("bash -n"), "render-install.sh 自检 bash -n")

    let fakeSHA = String(repeating: "a", count: 64)
    let badVerOut = baseTmp.appendingPathComponent("bad-version.sh").path
    let badVer = runInstallShTool("/bin/bash", [rendererPath, "1.2", fakeSHA, badVerOut])
    tb.expect(!badVer.ok && !fm.fileExists(atPath: badVerOut), "渲染器拒绝非 x.y.z 版本号且不产出文件")
    let badShaOut = baseTmp.appendingPathComponent("bad-sha.sh").path
    let badSha = runInstallShTool("/bin/bash", [rendererPath, "1.2.3", "not-a-sha", badShaOut])
    tb.expect(!badSha.ok && !fm.fileExists(atPath: badShaOut), "渲染器拒绝非 64 位十六进制的 SHA-256 且不产出文件")
    let noArg = runInstallShTool("/bin/bash", [rendererPath])
    tb.expect(!noArg.ok, "渲染器缺参数非 0")

    let renderedPlain = baseTmp.appendingPathComponent("plain-install.sh").path
    let renderPlain = runInstallShTool("/bin/bash", [rendererPath, "1.2.3", fakeSHA, renderedPlain])
    tb.expect(renderPlain.ok, "渲染器生成 1.2.3 脚本：\(renderPlain.output)")
    let renderedText = (try? String(contentsOfFile: renderedPlain, encoding: .utf8)) ?? ""
    tb.expect(renderedText.contains("TSHOT_VERSION=\"1.2.3\""), "生成物内嵌版本号 1.2.3")
    tb.expect(renderedText.contains("TSHOT_SHA256=\"\(fakeSHA)\""), "生成物内嵌 SHA-256")
    tb.expect(!renderedText.contains("@@TSHOT_"), "生成物没有残留占位符")
    tb.expect(fm.isExecutableFile(atPath: renderedPlain), "生成物可执行（0755）")
    tb.expect(repoFile("scripts/install.sh").contains("@@TSHOT_VERSION@@"), "渲染后模板本身未被改动")
    let renderUpper = baseTmp.appendingPathComponent("upper-install.sh").path
    let renderUpperRun = runInstallShTool("/bin/bash", [rendererPath, "1.2.3", fakeSHA.uppercased(), renderUpper])
    tb.expect(renderUpperRun.ok && ((try? String(contentsOfFile: renderUpper, encoding: .utf8)) ?? "").contains("TSHOT_SHA256=\"\(fakeSHA)\""),
             "大写 SHA-256 被规范成小写写入")
    let plainVersion = runInstallShTool("/bin/bash", [renderedPlain, "--version"])
    tb.expect(plainVersion.ok, "--version 退出 0")
    tb.expect(plainVersion.output.contains("v1.2.3"), "--version 输出内嵌版本号")
    tb.expect(plainVersion.output.contains(fakeSHA), "--version 输出内嵌 SHA-256")
    tb.expect(plainVersion.output.contains("https://github.com/gabinlin1990/tShot/releases/download/v1.2.3/tShot-1.2.3.zip"), "--version 输出 GitHub 下载地址")
    tb.expect(plainVersion.output.contains("https://gitee.com/gabinlin/tShop/releases/download/v1.2.3/tShot-1.2.3.zip"), "--version 输出 Gitee 镜像地址")

    // MARK: - 3) 假 tShot.app zip + 真实行为测试（临时目录）

    let fakeBundleID = "io.github.gabinlin1990.tshot"
    // zip 里的 app 必须叫 tShot.app（安装脚本按这个名字找）；每个假 app 放各自父目录里以免互相覆盖
    func makeFakeApp(bundleID: String, version: String, named name: String) -> URL? {
        let app = baseTmp.appendingPathComponent("\(name)/tShot.app")
        let contents = app.appendingPathComponent("Contents")
        let macOS = contents.appendingPathComponent("MacOS")
        do {
            try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "CFBundleIdentifier": bundleID,
                "CFBundleShortVersionString": version,
                "CFBundleVersion": "1",
                "CFBundleExecutable": "tShot",
                "CFBundleName": "tShot",
                "CFBundlePackageType": "APPL",
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            let exe = macOS.appendingPathComponent("tShot")
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: exe)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
            return app
        } catch {
            return nil
        }
    }
    func zipApp(_ app: URL, to zip: URL) -> Bool {
        runInstallShTool("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, zip.path]).ok
    }
    func sha256(_ file: URL) -> String {
        let out = runInstallShTool("/usr/bin/shasum", ["-a", "256", file.path]).output
        return out.split(separator: " ").first.map(String.init) ?? ""
    }
    func renderScript(version: String, sha: String, named name: String) -> String? {
        let out = baseTmp.appendingPathComponent(name).path
        let run = runInstallShTool("/bin/bash", [rendererPath, version, sha, out])
        return run.ok ? out : nil
    }
    func installedVersion(_ app: URL) -> String {
        runInstallShTool("/usr/bin/defaults", ["read", app.appendingPathComponent("Contents/Info.plist").path, "CFBundleShortVersionString"])
            .output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func appExists(_ app: URL) -> Bool {
        fm.fileExists(atPath: app.path)
    }

    let fakeVersion = "9.9.9"
    let fakeZip = baseTmp.appendingPathComponent("tShot-\(fakeVersion).zip")
    guard let fakeApp = makeFakeApp(bundleID: fakeBundleID, version: fakeVersion, named: "src-tShot"),
          zipApp(fakeApp, to: fakeZip)
    else {
        tb.expect(false, "无法构造假 tShot.app / zip")
        return tb.failures
    }
    let fakeZipSHA = sha256(fakeZip)
    tb.expect(fakeZipSHA.count == 64, "假 zip 的 SHA-256 为 64 位")
    guard let installScript = renderScript(version: fakeVersion, sha: fakeZipSHA, named: "install-9.9.9.sh") else {
        tb.expect(false, "生成 9.9.9 安装脚本失败")
        return tb.failures
    }

    // 3a) --dry-run：通过校验但不创建 / 改动安装目录
    let dryDir = baseTmp.appendingPathComponent("dry-install")
    let dryRun = runInstallShTool("/bin/bash", [installScript, "--local-zip", fakeZip.path, "--install-dir", dryDir.path, "--dry-run", "--no-open"])
    tb.expect(dryRun.ok, "--dry-run 成功：\(dryRun.output)")
    tb.expect(dryRun.output.contains("Dry-run"), "--dry-run 输出提示")
    tb.expect(!appExists(dryDir.appendingPathComponent("tShot.app")), "--dry-run 不写安装目录（无 tShot.app）")
    tb.expect(!fm.fileExists(atPath: dryDir.path), "--dry-run 连安装目录都不创建")

    // 3b) SHA-256 不匹配 → 失败，且报错明确、不动安装目录
    let wrongSha = String(repeating: "0", count: 64)
    guard let wrongShaScript = renderScript(version: fakeVersion, sha: wrongSha, named: "install-wrongsha.sh") else {
        tb.expect(false, "生成错误 SHA 脚本失败")
        return tb.failures
    }
    let shaDir = baseTmp.appendingPathComponent("sha-install")
    try? fm.createDirectory(at: shaDir, withIntermediateDirectories: true)
    let oldMarkerDir = shaDir.appendingPathComponent("tShot.app/Contents")
    try? fm.createDirectory(at: oldMarkerDir, withIntermediateDirectories: true)
    try? Data("old".utf8).write(to: oldMarkerDir.appendingPathComponent("MARKER"))
    let wrongShaRun = runInstallShTool("/bin/bash", [wrongShaScript, "--local-zip", fakeZip.path, "--install-dir", shaDir.path, "--no-open"])
    tb.expect(!wrongShaRun.ok, "SHA-256 不匹配非 0 退出")
    tb.expect(wrongShaRun.output.contains("SHA-256 不匹配"), "SHA-256 不匹配报错明确")
    tb.expect(wrongShaRun.output.contains(fakeZipSHA), "报错带实际 SHA-256")
    tb.expect(fm.fileExists(atPath: oldMarkerDir.appendingPathComponent("MARKER").path), "SHA-256 不匹配时不动已有安装")
    tb.expect(installedVersion(shaDir.appendingPathComponent("tShot.app")) != fakeVersion, "SHA-256 不匹配时没有装上假版本")

    // 3c) zip 内容版本 / bundle id 与脚本不一致 → 失败
    guard let mismatchScript = renderScript(version: "1.0.0", sha: fakeZipSHA, named: "install-mismatch.sh") else {
        tb.expect(false, "生成版本不一致脚本失败")
        return tb.failures
    }
    let mismatchDir = baseTmp.appendingPathComponent("mismatch-install")
    let mismatchRun = runInstallShTool("/bin/bash", [mismatchScript, "--local-zip", fakeZip.path, "--install-dir", mismatchDir.path, "--no-open"])
    tb.expect(!mismatchRun.ok && mismatchRun.output.contains("不一致"), "zip 内版本与脚本版本不一致 → 失败")
    tb.expect(!appExists(mismatchDir.appendingPathComponent("tShot.app")), "版本不一致时不安装")

    if let otherApp = makeFakeApp(bundleID: "com.example.other", version: fakeVersion, named: "src-other"),
       zipApp(otherApp, to: baseTmp.appendingPathComponent("other.zip")) {
        let otherZip = baseTmp.appendingPathComponent("other.zip")
        if let otherScript = renderScript(version: fakeVersion, sha: sha256(otherZip), named: "install-other.sh") {
            let otherDir = baseTmp.appendingPathComponent("other-install")
            let otherRun = runInstallShTool("/bin/bash", [otherScript, "--local-zip", otherZip.path, "--install-dir", otherDir.path, "--no-open"])
            tb.expect(!otherRun.ok && otherRun.output.contains("bundle id"), "bundle id 不是 tShot → 失败")
            tb.expect(!appExists(otherDir.appendingPathComponent("tShot.app")), "bundle id 不对时不安装")
        } else {
            tb.expect(false, "生成 bundle id 不对的脚本失败")
        }
    } else {
        tb.expect(false, "构造 bundle id 不对的假 app 失败")
    }

    // 3d) 正常安装到临时「安装目录」：新 app 就位、版本正确、无临时残留
    let targetDir = baseTmp.appendingPathComponent("Applications")
    try? fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
    // 预置一个旧版（带标记文件）验证「替换」而非「跳过」；旧版顺手打上 quarantine 验证新装 app 不带隔离属性
    let oldApp = targetDir.appendingPathComponent("tShot.app")
    try? fm.createDirectory(at: oldApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    try? Data("old".utf8).write(to: oldApp.appendingPathComponent("Contents/MARKER"))
    _ = runInstallShTool("/usr/bin/xattr", ["-w", "com.apple.quarantine", "0083;00000000;InstallScriptTests;", oldApp.path])
    _ = runInstallShTool("/usr/bin/xattr", ["-w", "com.apple.quarantine", "0083;00000000;InstallScriptTests;", fakeZip.path])
    let installRun = runInstallShTool("/bin/bash", [installScript, "--local-zip", fakeZip.path, "--install-dir", targetDir.path, "--no-open"])
    tb.expect(installRun.ok, "安装到临时目录成功：\(installRun.output)")
    tb.expect(installRun.output.contains("已安装 tShot \(fakeVersion)"), "输出已安装版本")
    tb.expect(installedVersion(targetDir.appendingPathComponent("tShot.app")) == fakeVersion, "装上的 tShot.app 版本 = \(fakeVersion)")
    tb.expect(!fm.fileExists(atPath: oldApp.appendingPathComponent("Contents/MARKER").path), "旧版已被新版替换（旧标记消失）")
    let quarantineLeft = runInstallShTool("/usr/bin/xattr", ["-lr", targetDir.appendingPathComponent("tShot.app").path]).output
    tb.expect(!quarantineLeft.contains("com.apple.quarantine"), "装上的 app 已清除 com.apple.quarantine（实际：\(quarantineLeft)）")
    let leftovers = ((try? fm.contentsOfDirectory(atPath: targetDir.path)) ?? []).filter { $0.contains(".installing.") || $0.hasPrefix(".") }
    tb.expect(leftovers.isEmpty, "安装目录没有 .installing 临时残留（实际：\(leftovers)）")
    tb.expect(fm.fileExists(atPath: oldApp.appendingPathComponent("Contents/Info.plist").path), "新 app 结构完整（Info.plist）")

    // 3e) 重复安装（已是同版本 → 覆盖安装仍成功）
    let reinstall = runInstallShTool("/bin/bash", [installScript, "--local-zip", fakeZip.path, "--install-dir", targetDir.path, "--no-open"])
    tb.expect(reinstall.ok && installedVersion(targetDir.appendingPathComponent("tShot.app")) == fakeVersion, "同版本覆盖安装成功")

    // 3f) 安装目录不可写 → 失败且旧版原样保留
    let roDir = baseTmp.appendingPathComponent("ro-Applications")
    let roOld = roDir.appendingPathComponent("tShot.app/Contents")
    try? fm.createDirectory(at: roOld, withIntermediateDirectories: true)
    try? Data("old".utf8).write(to: roOld.appendingPathComponent("MARKER"))
    try? fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roDir.path)
    let roRun = runInstallShTool("/bin/bash", [installScript, "--local-zip", fakeZip.path, "--install-dir", roDir.path, "--no-open"])
    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roDir.path)
    tb.expect(!roRun.ok, "安装目录不可写 → 非 0 退出")
    tb.expect(roRun.output.contains("不可写"), "不可写报错明确")
    tb.expect(fm.fileExists(atPath: roOld.appendingPathComponent("MARKER").path), "不可写时旧版原样保留")

    // 3g) 参数防呆
    let badOption = runInstallShTool("/bin/bash", [installScript, "--bogus"])
    tb.expect(!badOption.ok && badOption.output.contains("未知参数"), "未知参数报错")
    let missingLocal = runInstallShTool("/bin/bash", [installScript, "--local-zip", baseTmp.appendingPathComponent("nope.zip").path, "--dry-run"])
    tb.expect(!missingLocal.ok && missingLocal.output.contains("找不到本地 zip"), "本地 zip 不存在报错")
    tb.expect(!runInstallShTool("/bin/bash", [installScript, "--local-zip"]).ok, "--local-zip 缺参数报错")

    // 3h) 下载路径：TSHOT_ZIP_URL 用 file:// 指向假 zip（不联网）；失败时明确报下载失败
    let urlDir = baseTmp.appendingPathComponent("url-install")
    let fileURLRun = runInstallShTool("/bin/bash", [installScript, "--install-dir", urlDir.path, "--no-open"],
                                      env: ["TSHOT_ZIP_URL": "file://\(fakeZip.path)"])
    tb.expect(fileURLRun.ok, "TSHOT_ZIP_URL=file:// 走下载路径成功：\(fileURLRun.output)")
    tb.expect(fileURLRun.output.contains("下载 / downloading: file://"), "下载路径打印下载地址")
    tb.expect(installedVersion(urlDir.appendingPathComponent("tShot.app")) == fakeVersion, "下载路径装上的版本正确")
    let badURLRun = runInstallShTool("/bin/bash", [installScript, "--install-dir", urlDir.path, "--no-open"],
                                     env: ["TSHOT_ZIP_URL": "file://\(baseTmp.appendingPathComponent("missing.zip").path)"])
    tb.expect(!badURLRun.ok && badURLRun.output.contains("下载失败"), "下载失败报错明确")

    // 3i) GitHub 失败 → 回退 Gitee（离线模拟：把生成脚本里两个下载地址分别改成不存在的 file:// 与假 zip 的 file://）
    let renderedInstall = (try? String(contentsOfFile: installScript, encoding: .utf8)) ?? ""
    let githubLine = "GITHUB_ZIP_URL=\"https://github.com/${TSHOT_GITHUB_REPO}/releases/download/v${TSHOT_VERSION}/${ZIP_NAME}\""
    let giteeLine = "GITEE_ZIP_URL=\"https://gitee.com/${TSHOT_GITEE_REPO}/releases/download/v${TSHOT_VERSION}/${ZIP_NAME}\""
    let missingURL = "file://\(baseTmp.appendingPathComponent("missing.zip").path)"
    tb.expect(renderedInstall.contains(githubLine) && renderedInstall.contains(giteeLine), "生成脚本里有两个下载地址模板行")
    let fallbackText = renderedInstall
        .replacingOccurrences(of: githubLine, with: "GITHUB_ZIP_URL=\"\(missingURL)\"")
        .replacingOccurrences(of: giteeLine, with: "GITEE_ZIP_URL=\"file://\(fakeZip.path)\"")
    let fallbackPath = baseTmp.appendingPathComponent("fallback-install.sh").path
    try? fallbackText.write(toFile: fallbackPath, atomically: true, encoding: .utf8)
    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fallbackPath)
    let fallbackDir = baseTmp.appendingPathComponent("fallback-install")
    let fallbackRun = runInstallShTool("/bin/bash", [fallbackPath, "--install-dir", fallbackDir.path, "--no-open"])
    tb.expect(fallbackRun.ok, "GitHub 失败时回退 Gitee 成功：\(fallbackRun.output)")
    tb.expect(fallbackRun.output.contains("GitHub 下载失败，改用 Gitee 镜像"), "回退时给出提示")
    tb.expect(installedVersion(fallbackDir.appendingPathComponent("tShot.app")) == fakeVersion, "回退 Gitee 后装上的版本正确")
    let bothFailText = fallbackText.replacingOccurrences(of: "GITEE_ZIP_URL=\"file://\(fakeZip.path)\"", with: "GITEE_ZIP_URL=\"\(missingURL)\"")
    let bothFailPath = baseTmp.appendingPathComponent("bothfail-install.sh").path
    try? bothFailText.write(toFile: bothFailPath, atomically: true, encoding: .utf8)
    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bothFailPath)
    let bothFailDir = baseTmp.appendingPathComponent("bothfail-install")
    let bothFailRun = runInstallShTool("/bin/bash", [bothFailPath, "--install-dir", bothFailDir.path, "--no-open"])
    tb.expect(!bothFailRun.ok && bothFailRun.output.contains("都下载失败"), "两个源都失败时报错明确")
    tb.expect(!appExists(bothFailDir.appendingPathComponent("tShot.app")), "两个源都失败时不安装")

    // MARK: - 3j) 守护层（watchdog）running 标记：结束旧 tShot 后清掉属于它的 / 已死的标记
    // 路径约定：$HOME/Library/Application Support/tShot/watchdog/running.json（direct 非沙盒）。
    // 用临时 HOME + PATH 里注入假 pgrep / pkill / osascript 实跑生成的 install.sh（不碰真实 tShot / /Applications）；
    // HOME 故意带空格，覆盖路径带空格时的引号处理。

    let fakeBin = baseTmp.appendingPathComponent("wd-fake-bin")
    let fakeState = baseTmp.appendingPathComponent("wd-fake-state")
    try? fm.createDirectory(at: fakeBin, withIntermediateDirectories: true)
    try? fm.createDirectory(at: fakeState, withIntermediateDirectories: true)
    let pgrepAliveFile = fakeState.appendingPathComponent("pgrep-alive")
    let osaModeFile = fakeState.appendingPathComponent("osascript-mode")
    let fakeLogFile = fakeState.appendingPathComponent("calls.log")
    func writeFakeTool(_ name: String, _ body: String) {
        let path = fakeBin.appendingPathComponent(name)
        try? Data(("#!/bin/bash\n" + body + "\n").utf8).write(to: path)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
    }
    let launchctlModeFile = fakeState.appendingPathComponent("launchctl-mode")
    // 假 launchctl：记录调用（应带 bootout gui/<uid>/io.github.gabinlin1990.tshot.watchdog）；
    // mode=fail → 退出非 0（模拟 agent 没登记 / 已卸载 / 被拒），验证安装不中断
    writeFakeTool("launchctl", """
    echo "launchctl $*" >> "$FAKE_WD_STATE/calls.log"
    mode="$(cat "$FAKE_WD_STATE/launchctl-mode" 2>/dev/null || echo ok)"
    if [ "$mode" = "fail" ]; then echo "Boot-out failed: 113: Could not find specified service" >&2; exit 113; fi
    exit 0
    """)
    // 假 pgrep：状态文件非空 → 打印里面的 pid（= 「正在运行的 tShot」）并退出 0；否则退出 1
    writeFakeTool("pgrep", """
    echo "pgrep $*" >> "$FAKE_WD_STATE/calls.log"
    if [ -s "$FAKE_WD_STATE/pgrep-alive" ]; then cat "$FAKE_WD_STATE/pgrep-alive"; exit 0; fi
    exit 1
    """)
    // 假 pkill：记录调用，把所有「tShot 进程」清掉（SIGTERM，不走正常退出 → 不会自己删标记）
    writeFakeTool("pkill", """
    echo "pkill $*" >> "$FAKE_WD_STATE/calls.log"
    : > "$FAKE_WD_STATE/pgrep-alive"
    exit 0
    """)
    // 假 osascript：mode=quit → 正常退出（清空进程 + 像真 app 的 applicationWillTerminate 那样删 running 标记）；
    // mode=ignore → 不退出（迫使脚本走 pkill 兜底）
    writeFakeTool("osascript", """
    echo "osascript $*" >> "$FAKE_WD_STATE/calls.log"
    mode="$(cat "$FAKE_WD_STATE/osascript-mode" 2>/dev/null || echo quit)"
    if [ "$mode" = "quit" ]; then
      : > "$FAKE_WD_STATE/pgrep-alive"
      rm -f "$HOME/Library/Application Support/tShot/watchdog/running.json"
    fi
    exit 0
    """)
    func wdEnv(home: URL) -> [String: String] {
        ["HOME": home.path,
         "PATH": "\(fakeBin.path):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")",
         "FAKE_WD_STATE": fakeState.path]
    }
    func makeWDHome(_ name: String) -> URL {
        let home = baseTmp.appendingPathComponent("wd home \(name)")   // 故意带空格
        try? fm.createDirectory(at: home.appendingPathComponent("Applications"), withIntermediateDirectories: true)
        return home
    }
    func wdMarkerURL(_ home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/tShot/watchdog/running.json")
    }
    func setAlive(_ pids: [String]) { try? Data(pids.joined(separator: "\n").utf8).write(to: pgrepAliveFile) }
    func setOsaMode(_ mode: String) { try? Data(mode.utf8).write(to: osaModeFile) }
    func setLaunchctlMode(_ mode: String) { try? Data(mode.utf8).write(to: launchctlModeFile) }
    func clearFakeLog() { try? Data().write(to: fakeLogFile) }
    func fakeLog() -> String { (try? String(contentsOf: fakeLogFile, encoding: .utf8)) ?? "" }
    func writeMarker(_ marker: URL, _ text: String, createDir: Bool = true) {
        if createDir { try? fm.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true) }
        try? Data(text.utf8).write(to: marker)
    }
    func runWDInstall(home: URL, dryRun: Bool = false) -> InstallShRun {
        var args = [installScript, "--local-zip", fakeZip.path,
                    "--install-dir", home.appendingPathComponent("Applications").path, "--no-open"]
        if dryRun { args.append("--dry-run") }
        return runInstallShTool("/bin/bash", args, env: wdEnv(home: home))
    }
    // 预置一个旧版 tShot.app（让「备份旧版本」这行输出出现，用来验证清理发生在替换之前）
    func seedOldApp(_ home: URL) {
        let old = home.appendingPathComponent("Applications/tShot.app/Contents")
        try? fm.createDirectory(at: old, withIntermediateDirectories: true)
        try? Data("old".utf8).write(to: old.appendingPathComponent("MARKER"))
    }

    // A) 旧 tShot 被 pkill 结束（SIGTERM 不走正常退出）+ 标记 pid = 旧 pid → 删标记、装好新版、其它状态不删
    let homeA = makeWDHome("pkill")
    seedOldApp(homeA)
    let markerA = wdMarkerURL(homeA)
    writeMarker(markerA, "{\"schemaVersion\":1,\"pid\":424242,\"startedAt\":1767000000,\"version\":\"1.0.85\"}")
    let stateA = markerA.deletingLastPathComponent().appendingPathComponent("state.json")
    try? Data("{\"paused\":false,\"relaunchCount\":1}".utf8).write(to: stateA)
    setAlive(["424242"]); setOsaMode("ignore"); setLaunchctlMode("ok"); clearFakeLog()
    let runA = runWDInstall(home: homeA)
    tb.expect(runA.ok, "守护 A：旧 app 被 pkill 后安装成功：\(runA.output)")
    let bootoutArg = "launchctl bootout gui/\(getuid())/io.github.gabinlin1990.tshot.watchdog"
    let logA = fakeLog()
    tb.expect(logA.contains(bootoutArg), "守护 A：调用 launchctl bootout gui/<uid>/io.github.gabinlin1990.tshot.watchdog（实际：\(logA)）")
    tb.expect(logA.contains("osascript") && logA.contains("pkill -x tShot"), "守护 A：先 osascript 请求退出，再 pkill 结束旧进程")
    if let bootIdx = logA.range(of: bootoutArg),
       let osaIdx = logA.range(of: "osascript "),
       let pkillIdx = logA.range(of: "pkill -x tShot") {
        tb.expect(bootIdx.lowerBound < osaIdx.lowerBound && bootIdx.lowerBound < pkillIdx.lowerBound,
                 "守护 A：launchctl bootout 发生在结束旧进程（osascript / pkill）之前")
    } else {
        tb.expect(false, "守护 A：calls.log 里找不到 bootout / osascript / pkill 的先后记录")
    }
    tb.expect(runA.output.contains("已停止守护层 LaunchAgent（io.github.gabinlin1990.tshot.watchdog）"), "守护 A：输出说明已停止守护层 LaunchAgent")
    tb.expect(!fm.fileExists(atPath: markerA.path), "守护 A：running 标记（pid=被结束的旧 pid）已删除")
    tb.expect(runA.output.contains("已清理旧进程的守护层 running 标记（pid 424242）"), "守护 A：输出说明清理了旧进程的 running 标记")
    tb.expect(fm.fileExists(atPath: stateA.path), "守护 A：watchdog 目录里其它状态 state.json 保留不动")
    if let bootOutIdx = runA.output.range(of: "已停止守护层 LaunchAgent"),
       let cleanIdx = runA.output.range(of: "已清理旧进程的守护层 running 标记"),
       let backupIdx = runA.output.range(of: "备份旧版本") {
        tb.expect(bootOutIdx.lowerBound < cleanIdx.lowerBound && cleanIdx.lowerBound < backupIdx.lowerBound,
                 "守护 A：顺序 = 停守护层 → 清 running 标记 → 备份/替换旧版")
    } else {
        tb.expect(false, "守护 A：输出里找不到停守护层 / 清标记 / 备份旧版的提示")
    }
    tb.expect(installedVersion(homeA.appendingPathComponent("Applications/tShot.app")) == fakeVersion, "守护 A：新版本已装上")
    // 替换本身：staging 目录在安装目录同卷，最终 mv 就位（无半装残留已由 3d 覆盖）
    let leftoversA = ((try? fm.contentsOfDirectory(atPath: homeA.appendingPathComponent("Applications").path)) ?? [])
        .filter { $0.contains(".installing.") }
    tb.expect(leftoversA.isEmpty, "守护 A：没有 .installing 残留（实际：\(leftoversA)）")

    // B) 旧 app 没在跑 + 陈旧标记（pid 已不存在）→ 删
    let homeB = makeWDHome("stale")
    let markerB = wdMarkerURL(homeB)
    writeMarker(markerB, "{\"schemaVersion\":1,\"pid\":654321,\"startedAt\":1767000000,\"version\":\"1.0.85\"}")
    setAlive([]); setOsaMode("ignore"); setLaunchctlMode("ok"); clearFakeLog()
    let runB = runWDInstall(home: homeB)
    tb.expect(runB.ok, "守护 B：陈旧标记时安装成功：\(runB.output)")
    tb.expect(!fm.fileExists(atPath: markerB.path), "守护 B：pid 已不存在的陈旧 running 标记被删")
    tb.expect(runB.output.contains("已清理陈旧的守护层 running 标记（pid 654321 已不存在）"), "守护 B：输出说明清理的是陈旧标记")
    tb.expect(installedVersion(homeB.appendingPathComponent("Applications/tShot.app")) == fakeVersion, "守护 B：新版本已装上")
    tb.expect(!fakeLog().contains("pkill"), "守护 B：旧 app 没在跑时不调用 pkill")

    // C) 标记 pid=1（别的活进程）→ 不删、内容不改
    let homeC = makeWDHome("other")
    seedOldApp(homeC)
    let markerC = wdMarkerURL(homeC)
    let otherMarkerText = "{\"schemaVersion\":1,\"pid\":1,\"startedAt\":1767000000,\"version\":\"1.0.85\"}"
    writeMarker(markerC, otherMarkerText)
    setAlive(["424243"]); setOsaMode("ignore"); setLaunchctlMode("ok"); clearFakeLog()
    let runC = runWDInstall(home: homeC)
    tb.expect(runC.ok, "守护 C：标记属于别的活进程时安装仍成功：\(runC.output)")
    tb.expect(fm.fileExists(atPath: markerC.path), "守护 C：pid=1（别的活进程）的 running 标记不删")
    tb.expect(((try? String(contentsOf: markerC, encoding: .utf8)) ?? "") == otherMarkerText, "守护 C：running 标记内容原样不动")
    tb.expect(runC.output.contains("属于仍在运行的进程（pid 1），保留不动"), "守护 C：输出说明保留了标记")
    tb.expect(installedVersion(homeC.appendingPathComponent("Applications/tShot.app")) == fakeVersion, "守护 C：新版本已装上")

    // D) JSON 损坏 → 不删、不报错、安装继续
    let homeD = makeWDHome("badjson")
    let markerD = wdMarkerURL(homeD)
    writeMarker(markerD, "{ this is not json")
    setAlive([]); setOsaMode("ignore"); setLaunchctlMode("ok"); clearFakeLog()
    let runD = runWDInstall(home: homeD)
    tb.expect(runD.ok, "守护 D：标记 JSON 损坏时安装不中断：\(runD.output)")
    tb.expect(fm.fileExists(atPath: markerD.path), "守护 D：JSON 损坏的标记不删")
    tb.expect(((try? String(contentsOf: markerD, encoding: .utf8)) ?? "") == "{ this is not json", "守护 D：损坏标记内容原样不动")
    tb.expect(runD.output.contains("解析不出 pid"), "守护 D：输出提示标记解析不出 pid")
    tb.expect(installedVersion(homeD.appendingPathComponent("Applications/tShot.app")) == fakeVersion, "守护 D：新版本已装上")

    // E) JSON 合法但没有 pid 字段 → 不删、不报错
    let homeE = makeWDHome("nopid")
    let markerE = wdMarkerURL(homeE)
    writeMarker(markerE, "{\"schemaVersion\":1,\"startedAt\":1767000000,\"version\":\"1.0.85\"}")
    setAlive([]); setOsaMode("ignore"); setLaunchctlMode("ok"); clearFakeLog()
    let runE = runWDInstall(home: homeE)
    tb.expect(runE.ok, "守护 E：标记没有 pid 字段时安装不中断：\(runE.output)")
    tb.expect(fm.fileExists(atPath: markerE.path), "守护 E：没有 pid 的标记不删")
    tb.expect(runE.output.contains("解析不出 pid"), "守护 E：输出提示没有 pid")

    // F) 正常退出（app 自己删了标记）→ 无报错、不打印清理提示
    let homeF = makeWDHome("normalquit")
    seedOldApp(homeF)
    let markerF = wdMarkerURL(homeF)
    writeMarker(markerF, "{\"schemaVersion\":1,\"pid\":424244,\"startedAt\":1767000000,\"version\":\"1.0.85\"}")
    setAlive(["424244"]); setOsaMode("quit"); setLaunchctlMode("ok"); clearFakeLog()
    let runF = runWDInstall(home: homeF)
    tb.expect(runF.ok, "守护 F：正常退出后安装成功：\(runF.output)")
    tb.expect(!fm.fileExists(atPath: markerF.path), "守护 F：正常退出（app 删了标记）后没有残留标记")
    tb.expect(!fakeLog().contains("pkill"), "守护 F：正常退出时不调用 pkill")
    tb.expect(!runF.output.contains("守护层 running 标记"), "守护 F：标记已不存在时不打印清理提示")
    tb.expect(installedVersion(homeF.appendingPathComponent("Applications/tShot.app")) == fakeVersion, "守护 F：新版本已装上")

    // G) 从来没有 running 标记（全新安装）→ 无报错
    let homeG = makeWDHome("nomarker")
    setAlive([]); setOsaMode("ignore"); setLaunchctlMode("ok"); clearFakeLog()
    let runG = runWDInstall(home: homeG)
    tb.expect(runG.ok, "守护 G：没有 running 标记时安装成功：\(runG.output)")
    tb.expect(!fm.fileExists(atPath: wdMarkerURL(homeG).path), "守护 G：不凭空创建 running 标记或 watchdog 目录")
    tb.expect(!fm.fileExists(atPath: wdMarkerURL(homeG).deletingLastPathComponent().path), "守护 G：watchdog 目录不创建")

    // H) 路径含空格 + JSON 带空白 / 换行格式（pretty-printed）也能解析 → 陈旧标记照样删
    let homeH = makeWDHome("whitespace")
    let markerH = wdMarkerURL(homeH)
    writeMarker(markerH, "{\n  \"schemaVersion\" : 1,\n  \"version\" : \"1.0.85\",\n  \"pid\" : 765432 ,\n  \"startedAt\" : 1767000000.5\n}\n")
    setAlive([]); setOsaMode("ignore"); setLaunchctlMode("ok"); clearFakeLog()
    let runH = runWDInstall(home: homeH)
    tb.expect(runH.ok, "守护 H：带空格的 HOME 路径 + 格式化 JSON 安装成功：\(runH.output)")
    tb.expect(!fm.fileExists(atPath: markerH.path), "守护 H：格式化 JSON 里的 pid 也能解析，陈旧标记被删")

    // I) --dry-run 不碰 running 标记
    let homeI = makeWDHome("dryrun")
    let markerI = wdMarkerURL(homeI)
    writeMarker(markerI, "{\"schemaVersion\":1,\"pid\":654322,\"startedAt\":1767000000,\"version\":\"1.0.85\"}")
    setAlive([]); setOsaMode("ignore"); setLaunchctlMode("ok"); clearFakeLog()
    let runI = runWDInstall(home: homeI, dryRun: true)
    tb.expect(runI.ok, "守护 I：--dry-run 成功：\(runI.output)")
    tb.expect(fm.fileExists(atPath: markerI.path), "守护 I：--dry-run 不改动 running 标记")

    // J) 多个旧 tShot 进程，标记 pid = 其中一个 → 删（pid 列表逐个比对）
    let homeJ = makeWDHome("multipid")
    let markerJ = wdMarkerURL(homeJ)
    writeMarker(markerJ, "{\"schemaVersion\":1,\"pid\":424246,\"startedAt\":1767000000,\"version\":\"1.0.85\"}")
    setAlive(["424245", "424246"]); setOsaMode("ignore"); setLaunchctlMode("ok"); clearFakeLog()
    let runJ = runWDInstall(home: homeJ)
    tb.expect(runJ.ok, "守护 J：多个旧 pid 时安装成功：\(runJ.output)")
    tb.expect(!fm.fileExists(atPath: markerJ.path), "守护 J：标记 pid 命中多个旧 pid 之一 → 删除")

    // K) launchctl bootout 失败（agent 没登记 / 已卸载 / 被拒）→ 不报错、不中断安装，running 标记照清
    let homeK = makeWDHome("bootoutfail")
    seedOldApp(homeK)
    let markerK = wdMarkerURL(homeK)
    writeMarker(markerK, "{\"schemaVersion\":1,\"pid\":424247,\"startedAt\":1767000000,\"version\":\"1.0.85\"}")
    setAlive(["424247"]); setOsaMode("ignore"); setLaunchctlMode("fail"); clearFakeLog()
    let runK = runWDInstall(home: homeK)
    tb.expect(runK.ok, "守护 K：launchctl bootout 失败时安装不中断：\(runK.output)")
    tb.expect(fakeLog().contains("launchctl bootout gui/\(getuid())/io.github.gabinlin1990.tshot.watchdog"), "守护 K：仍然尝试了 bootout")
    tb.expect(!runK.output.contains("已停止守护层 LaunchAgent"), "守护 K：bootout 失败时不谎报已停止（保持安静）")
    tb.expect(!fm.fileExists(atPath: markerK.path), "守护 K：bootout 失败也照样清掉 running 标记")
    tb.expect(installedVersion(homeK.appendingPathComponent("Applications/tShot.app")) == fakeVersion, "守护 K：新版本已装上")

    // L) 自定义 --install-dir（非标准位置）→ 不碰 LaunchAgent / running 标记 / 正在运行的 tShot
    let homeL = makeWDHome("customdir")
    let markerL = wdMarkerURL(homeL)
    writeMarker(markerL, "{\"schemaVersion\":1,\"pid\":654323,\"startedAt\":1767000000,\"version\":\"1.0.85\"}")
    setAlive(["424248"]); setOsaMode("ignore"); setLaunchctlMode("ok"); clearFakeLog()
    let portableDir = homeL.appendingPathComponent("portable-install")
    let runL = runInstallShTool("/bin/bash", [installScript, "--local-zip", fakeZip.path, "--install-dir", portableDir.path, "--no-open"], env: wdEnv(home: homeL))
    tb.expect(runL.ok && installedVersion(portableDir.appendingPathComponent("tShot.app")) == fakeVersion, "守护 L：自定义 --install-dir 安装成功：\(runL.output)")
    tb.expect(!fakeLog().contains("launchctl") && !fakeLog().contains("pkill") && !fakeLog().contains("osascript"), "守护 L：自定义安装目录不调用 launchctl / osascript / pkill")
    tb.expect(fm.fileExists(atPath: markerL.path), "守护 L：自定义安装目录不动 running 标记")

    // MARK: - 4) 发版脚本接线

    // MARK: - 4) 发版脚本接线

    let makeRelease = repoFile("scripts/make-release.sh")
    tb.expect(makeRelease.contains("bash scripts/render-install.sh \"$VER\" \"$SHA\" \"$INSTALL_SH\""), "make-release.sh 用真实版本号 + zip sha256 渲染 install.sh")
    tb.expect(makeRelease.contains("INSTALL_SH=\"build/release/install.sh\""), "make-release.sh 产物路径 build/release/install.sh")
    tb.expect(makeRelease.contains("grep -qx \"TSHOT_VERSION=\\\"${VER}\\\"\" \"$INSTALL_SH\""), "make-release.sh 断言内嵌版本号")
    tb.expect(makeRelease.contains("grep -qx \"TSHOT_SHA256=\\\"${SHA}\\\"\" \"$INSTALL_SH\""), "make-release.sh 断言内嵌 sha256")
    tb.expect(makeRelease.contains("bash -n \"$INSTALL_SH\""), "make-release.sh 断言 install.sh 语法")
    tb.expect(makeRelease.contains("store 变体不应生成 install.sh"), "make-release.sh store 变体断言不生成 install.sh")
    // direct 的渲染必须放在 store 分支 return（exit 0）之后：store 走不到渲染
    let storeExitRange = makeRelease.range(of: "exit 0\nfi\n\necho \"==> 打包 zip\"")
    let renderRange = makeRelease.range(of: "scripts/render-install.sh")
    tb.expect(storeExitRange != nil && renderRange != nil && storeExitRange!.lowerBound < renderRange!.lowerBound,
             "make-release.sh 渲染 install.sh 只在 direct 分支（store exit 之后）")

    let releaseConf = repoFile("scripts/release.conf")
    tb.expect(releaseConf.contains("RELEASE_ASSETS=(\"build/release/${PROJECT_NAME}-{version}.zip\" \"build/release/appcast.json\" \"build/release/install.sh\")"),
             "release.conf direct 资产包含 install.sh")
    if let storeRange = releaseConf.range(of: "  store)"),
       let storeEnd = releaseConf.range(of: ";;", range: storeRange.upperBound..<releaseConf.endIndex) {
        let storeBlock = String(releaseConf[storeRange.lowerBound..<storeEnd.lowerBound])
        tb.expect(!storeBlock.contains("install.sh"), "release.conf store 变体资产不含 install.sh")
    } else {
        tb.expect(false, "release.conf 找不到 store) 分支")
    }

    let releaseSh = repoFile("scripts/release.sh")
    tb.expect(releaseSh.contains("INSTALL_ASSET"), "release.sh 找到 install.sh 资产并校验")
    tb.expect(releaseSh.contains("[ ! -x \"$INSTALL_ASSET\" ]"), "release.sh 断言 install.sh 可执行")
    tb.expect(releaseSh.contains("bash -n \"$INSTALL_ASSET\""), "release.sh 断言 install.sh 语法")
    tb.expect(releaseSh.contains("grep -qx \"TSHOT_VERSION=\\\"${NEXT_VERSION}\\\"\" \"$INSTALL_ASSET\""), "release.sh 断言 install.sh 内嵌版本 = 本次发版版本")
    tb.expect(releaseSh.contains("grep -qx \"TSHOT_SHA256=\\\"${ZIP_ASSET_SHA}\\\"\" \"$INSTALL_ASSET\""), "release.sh 断言 install.sh 内嵌 SHA-256 = zip 实际 SHA-256")
    tb.expect(releaseSh.contains("store 变体不应发布 install.sh"), "release.sh 断言 store 不发布 install.sh")
    // 校验发生在提交 / 打 tag 之前（失败可回滚文档、不产生 release 提交）
    let installCheckRange = releaseSh.range(of: "# install.sh 发布校验")
    let commitRange = releaseSh.range(of: "step \"提交并打 tag $TAG\"")
    tb.expect(installCheckRange != nil && commitRange != nil && installCheckRange!.lowerBound < commitRange!.lowerBound,
             "release.sh 的 install.sh 校验在提交 / 打 tag 之前")

    // MARK: - 5) 文档

    let readme = repoFile("README.md")
    tb.expect(readme.contains("releases/latest/download/install.sh"), "README 有一行安装命令")
    tb.expect(readme.contains("curl -fsSL https://github.com/gabinlin1990/tShot/releases/latest/download/install.sh | bash"), "README 给出一行 curl | bash")
    tb.expect(readme.contains("direct"), "README 说明装的是 direct 版")
    let readmeEN = repoFile("README.en.md")
    tb.expect(readmeEN.contains("curl -fsSL https://github.com/gabinlin1990/tShot/releases/latest/download/install.sh | bash"), "README.en 给出一行 curl | bash")
    tb.expect(readmeEN.contains("direct"), "README.en 说明装的是 direct 版")
    let releaseDoc = repoFile("docs/RELEASE.md")
    tb.expect(releaseDoc.contains("install.sh"), "docs/RELEASE.md 记录 install.sh 资产")
    tb.expect(releaseDoc.contains("scripts/install.sh"), "docs/RELEASE.md 记录模板 scripts/install.sh")

    if tb.failures == 0 {
        print("✅ 一行安装脚本 install.sh \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 一行安装脚本 install.sh \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
