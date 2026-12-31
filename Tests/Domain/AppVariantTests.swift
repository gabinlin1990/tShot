import Foundation

private let tb = TestBed("AppVariantTests.swift")

/// 双变体（direct 非沙盒直发 / store App Store 沙盒）静态自检：
/// - AppVariant 纯逻辑（编译条件映射、更新器开关）；
/// - 两套 entitlements（store = 沙盒 + 无 network.client；direct = 无 app-sandbox 的最小 entitlements）；
/// - Info.plist 文件夹用途说明 + 11 个 .lproj 本地化；
/// - 发版脚本（make-release.sh / release.conf / release.sh / test.sh）的变体开关与断言；
/// - 源码编译裁剪（UpdateSupport / UpdateConfig / UpdateTexts 在 store 下不编译，各入口 `#if !TSHOT_STORE`）。
func runAppVariantTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    func repoFile(_ relativePath: String) -> String {
        (try? String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)) ?? ""
    }
    func repoExists(_ relativePath: String) -> Bool {
        FileManager.default.fileExists(atPath: repoRoot.appendingPathComponent(relativePath).path)
    }
    func plistDict(_ relativePath: String) -> [String: Any]? {
        guard let data = try? Data(contentsOf: repoRoot.appendingPathComponent(relativePath)),
              let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
            return nil
        }
        return obj as? [String: Any]
    }

    // MARK: - 1) AppVariant 纯逻辑

    tb.expectEqual(AppVariant.allCases, [.direct, .store], "变体集合 = direct + store")
    tb.expectEqual(AppVariant.direct.rawValue, "direct", "direct rawValue")
    tb.expectEqual(AppVariant.store.rawValue, "store", "store rawValue")
    // 测试构建不带 TSHOT_STORE → 默认变体是 direct
    tb.expectEqual(AppVariant.current, .direct, "默认编译条件（无 TSHOT_STORE）→ direct")
    tb.expect(AppVariant.isDirect, "isDirect")
    tb.expect(!AppVariant.isStore, "测试构建 isStore == false")
    tb.expect(AppVariant.updaterEnabled(for: .direct), "direct 启用更新器")
    tb.expect(!AppVariant.updaterEnabled(for: .store), "store 关闭更新器")
    tb.expect(AppVariant.updaterEnabled, "当前（direct）构建启用更新器")
    tb.expectEqual(AppVariant.storeCompilationCondition, "TSHOT_STORE", "store 编译条件名")
    tb.expectEqual(AppVariant.storeEntitlementsPath, "tShot.entitlements", "store entitlements 路径")
    tb.expectEqual(AppVariant.directEntitlementsPath, "Config/tShot.direct.entitlements", "direct entitlements 路径")
    tb.expectEqual(AppVariant.store.entitlementsPath, "tShot.entitlements", "变体 → entitlements（store）")
    tb.expectEqual(AppVariant.direct.entitlementsPath, "Config/tShot.direct.entitlements", "变体 → entitlements（direct）")

    // MARK: - 2) entitlements

    tb.expect(repoExists("tShot.entitlements"), "存在 store/default entitlements（tShot.entitlements）")
    tb.expect(repoExists("Config/tShot.direct.entitlements"), "存在 direct entitlements（Config/tShot.direct.entitlements）")

    let storeEnt = plistDict("tShot.entitlements")
    tb.expect(storeEnt != nil, "tShot.entitlements 是合法 plist")
    if let storeEnt {
        tb.expectEqual(storeEnt["com.apple.security.app-sandbox"] as? Bool, true, "store: app-sandbox=true")
        tb.expectEqual(storeEnt["com.apple.security.files.user-selected.read-write"] as? Bool, true, "store: user-selected read-write")
        tb.expectEqual(storeEnt["com.apple.security.files.bookmarks.app-scope"] as? Bool, true, "store: bookmarks.app-scope")
        tb.expectEqual(storeEnt["com.apple.security.files.downloads.read-write"] as? Bool, true, "store: downloads read-write")
        tb.expectEqual(storeEnt["com.apple.security.device.audio-input"] as? Bool, true, "store: audio-input")
        tb.expectEqual(storeEnt["com.apple.security.device.camera"] as? Bool, true, "store: camera")
        tb.expect(storeEnt["com.apple.security.network.client"] == nil, "store: 不带 network.client（更新器已裁剪）")
        tb.expectEqual(storeEnt.count, 6, "store: entitlements 恰好 6 项")
    }

    let directEnt = plistDict("Config/tShot.direct.entitlements")
    tb.expect(directEnt != nil, "Config/tShot.direct.entitlements 是合法 plist")
    if let directEnt {
        tb.expect(directEnt["com.apple.security.app-sandbox"] == nil, "direct: 无 app-sandbox")
        for sandboxKey in [
            "com.apple.security.files.user-selected.read-write",
            "com.apple.security.files.bookmarks.app-scope",
            "com.apple.security.files.downloads.read-write",
            "com.apple.security.device.audio-input",
            "com.apple.security.device.camera",
            "com.apple.security.network.client",
        ] {
            tb.expect(directEnt[sandboxKey] == nil, "direct: 无沙盒专属键 \(sandboxKey)")
        }
        tb.expectEqual(directEnt.count, 0, "direct: 最小 entitlements（空 dict，Hardened Runtime 由签名设置负责）")
    }

    let projectFile = repoFile("tShot.xcodeproj/project.xcproj")
    tb.expect(projectFile.contains("\"CODE_SIGN_ENTITLEMENTS\": \"tShot.entitlements\""), "工程默认 entitlements 仍是 tShot.entitlements（默认 Debug/测试不变）")
    tb.expect(projectFile.contains("\"ENABLE_APP_SANDBOX\": \"YES\""), "工程默认 ENABLE_APP_SANDBOX=YES")
    tb.expect(projectFile.contains("\"PRODUCT_BUNDLE_IDENTIFIER\": \"io.github.gabinlin1990.tshot\""), "工程 bundle id 唯一且不变")
    tb.expect(!projectFile.contains("TSHOT_STORE"), "工程默认不注入 TSHOT_STORE（默认编译 = direct）")
    let bundleIdOccurrences = projectFile.components(separatedBy: "\"PRODUCT_BUNDLE_IDENTIFIER\": \"io.github.gabinlin1990.tshot\"").count - 1
    tb.expectEqual(bundleIdOccurrences, 1, "两个变体共用同一个 bundle id（单 target，工程里只出现一次）")

    // MARK: - 3) Info.plist + 11 个 lproj

    let info = plistDict("Config/Info.plist")
    tb.expect(info != nil, "Config/Info.plist 是合法 plist")
    if let info {
        for key in ["NSDesktopFolderUsageDescription", "NSDocumentsFolderUsageDescription", "NSDownloadsFolderUsageDescription"] {
            let value = info[key] as? String ?? ""
            tb.expect(value.contains("tShot"), "Info.plist 含非空 \(key)")
        }
        tb.expect((info["NSMicrophoneUsageDescription"] as? String ?? "").contains("tShot"), "Info.plist 仍含 NSMicrophoneUsageDescription")
        tb.expect((info["NSCameraUsageDescription"] as? String ?? "").contains("tShot"), "Info.plist 仍含 NSCameraUsageDescription")
        tb.expectEqual(info["CFBundleIdentifier"] as? String, "$(PRODUCT_BUNDLE_IDENTIFIER)", "Info.plist bundle id 走工程变量（两变体共用）")
        tb.expect(info["LSUIElement"] == nil, "Info.plist 不设 LSUIElement（代码 activationPolicy accessory）")
    }

    let lprojRoot = repoRoot.appendingPathComponent("tShot")
    let lprojDirs = ((try? FileManager.default.contentsOfDirectory(at: lprojRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
        .filter { $0.pathExtension == "lproj" }
    tb.expectEqual(lprojDirs.count, 11, "11 个 .lproj（de/en/es/fr/it/ja/ko/pt-BR/ru/zh-Hans/zh-Hant）")

    let infoKeys = ["CFBundleDisplayName", "NSMicrophoneUsageDescription", "NSCameraUsageDescription",
                    "NSDesktopFolderUsageDescription", "NSDocumentsFolderUsageDescription", "NSDownloadsFolderUsageDescription"]
    var missingUsage: [String] = []
    var emptyUsage: [String] = []
    func localizedValues(in contents: String) -> [String: String] {
        var values: [String: String] = [:]
        for line in contents.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("\""), let eq = trimmed.range(of: "\" = \""),
                  let end = trimmed.range(of: "\";", options: .backwards) else { continue }
            let key = String(trimmed[trimmed.index(after: trimmed.startIndex)..<eq.lowerBound])
            let value = String(trimmed[eq.upperBound..<end.lowerBound])
            values[key] = value
        }
        return values
    }
    var zhDesktopValue = ""
    for dir in lprojDirs {
        let file = dir.appendingPathComponent("InfoPlist.strings")
        let contents = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let values = localizedValues(in: contents)
        for key in infoKeys {
            if let v = values[key] {
                if v.isEmpty { emptyUsage.append("\(dir.lastPathComponent):\(key)") }
            } else {
                missingUsage.append("\(dir.lastPathComponent):\(key)")
            }
        }
        if dir.lastPathComponent == "zh-Hans.lproj" { zhDesktopValue = values["NSDesktopFolderUsageDescription"] ?? "" }
    }
    tb.expect(missingUsage.isEmpty, "所有 .lproj/InfoPlist.strings 都有 6 个 key（缺：\(missingUsage.prefix(3))）")
    tb.expect(emptyUsage.isEmpty, "所有本地化用途说明非空（空：\(emptyUsage.prefix(3))）")
    tb.expect(zhDesktopValue.contains("桌面"), "zh-Hans 桌面用途说明是中文译文")

    // MARK: - 3b) 单实例保护（两个变体共用；不再依赖 AppUpdaterCore）

    tb.expectEqual(SingleInstanceGuard.otherInstancePIDs(ourPID: 100, bundleIdentifier: "io.github.gabinlin1990.tshot",
                                                         running: [(100, "io.github.gabinlin1990.tshot"),
                                                                   (200, "io.github.gabinlin1990.tshot"),
                                                                   (300, "com.apple.finder")]),
                   [200], "同 bundle id 的其它实例 PID（排除自己与别的 App）")
    tb.expectEqual(SingleInstanceGuard.otherInstancePIDs(ourPID: 100, bundleIdentifier: "tShot",
                                                         running: [(101, nil), (102, "tShot"), (103, "tShotTests")]),
                   [102], "不同 / 空 bundle id 不误杀")
    tb.expectEqual(SingleInstanceGuard.otherInstancePIDs(ourPID: 100, bundleIdentifier: nil,
                                                         running: [(101, nil)]), [], "bundle id 缺失 → 不收任何实例")
    tb.expectEqual(SingleInstanceGuard.otherInstancePIDs(ourPID: 100, bundleIdentifier: "",
                                                         running: [(101, "")]), [], "空 bundle id → 不收任何实例")

    // MARK: - 4) 发版 / 测试脚本的变体开关

    let makeRelease = repoFile("scripts/make-release.sh")
    tb.expect(makeRelease.contains("--variant"), "make-release.sh 支持 --variant")
    tb.expect(makeRelease.contains("VARIANT=\"${VARIANT:-direct}\""), "make-release.sh 默认变体 direct（兼容现有发版）")
    tb.expect(makeRelease.contains("Config/tShot.direct.entitlements"), "make-release.sh direct 用 Config/tShot.direct.entitlements")
    tb.expect(makeRelease.contains("Config/tShot.direct.entitlements"), "make-release.sh 用 Config/tShot.direct.entitlements")
    tb.expect(makeRelease.contains("ROOT_DIR=\"$(pwd)\""), "make-release.sh 把 entitlements 转绝对路径（命令行设置会漏到 SwiftPM 包目标）")
    tb.expect(makeRelease.contains("ENABLE_APP_SANDBOX=\"NO\""), "make-release.sh direct 关沙盒")
    tb.expect(makeRelease.contains("ENABLE_APP_SANDBOX=\"YES\""), "make-release.sh store 开沙盒")
    tb.expect(makeRelease.contains("SWIFT_ACTIVE_COMPILATION_CONDITIONS=\"TSHOT_STORE\""), "make-release.sh store 注入 TSHOT_STORE")
    tb.expect(makeRelease.contains("nm \"$STORE_BINARY\""), "make-release.sh store 自检：二进制无更新器符号")
    tb.expect(makeRelease.contains("tShot-appcast-v1|gabinlin1990/tShot/releases|gitee.com/api/v5"), "make-release.sh store 自检：二进制无更新源字符串")
    tb.expect(makeRelease.contains("build/store-release"), "make-release.sh store 产物目录 build/store-release")
    tb.expect(makeRelease.contains("tShot-${VER}-store.zip"), "make-release.sh store zip 名带 -store")
    tb.expect(makeRelease.contains("com.apple.security.network.client"), "make-release.sh 断言 store 无 network.client")
    tb.expect(makeRelease.contains("com.apple.security.app-sandbox"), "make-release.sh 断言两个变体的 app-sandbox 状态")
    tb.expect(makeRelease.contains("Apple Distribution"), "make-release.sh store 默认签名身份 Apple Distribution")
    tb.expect(makeRelease.contains("完成（store 变体）"), "make-release.sh store 分支独立收尾（不打 appcast）")
    tb.expect(makeRelease.contains("store 版不生成 appcast"), "make-release.sh 明示 store 不生成 appcast / 不发布")

    let releaseConf = repoFile("scripts/release.conf")
    tb.expect(releaseConf.contains("VARIANT=\"${VARIANT:-direct}\""), "release.conf 变体默认 direct")
    tb.expect(releaseConf.contains("--variant direct"), "release.conf direct BUILD_CMD 传 --variant direct")
    tb.expect(releaseConf.contains("--variant store"), "release.conf store BUILD_CMD 传 --variant store")
    tb.expect(releaseConf.contains("build/store-release/${PROJECT_NAME}-{version}-store.zip"), "release.conf store 资产路径")

    let releaseSh = repoFile("scripts/release.sh")
    tb.expect(releaseSh.contains("--variant)"), "release.sh 解析 --variant")
    tb.expect(releaseSh.contains("export VARIANT"), "release.sh 把 VARIANT 传给配置 / 打包脚本")
    tb.expect(releaseSh.contains("SKIP_PUBLISH=1"), "release.sh store 强制跳过发布")

    let testSh = repoFile("scripts/test.sh")
    tb.expect(testSh.contains("-D TSHOT_STORE"), "test.sh 额外 typecheck store 变体（-D TSHOT_STORE）")

    // MARK: - 5) 源码编译裁剪（store 下更新器入口全部关掉）

    let wrapped = repoFile("tShot/App/UpdateSupport.swift")
    tb.expect(wrapped.hasPrefix("// store 变体（-D TSHOT_STORE）"), "UpdateSupport.swift 顶部写明 store 裁剪")
    tb.expect(wrapped.contains("#if !TSHOT_STORE\nimport Foundation"), "UpdateSupport.swift 整体包在 #if !TSHOT_STORE")
    tb.expect(wrapped.hasSuffix("#endif\n"), "UpdateSupport.swift 以 #endif 收尾")
    tb.expect(repoFile("tShot/Domain/UpdateConfig.swift").contains("#if !TSHOT_STORE"), "UpdateConfig.swift 包在 #if !TSHOT_STORE")
    tb.expect(repoFile("tShot/Domain/UpdateTexts.swift").contains("#if !TSHOT_STORE"), "UpdateTexts.swift 包在 #if !TSHOT_STORE")

    let appDelegate = repoFile("tShot/App/AppDelegate.swift")
    tb.expect(!appDelegate.contains("import AppUpdaterCore"), "AppDelegate：不再 import AppUpdaterCore（单实例保护改用本地 SingleInstanceGuard）")
    tb.expect(appDelegate.contains("SingleInstanceGuard.otherInstancePIDs"), "AppDelegate：单实例保护走本地 SingleInstanceGuard（两变体共用）")
    tb.expect(appDelegate.contains("#if !TSHOT_STORE\n    var updateItem = NSMenuItem()\n#endif"), "AppDelegate：updateItem 属性受保护")
    tb.expect(appDelegate.contains("#if !TSHOT_STORE\n        // 启动后延迟 1.5 秒检查更新"), "AppDelegate：启动自动检查受保护")
    tb.expect(appDelegate.contains("#if !TSHOT_STORE\n        updateItem = NSMenuItem("), "AppDelegate：菜单项创建受保护")

    let appDelegateMenu = repoFile("tShot/App/AppDelegate+Menu.swift")
    tb.expect(appDelegateMenu.contains("#if !TSHOT_STORE\n        updateItem.title = L10n.t(\"检查更新…\""), "AppDelegate+Menu：检查更新标题受保护")
    tb.expect(appDelegateMenu.contains("#if !TSHOT_STORE\n    // MARK: - 检查更新"), "AppDelegate+Menu：menuCheckForUpdates 受保护")

    let appDelegateUIHelper = repoFile("tShot/App/AppDelegate+UIHelper.swift")
    tb.expect(appDelegateUIHelper.contains("#if !TSHOT_STORE\n        case .checkForUpdates:"), "AppDelegate+UIHelper：checkForUpdates 转发受保护")

    let uiHelper = repoFile("tShot/Capabilities/UIHelper/UIHelper.swift")
    tb.expect(uiHelper.contains("#if !TSHOT_STORE\n        // 「检查更新…」由主进程的 UpdateSupport"), "UIHelper：onCheckForUpdates 接线受保护")
    let uiHelperMessages = repoFile("tShot/Capabilities/UIHelper/UIHelperMessages.swift")
    tb.expect(uiHelperMessages.contains("#if !TSHOT_STORE\n        /// 设置里点「检查更新…」"), "UIHelperMessages：checkForUpdates 事件受保护")

    let settingsPages = repoFile("tShot/UI/SettingsWindowController+Pages.swift")
    tb.expect(settingsPages.contains("#if !TSHOT_STORE\n        sections.append(makeSection(L10n.t(\"更新\", \"Updates\")"), "设置页：更新分区整体受保护")
    let settings = repoFile("tShot/UI/SettingsWindowController.swift")
    tb.expect(settings.contains("#if !TSHOT_STORE\n    /// 「检查更新…」按钮"), "设置窗：onCheckForUpdates 属性受保护")
    tb.expect(settings.contains("#if !TSHOT_STORE\n    /// 设置 → 通用 → 更新：「自动检查并提醒更新」开关"), "设置窗：updateReminderToggled 受保护")
    tb.expect(settings.contains("#if !TSHOT_STORE\n        _updateReminderCheckbox?.state = UpdateSupport.autoRemindersEnabled"), "设置窗：windowDidBecomeKey 同步受保护")
    tb.expect(settings.contains("#if !TSHOT_STORE\n    /// 设置 → 通用 → 更新 → 「检查更新…」"), "设置窗：checkForUpdatesFromSettings 受保护")

    // 扫全部 App 源码：引用 UpdateSupport / UpdaterController 的文件都必须带 `#if !TSHOT_STORE`
    // 且 UpdateConfig / UpdateTexts 只允许出现在被整体包住的三个文件里。
    let appRoot = repoRoot.appendingPathComponent("tShot")
    var swiftFiles: [URL] = []
    if let enumerator = FileManager.default.enumerator(at: appRoot, includingPropertiesForKeys: nil) {
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            swiftFiles.append(url)
        }
    }
    tb.expect(swiftFiles.count > 100, "扫到 App 源码文件（\(swiftFiles.count) 个）")
    var unguardedUpdaterReferences: [String] = []
    var strayConfigReferences: [String] = []
    // AppVariant.swift 只在注释里提到这些类型名（说明文档），不是代码引用
    let wrappedBasenames: Set<String> = ["UpdateSupport.swift", "UpdateConfig.swift", "UpdateTexts.swift", "AppVariant.swift"]
    for url in swiftFiles {
        let name = url.lastPathComponent
        let contents = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let referencesUpdater = contents.contains("UpdateSupport") || contents.contains("UpdaterController")
        if referencesUpdater, !wrappedBasenames.contains(name), !contents.contains("#if !TSHOT_STORE") {
            unguardedUpdaterReferences.append(name)
        }
        if (contents.contains("UpdateConfig") || contents.contains("UpdateTexts")), !wrappedBasenames.contains(name) {
            strayConfigReferences.append(name)
        }
    }
    tb.expect(unguardedUpdaterReferences.isEmpty, "引用更新器的文件都带 #if !TSHOT_STORE（漏：\(unguardedUpdaterReferences)）")
    tb.expect(strayConfigReferences.isEmpty, "UpdateConfig / UpdateTexts 只在受保护的三个文件里被引用（漏：\(strayConfigReferences)）")

    if tb.failures == 0 {
        print("✅ AppVariant \(tb.checks) 项断言全部通过")
    } else {
        print("❌ AppVariant \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
