import CoreGraphics
import Darwin
import Foundation

private let tb = TestBed("OCRTests.swift")

// OCR 能力层单测：纯几何换算、阅读顺序、结果拼文本、能力入口（mock 引擎注入）

private func cfgCheckOCRBarcodeURL(_ code: OCRBarcode) {
    tb.expect(code.url?.absoluteString == code.payload, "http(s) 条码内容 → 可打开链接")
}

private func oLine(_ text: String, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat,
                   confidence: Float = 0.9) -> OCRTextLine {
    OCRTextLine(text: text, confidence: confidence,
                boundingBox: CGRect(x: x, y: y, width: w, height: h))
}

/// 同步桥接一个 async 闭包（测试用，不依赖 XCTest）
private func oAwait<T>(_ operation: @escaping @Sendable () async throws -> T) -> Result<T, Error> {
    let semaphore = DispatchSemaphore(value: 0)
    var result: Result<T, Error>!
    Task.detached {
        do { result = .success(try await operation()) }
        catch { result = .failure(error) }
        semaphore.signal()
    }
    semaphore.wait()
    return result
}

/// 带等待上限的同步桥接（防超时 / 取消路径若卡住把整个测试挂死）
private func oAwaitBounded<T>(_ seconds: TimeInterval = 5,
                              _ operation: @escaping @Sendable () async throws -> T)
    -> (result: Result<T, Error>?, elapsed: TimeInterval) {
    let semaphore = DispatchSemaphore(value: 0)
    var result: Result<T, Error>!
    let started = Date()
    Task.detached {
        do { result = .success(try await operation()) }
        catch { result = .failure(error) }
        semaphore.signal()
    }
    let waited = semaphore.wait(timeout: .now() + seconds)
    let elapsed = Date().timeIntervalSince(started)
    return (waited == .success ? result : nil, elapsed)
}

/// 造一张最小的合法 CGImage
private func oMakeImage(width: Int = 8, height: Int = 8) -> CGImage {
    let ctx = CGContext(
        data: nil, width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    return ctx.makeImage()!
}

private struct MockOCRRecognizer: OCRRecognizing {
    var name: String = "mock"
    var isAvailable: Bool = true
    var lines: [OCRTextLine] = []
    var failure: Error?
    func recognizeText(in image: CGImage, options: OCROptions) async throws -> OCRResult {
        if let failure { throw failure }
        return OCRResult(lines: lines, engine: name)
    }
}

/// 跑 OCR 能力层单测，返回失败断言数（0 = 全过）
func runOCRTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: - 归一化框 → 选区视图坐标（同是左下原点：只缩放 + 平移）
    // ============================================================

    let selection = CGRect(x: 100, y: 50, width: 400, height: 200)
    let mapped = OCRGeometry.viewRect(
        forNormalizedBox: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25),
        selection: selection
    )
    tb.expectClose(mapped.minX, 200, "视图 x 平移+缩放")
    tb.expectClose(mapped.minY, 150, "视图 y 平移+缩放")
    tb.expectClose(mapped.width, 200, "视图宽度按选区宽缩放")
    tb.expectClose(mapped.height, 50, "视图高度按选区高缩放")

    // 整框 → 正好等于选区
    tb.expectEqual(OCRGeometry.viewRect(forNormalizedBox: CGRect(x: 0, y: 0, width: 1, height: 1),
                                      selection: selection), selection, "整图框 → 等于选区")

    // ============================================================
    // MARK: - 归一化框 → 图像像素矩形（左下原点 → 左上原点，要翻 Y）
    // ============================================================

    let imageSize = CGSize(width: 800, height: 600)
    let pixel = OCRGeometry.pixelRect(
        forNormalizedBox: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25),
        imageSize: imageSize
    )
    tb.expectClose(pixel.minX, 200, "像素 x")
    tb.expectClose(pixel.minY, 150, "像素 y 翻转：1 - (0.5+0.25) = 0.25 → 150")
    tb.expectClose(pixel.width, 400, "像素宽")
    tb.expectClose(pixel.height, 150, "像素高")

    // 贴在左下角（y=0）的框 → 像素图里的最底部
    let bottomBox = OCRGeometry.pixelRect(
        forNormalizedBox: CGRect(x: 0, y: 0, width: 0.5, height: 0.5),
        imageSize: imageSize
    )
    tb.expectClose(bottomBox.minY, 300, "左下角框 → 翻转后落在图像下半部")
    tb.expectClose(bottomBox.maxY, 600, "贴着图像底边")

    // ============================================================
    // MARK: - 阅读顺序（上→下，同行左→右）
    // ============================================================

    // 两行两列，乱序传入
    let lineA = oLine("左上", x: 0.10, y: 0.80, w: 0.20, h: 0.08)
    let lineB = oLine("右上", x: 0.55, y: 0.82, w: 0.20, h: 0.08)   // 同一行，略高一点
    let lineC = oLine("左下", x: 0.10, y: 0.50, w: 0.20, h: 0.08)
    let lineD = oLine("右下", x: 0.55, y: 0.50, w: 0.20, h: 0.08)
    let ordered = OCRGeometry.readingOrder([lineD, lineB, lineC, lineA])
    tb.expectEqual(ordered.map(\.text), ["左上", "右上", "左下", "右下"], "两行两列排序")

    // 单行多段：按 x 从左到右
    let left = oLine("A", x: 0.1, y: 0.4, w: 0.1, h: 0.05)
    let right = oLine("B", x: 0.7, y: 0.4, w: 0.1, h: 0.05)
    tb.expectEqual(OCRGeometry.readingOrder([right, left]).map(\.text), ["A", "B"], "同一行内左→右")

    // 垂直中心差超过半行高 → 不算同一行
    let upper = oLine("上", x: 0.5, y: 0.60, w: 0.1, h: 0.05)   // midY 0.625
    let lower = oLine("下", x: 0.1, y: 0.50, w: 0.1, h: 0.05)   // midY 0.525
    tb.expectEqual(OCRGeometry.readingOrder([lower, upper]).map(\.text), ["上", "下"], "不同行按上→下")

    // 空 / 单行原样返回
    tb.expectEqual(OCRGeometry.readingOrder([]).count, 0, "空列表")
    tb.expectEqual(OCRGeometry.readingOrder([lineA]), [lineA], "单行原样")

    // 多栏文章（两栏各 ≥4 行、行宽参差、中间有宽栏缝）→ 先读完左栏再读右栏，不再左右交错
    let colL1 = oLine("左1", x: 0.08, y: 0.80, w: 0.38, h: 0.05)
    let colL2 = oLine("左2", x: 0.08, y: 0.70, w: 0.40, h: 0.05)
    let colL3 = oLine("左3", x: 0.08, y: 0.60, w: 0.33, h: 0.05)
    let colL4 = oLine("左4", x: 0.08, y: 0.50, w: 0.22, h: 0.05)
    let colR1 = oLine("右1", x: 0.55, y: 0.80, w: 0.40, h: 0.05)
    let colR2 = oLine("右2", x: 0.55, y: 0.70, w: 0.36, h: 0.05)
    let colR3 = oLine("右3", x: 0.55, y: 0.60, w: 0.41, h: 0.05)
    let colR4 = oLine("右4", x: 0.55, y: 0.50, w: 0.25, h: 0.05)
    let columns = OCRGeometry.readingOrder([colR3, colL2, colR1, colL4, colL1, colR4, colL3, colR2])
    tb.expectEqual(columns.map(\.text), ["左1", "左2", "左3", "左4", "右1", "右2", "右3", "右4"],
                 "两栏文章 → 按栏读（左栏读完再右栏）")

    // 表格（左列标签宽度参差、右列单元格等宽）→ 不拆栏，仍按行读
    let tblL1 = oLine("标签一", x: 0.05, y: 0.80, w: 0.25, h: 0.05)
    let tblL2 = oLine("标签二", x: 0.05, y: 0.70, w: 0.15, h: 0.05)
    let tblL3 = oLine("标签三", x: 0.05, y: 0.60, w: 0.20, h: 0.05)
    let tblL4 = oLine("标签四", x: 0.05, y: 0.50, w: 0.18, h: 0.05)
    let tblR1 = oLine("值1", x: 0.60, y: 0.80, w: 0.20, h: 0.05)
    let tblR2 = oLine("值2", x: 0.60, y: 0.70, w: 0.20, h: 0.05)
    let tblR3 = oLine("值3", x: 0.60, y: 0.60, w: 0.20, h: 0.05)
    let tblR4 = oLine("值4", x: 0.60, y: 0.50, w: 0.20, h: 0.05)
    let table = OCRGeometry.readingOrder([tblR1, tblL1, tblR2, tblL2, tblR3, tblL3, tblR4, tblL4])
    tb.expectEqual(table.map(\.text), ["标签一", "值1", "标签二", "值2", "标签三", "值3", "标签四", "值4"],
                 "表格（一侧行宽整齐）→ 仍按行读")

    // 行数太少（每栏不到 4 行）不拆栏
    let shortCol = OCRGeometry.readingOrder([lineA, lineB, lineC, lineD])
    tb.expectEqual(shortCol.map(\.text), ["左上", "右上", "左下", "右下"], "每栏 2 行的小片段 → 按行读")

    // ============================================================
    // MARK: - OCRResult.text（按阅读顺序拼行）
    // ============================================================

    let result = OCRResult(lines: [lineD, lineB, lineC, lineA], engine: "mock")
    tb.expectEqual(result.text, "左上\n右上\n左下\n右下", "结果拼文本按阅读顺序")
    tb.expectEqual(OCRResult(lines: [], engine: "mock").text, "", "没识别到文字 → 空串")
    tb.expectEqual(result.linesInReadingOrder.map(\.text), ["左上", "右上", "左下", "右下"], "linesInReadingOrder")

    // ============================================================
    // MARK: - 选项默认值
    // ============================================================

    let options = OCROptions.default
    tb.expectEqual(options.languages, OCRLanguage.defaultIdentifiers, "默认语言 = 全部主流语言")
    tb.expect(options.languages.contains("zh-Hans") && options.languages.contains("zh-Hant")
              && options.languages.contains("en-US") && options.languages.contains("ja-JP")
              && options.languages.contains("ko-KR") && options.languages.contains("fr-FR")
              && options.languages.contains("de-DE") && options.languages.contains("es-ES")
              && options.languages.contains("ru-RU"), "默认包含中（简繁）/ 英 / 日 / 韩 / 法 / 德 / 西 / 俄等主流语言")
    tb.expectEqual(OCRLanguage.allCases.count, Set(OCRLanguage.allCases.map(\.rawValue)).count, "OCR 语言标识不重复")
    tb.expect(OCRLanguage.allCases.allSatisfy { !$0.displayName.isEmpty }, "每种 OCR 语言都有自称")
    tb.expectEqual(OCRLanguage.normalized(["xx-XX", "ja-JP", "en-US", "ja-JP"]), ["en-US", "ja-JP"],
                   "语言归一：过滤未知 / 去重 / 目录顺序")
    tb.expectEqual(OCRLanguage.normalized([]), OCRLanguage.defaultIdentifiers, "空列表回退默认全部主流语言")
    tb.expectEqual(OCRLanguage.normalized(["xx-XX"]), OCRLanguage.defaultIdentifiers, "全未知也回退默认")
    tb.expectEqual(OCRLanguage.effectiveLanguages(requested: ["zh-Hans", "ja-JP", "xx-XX"],
                                                  supported: ["zh-Hans", "en-US"]),
                   ["zh-Hans"], "按当前系统 Vision 支持列表过滤")
    tb.expectEqual(OCRLanguage.effectiveLanguages(requested: ["nl-NL"], supported: ["zh-Hans", "en-US"]),
                   ["en-US"], "所选语言全不支持 → 回退英文")
    tb.expectEqual(OCRLanguage.effectiveLanguages(requested: ["nl-NL"], supported: ["zh-Hans"]),
                   ["zh-Hans"], "没有英文支持时取第一个支持语言")
    tb.expectEqual(OCRLanguage.effectiveLanguages(requested: ["en-US"], supported: []),
                   ["en-US"], "支持列表未知（空）→ 原样传归一结果")
    tb.expectEqual(options.level, .accurate, "默认精确档")
    tb.expect(options.usesLanguageCorrection, "默认开语言校正")
    tb.expect(options.automaticallyDetectsLanguage, "默认开自动语言检测")
    tb.expectEqual(options.minimumTextHeight, 0, "默认不限最小高度")

    // ============================================================
    // MARK: - OCRService（能力入口 + 引擎注入）
    // ============================================================

    let image = oMakeImage()
    let expectedLines = [lineA]
    let mock = MockOCRRecognizer(lines: expectedLines)
    let service = OCRService(recognizer: mock)

    switch oAwait({ try await service.recognizeText(in: image) }) {
    case .success(let value):
        tb.expectEqual(value.lines, expectedLines, "通过能力入口拿到 mock 引擎的结果")
        tb.expectEqual(value.engine, "mock", "结果带引擎名")
    case .failure(let error):
        tb.expect(false, "mock 识别不该失败：\(error)")
    }

    // 引擎不可用 → OCRError.engineUnavailable
    let unavailable = OCRService(recognizer: MockOCRRecognizer(name: "mock", isAvailable: false))
    switch oAwait({ try await unavailable.recognizeText(in: image) }) {
    case .success:
        tb.expect(false, "不可用引擎不该返回成功")
    case .failure(let error):
        tb.expectEqual(error as? OCRError, .engineUnavailable("mock"), "不可用引擎抛 engineUnavailable")
    }

    // 引擎内部失败 → 原样透传 OCRError
    let failing = OCRService(recognizer: MockOCRRecognizer(failure: OCRError.recognitionFailed("boom")))
    switch oAwait({ try await failing.recognizeText(in: image) }) {
    case .success:
        tb.expect(false, "失败引擎不该返回成功")
    case .failure(let error):
        tb.expectEqual(error as? OCRError, .recognitionFailed("boom"), "识别失败透传")
    }

    // OCR 错误描述不空
    tb.expect(OCRError.engineUnavailable("mask").errorDescription?.contains("mask") == true, "错误描述含引擎名")
    tb.expect(OCRError.recognitionFailed("boom").errorDescription?.contains("boom") == true, "错误描述含原因")
    tb.expectEqual(OCRError.dependencyRequirementUnmet("请升级").errorDescription, "请升级", "依赖不满足的错误描述原样透出提示")

    // ============================================================
    // MARK: - 依赖库 / 最低系统版本（OCRDependency）
    // ============================================================

    tb.expectEqual(OCRDependency.libraryName, "Vision.framework", "依赖库名")
    tb.expectEqual(OCRDependency.minimumOSVersionText, "14.0", "最低系统版本显示 14.0")
    tb.expectEqual(OCRDependency.versionText(OperatingSystemVersion(majorVersion: 14, minorVersion: 2, patchVersion: 1)),
                 "14.2.1", "带修订号的版本显示三段")
    tb.expectEqual(OCRDependency.versionText(OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)),
                 "14.0", "无修订号只显示两段")
    tb.expect(OCRDependency.meetsMinimum(OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)),
            "14.0 恰好满足最低版本")
    tb.expect(OCRDependency.meetsMinimum(OperatingSystemVersion(majorVersion: 14, minorVersion: 2, patchVersion: 0)),
            "14.2 满足最低版本")
    tb.expect(OCRDependency.meetsMinimum(OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0)),
            "15.0 满足最低版本")
    tb.expect(!OCRDependency.meetsMinimum(OperatingSystemVersion(majorVersion: 13, minorVersion: 9, patchVersion: 0)),
            "13.9 低于最低版本")
    tb.expect(!OCRDependency.meetsMinimum(OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0),
                                        minimum: OperatingSystemVersion(majorVersion: 14, minorVersion: 1, patchVersion: 0)),
            "同主版本比较次版本")
    tb.expect(OCRDependency.isSupported(current: OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)),
            "当前 14.0 → 支持")
    tb.expect(!OCRDependency.isSupported(current: OperatingSystemVersion(majorVersion: 13, minorVersion: 6, patchVersion: 0)),
            "当前 13.6 → 不支持")

    // 版本不足时给用户的提示：带依赖库、最低版本、当前版本；满足时无提示
    let unsupportedMessage = OCRDependency.unsupportedMessage(
        current: OperatingSystemVersion(majorVersion: 13, minorVersion: 6, patchVersion: 0)
    )
    tb.expect(unsupportedMessage?.contains(OCRDependency.libraryName) == true, "提示含依赖库名")
    tb.expect(unsupportedMessage?.contains(OCRDependency.minimumOSVersionText) == true, "提示含最低版本")
    tb.expect(unsupportedMessage?.contains("13.6") == true, "提示含当前版本")
    tb.expect(OCRDependency.unsupportedMessage(
        current: OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)) == nil,
        "版本满足时无提示文案")

    // OCRService：依赖不满足时调用前直接抛 dependencyRequirementUnmet（带升级提示），不调用引擎
    let blocked = OCRService(recognizer: MockOCRRecognizer(lines: expectedLines),
                             dependencyFailure: { "请先升级 macOS" })
    tb.expect(!blocked.isAvailable, "依赖不满足 → isAvailable 为 false")
    tb.expect(service.isAvailable, "依赖满足且引擎可用 → isAvailable 为 true")
    switch oAwait({ try await blocked.recognizeText(in: image) }) {
    case .success:
        tb.expect(false, "依赖不满足不该返回成功")
    case .failure(let error):
        tb.expectEqual(error as? OCRError, .dependencyRequirementUnmet("请先升级 macOS"),
                     "依赖不满足抛 dependencyRequirementUnmet")
    }

    // ============================================================
    // MARK: - 进度提示浮窗位置（progressHUDFrame）
    // ============================================================

    let hudScreen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let hudSize = CGSize(width: 156, height: 40)

    // 常规：贴选区上方居中
    let midSel = CGRect(x: 500, y: 300, width: 400, height: 200)
    let midHUD = OCRGeometry.progressHUDFrame(selectionScreen: midSel, screen: hudScreen, size: hudSize)
    tb.expectClose(midHUD.width, 156, "HUD 宽 = 给定宽")
    tb.expectClose(midHUD.height, 40, "HUD 高 = 给定高")
    tb.expectClose(midHUD.midX, midSel.midX, "水平居中于选区")
    tb.expectClose(midHUD.minY, midSel.maxY + 12, "贴在选区上方 12 点")

    // 选区贴顶：上方放不下 → 翻到下方
    let topSel = CGRect(x: 500, y: 820, width: 400, height: 70)
    let topHUD = OCRGeometry.progressHUDFrame(selectionScreen: topSel, screen: hudScreen, size: hudSize)
    tb.expectClose(topHUD.maxY, topSel.minY - 12, "上方放不下 → 翻到选区下方 12 点")

    // 选区贴左 / 贴右：水平夹在屏幕内（边距 8）
    let leftSel = CGRect(x: 0, y: 300, width: 60, height: 100)
    let leftHUD = OCRGeometry.progressHUDFrame(selectionScreen: leftSel, screen: hudScreen, size: hudSize)
    tb.expectClose(leftHUD.minX, 8, "左边挤不下 → 夹到左边距 8")
    let rightSel = CGRect(x: 1400, y: 300, width: 40, height: 100)
    let rightHUD = OCRGeometry.progressHUDFrame(selectionScreen: rightSel, screen: hudScreen, size: hudSize)
    tb.expectClose(rightHUD.maxX, 1440 - 8, "右边挤不下 → 夹到右边距 8")

    // 选区几乎占满整屏（上下都没地方）：仍夹在屏幕内、尺寸不变
    let fullSel = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let fullHUD = OCRGeometry.progressHUDFrame(selectionScreen: fullSel, screen: hudScreen, size: hudSize)
    tb.expectEqual(fullHUD.size, hudSize, "占满屏时尺寸不变")
    tb.expect(fullHUD.minX >= 8 - 0.0001 && fullHUD.maxX <= 1440 - 8 + 0.0001
            && fullHUD.minY >= 8 - 0.0001 && fullHUD.maxY <= 900 - 8 + 0.0001, "占满屏时仍夹在屏幕边距 8 内")

    // ============================================================
    // MARK: - OCR 选项存储（OCROptionsStore：精度档位持久化）
    // ============================================================

    let suiteName = "tShot.tests.ocrOptions"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)

    tb.expectEqual(OCROptionsStore.selectableLevels, [.accurate, .fast], "可选精度档位：精确、快速")
    tb.expectEqual(OCROptionsStore.load(defaults: defaults), .accurate, "没保存过 → 默认精确档")

    // 默认整套选项：精度用默认，其余字段沿用 OCROptions.default
    let defaultOptions = OCROptionsStore.options(defaults: defaults)
    tb.expectEqual(defaultOptions.level, .accurate, "默认 options 精度 = 精确")
    tb.expectEqual(defaultOptions.languages, OCRLanguage.defaultIdentifiers, "默认 options 语言 = 全部主流语言")
    tb.expect(defaultOptions.usesLanguageCorrection, "默认 options 保留语言校正")

    // 保存快速档 → 读回快速档，其它字段不动
    OCROptionsStore.save(.fast, defaults: defaults)
    tb.expectEqual(OCROptionsStore.load(defaults: defaults), .fast, "保存快速 → 读回快速")
    let fastOptions = OCROptionsStore.options(defaults: defaults)
    tb.expectEqual(fastOptions.level, .fast, "options 精度跟保存的走")
    tb.expectEqual(fastOptions.languages, OCRLanguage.defaultIdentifiers, "改精度不影响其它选项")
    tb.expect(fastOptions.usesLanguageCorrection, "改精度不影响语言校正")

    // 保存识别语言 → 读回；保存精度不覆盖语言
    OCROptionsStore.saveLanguages(["ja-JP", "en-US", "ja-JP", "xx-XX"], defaults: defaults)
    tb.expectEqual(OCROptionsStore.loadLanguages(defaults: defaults), ["en-US", "ja-JP"], "保存语言去重 / 过滤未知 / 目录顺序")
    tb.expectEqual(OCROptionsStore.options(defaults: defaults).languages, ["en-US", "ja-JP"], "options 语言跟保存的走")
    tb.expectEqual(OCROptionsStore.load(defaults: defaults), .fast, "保存语言不覆盖精度")
    OCROptionsStore.save(.accurate, defaults: defaults)
    tb.expectEqual(OCROptionsStore.loadLanguages(defaults: defaults), ["en-US", "ja-JP"], "保存精度不覆盖语言")
    OCROptionsStore.saveLanguages([], defaults: defaults)
    tb.expectEqual(OCROptionsStore.loadLanguages(defaults: defaults), OCRLanguage.defaultIdentifiers, "保存空语言 → 回退默认")

    // 老快照只有 level（没有 languages 字段）→ 语言回退默认
    let oldSnapshot = Data(#"{"version":1,"level":"fast"}"#.utf8)
    defaults.set(oldSnapshot, forKey: OCROptionsStore.persistenceKey)
    tb.expectEqual(OCROptionsStore.load(defaults: defaults), .fast, "老快照仍能读精度")
    tb.expectEqual(OCROptionsStore.loadLanguages(defaults: defaults), OCRLanguage.defaultIdentifiers, "老快照缺语言字段 → 默认")

    // 切回精确档
    OCROptionsStore.save(.accurate, defaults: defaults)
    tb.expectEqual(OCROptionsStore.load(defaults: defaults), .accurate, "切回精确 → 读回精确")

    // 存储里是莫名其妙的字符串 → 回退默认精确档（不崩）
    defaults.set("turbo", forKey: "tShot.ocr.level")
    tb.expectEqual(OCROptionsStore.load(defaults: defaults), .accurate, "未知值 → 回退默认精确档")

    // 字符串键互转
    tb.expectEqual(OCROptionsStore.string(from: .accurate), "accurate", "精确 → accurate")
    tb.expectEqual(OCROptionsStore.string(from: .fast), "fast", "快速 → fast")
    tb.expectEqual(OCROptionsStore.level(from: "accurate"), .accurate, "accurate → 精确")
    tb.expectEqual(OCROptionsStore.level(from: "fast"), .fast, "fast → 快速")
    tb.expect(OCROptionsStore.level(from: "turbo") == nil, "未知字符串 → nil")

    // 中文名（设置窗口长名 / 菜单短名）非空且两档不同
    tb.expect(!OCROptionsStore.title(for: .accurate).isEmpty && !OCROptionsStore.title(for: .fast).isEmpty, "长名非空")
    tb.expect(OCROptionsStore.title(for: .accurate) != OCROptionsStore.title(for: .fast), "两档长名不同")
    tb.expect(OCROptionsStore.shortTitle(for: .accurate) == L10n.t("精确", "Accurate") && OCROptionsStore.shortTitle(for: .fast) == L10n.t("快速", "Fast"), "短名：精确 / 快速（当前语言）")

    defaults.removePersistentDomain(forName: suiteName)

    // ============================================================
    // MARK: - 首次响应降级策略（精确档超时 → 先出快速结果）
    // ============================================================

    tb.expect(OCRFirstResponsePolicy.shouldDegradeOnTimeout(configuredLevel: .accurate), "精确档超时 → 降级先出快速结果")
    tb.expect(!OCRFirstResponsePolicy.shouldDegradeOnTimeout(configuredLevel: .fast), "快速档不降级")
    tb.expectEqual(OCRFirstResponsePolicy.fallbackDelay, 3.0, "降级等待时间默认 3 秒")

    // ============================================================
    // MARK: - OCR 子进程隔离（OCRHelper）：入口判定 + 请求/响应编解码
    // ============================================================

    tb.expect(OCRHelper.shouldRun(arguments: ["tShot", "--ocr-helper", "/tmp/req.json"]), "带 --ocr-helper 走子进程入口")
    tb.expect(!OCRHelper.shouldRun(arguments: ["tShot"]), "普通启动不走子进程入口")

    let helperOptions = OCROptions(languages: ["zh-Hans", "en-US"], level: .fast,
                                   usesLanguageCorrection: false, automaticallyDetectsLanguage: true,
                                   minimumTextHeight: 0.02)
    let helperRequest = OCRHelper.makeRequest(inputPath: "/tmp/in.png", options: helperOptions)
    tb.expectEqual(OCRHelper.options(from: helperRequest), helperOptions, "OCR options ↔ helper 请求互转无损")
    tb.expectEqual(helperRequest.level, "fast", "档位映射为字符串")

    let helperLines = [oLine("你好", x: 0.1, y: 0.2, w: 0.3, h: 0.4),
                       oLine("world", x: 0.5, y: 0.6, w: 0.2, h: 0.1, confidence: 0.75)]
    switch OCRHelper.decodeResponse(OCRHelper.encodeResponse(lines: helperLines)) {
    case .success(let decoded):
        tb.expectEqual(decoded.count, 2, "响应解码行数")
        tb.expectEqual(decoded[0].text, "你好", "响应解码文本")
        tb.expectClose(CGFloat(decoded[0].confidence), 0.9, "响应解码置信度")
        tb.expectClose(decoded[0].boundingBox.minX, 0.1, "响应解码坐标 x")
        tb.expectClose(decoded[0].boundingBox.height, 0.4, "响应解码坐标 h")
    case .failure(let error):
        tb.expect(false, "ok 响应应能解码：\(error)")
    }
    switch OCRHelper.decodeResponse(OCRHelper.encodeFailure("boom")) {
    case .failure(let error):
        tb.expect(error.localizedDescription.contains("boom"), "失败响应带错误信息")
    case .success:
        tb.expect(false, "ok=false 响应应判失败")
    }
    if case .failure = OCRHelper.decodeResponse(Data("not json".utf8)) {
        tb.expect(true, "乱码输出判失败")
    } else {
        tb.expect(false, "乱码输出应判失败")
    }

    // 原始 RGBA 请求边界：合法布局放行；非法 / 溢出 / 越界一律返回 nil 或抛错（不 trap）
    if let validLayout = OCRHelper.validatedRawLayout(width: 2, height: 2, rowBytes: 8) {
        tb.expectEqual(validLayout.rowBytes, 8, "RGBA 合法布局保留行步长")
        tb.expectEqual(validLayout.byteCount, 16, "RGBA 合法布局总字节数 = rowBytes*height")
    } else {
        tb.expect(false, "合法 2×2 RGBA 布局应通过校验")
    }
    tb.expect(OCRHelper.validatedRawLayout(width: 0, height: 2, rowBytes: 8) == nil, "RGBA 宽 0 → 非法")
    tb.expect(OCRHelper.validatedRawLayout(width: 2, height: 0, rowBytes: 8) == nil, "RGBA 高 0 → 非法")
    tb.expect(OCRHelper.validatedRawLayout(width: -1, height: 2, rowBytes: 8) == nil, "RGBA 负宽 → 非法")
    tb.expect(OCRHelper.validatedRawLayout(width: 2, height: 2, rowBytes: 4) == nil, "RGB 行步长小于 width*4 → 非法")
    tb.expect(OCRHelper.validatedRawLayout(width: Int.max, height: 2, rowBytes: 8) == nil, "width*4 溢出 → 非法")
    tb.expect(OCRHelper.validatedRawLayout(width: 2, height: Int.max, rowBytes: 8) == nil, "rowBytes*height 溢出 → 非法")
    tb.expect(OCRHelper.validatedRawLayout(width: OCRHelper.maxRawDimension + 1, height: 1,
                                           rowBytes: (OCRHelper.maxRawDimension + 1) * 4) == nil,
              "单边超过尺寸上界 → 非法")
    tb.expect(OCRHelper.validatedRawLayout(width: 2, height: 2,
                                           rowBytes: OCRHelper.maxRawByteCount + 1) == nil,
              "行步长超过字节上界 → 非法")
    tb.expect(OCRHelper.validatedRawLayout(width: 4096, height: 4096, rowBytes: 4096 * 4) != nil,
              "常见 4K RGBA 布局仍合法")
    tb.expect(OCRHelper.validatedRawLayout(width: 4096, height: 4096,
                                           rowBytes: OCRHelper.maxRawByteCount) == nil,
              "总字节数超上界 / 溢出 → 非法")

    let rawURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-ocr-test-\(UUID().uuidString).rgba")
    let rawBytes = Data([UInt8](repeating: 255, count: 16))
    if (try? rawBytes.write(to: rawURL)) != nil {
        var rawRequest = OCRHelper.makeRequest(inputPath: rawURL.path, options: helperOptions)
        rawRequest.inputFormat = "rgba"
        rawRequest.rawWidth = 2
        rawRequest.rawHeight = 2
        rawRequest.rawBytesPerRow = 8
        rawRequest.rawBitmapInfo = OCRHelper.rawBitmapInfoValue
        if let image = try? OCRHelper.loadInputImage(from: rawRequest) {
            tb.expectEqual(image.width, 2, "合法 RGBA 请求读回宽")
            tb.expectEqual(image.height, 2, "合法 RGBA 请求读回高")
        } else {
            tb.expect(false, "合法 RGBA 请求应能加载图像")
        }
        rawRequest.rawWidth = Int.max
        do {
            _ = try OCRHelper.loadInputImage(from: rawRequest)
            tb.expect(false, "溢出尺寸的 RGBA 请求应抛错")
        } catch {
            tb.expect(true, "溢出尺寸的 RGBA 请求抛错（不 trap）")
        }
        rawRequest.rawWidth = 2
        rawRequest.rawBytesPerRow = 4
        do {
            _ = try OCRHelper.loadInputImage(from: rawRequest)
            tb.expect(false, "行步长不足的 RGBA 请求应抛错")
        } catch {
            tb.expect(true, "行步长不足的 RGBA 请求抛错（不 trap）")
        }
        try? FileManager.default.removeItem(at: rawURL)
    } else {
        tb.expect(false, "写临时 RGBA 文件失败")
    }

    // ============================================================
    // MARK: - OCR 子进程超时 / 取消 / SIGKILL 升级（HelperProcessController）
    // ============================================================

    let helperEcho = oAwaitBounded {
        try await VisionOCRRecognizer.runHelperProcess(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf 'ocr-ok'"],
            timeout: 5
        )
    }
    switch helperEcho.result {
    case .success(let data)?:
        tb.expectEqual(String(decoding: data, as: UTF8.self), "ocr-ok", "helper 正常子进程返回完整 stdout")
    case .failure(let error)?:
        tb.expect(false, "helper 正常子进程不该失败：\(error)")
    case nil:
        tb.expect(false, "helper 正常子进程超时未返回")
    }

    let helperNoOutput = oAwaitBounded {
        try await VisionOCRRecognizer.runHelperProcess(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "exit 7"],
            timeout: 5
        )
    }
    switch helperNoOutput.result {
    case .failure(let error)?:
        if case .recognitionFailed(let message)? = error as? OCRError {
            tb.expect(message.contains("7"), "子进程无输出失败带退出状态：\(message)")
        } else {
            tb.expect(false, "子进程无输出应抛 recognitionFailed：\(error)")
        }
    case .success?:
        tb.expect(false, "子进程无输出不该返回成功")
    case nil:
        tb.expect(false, "子进程无输出测试超时未返回")
    }

    let helperTimeout = oAwaitBounded(3) {
        try await VisionOCRRecognizer.runHelperProcess(
            executableURL: URL(fileURLWithPath: "/bin/sleep"),
            arguments: ["10"],
            timeout: 0.2
        )
    }
    switch helperTimeout.result {
    case .failure(let error)?:
        tb.expectEqual(error as? OCRError,
                       .recognitionFailed(L10n.t("文字识别子进程被终止。", "The OCR helper was terminated.")),
                       "helper 超时复用终止文案报 OCRError")
        tb.expect(helperTimeout.elapsed < 2.5, "helper 超时后及时返回（\(helperTimeout.elapsed)s）")
    case .success?:
        tb.expect(false, "helper 超时不该返回成功")
    case nil:
        tb.expect(false, "helper 超时测试 3 秒内未返回")
    }

    // SIGTERM 被忽略时：宽限期后 SIGKILL，不泄漏子进程
    let helperPIDFile = FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-ocr-helper-pid-\(UUID().uuidString).txt")
    let helperStubborn = oAwaitBounded(4) {
        try await VisionOCRRecognizer.runHelperProcess(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "echo $$ > \"$1\"; trap '' TERM; while :; do :; done", "sh",
                        helperPIDFile.path],
            timeout: 0.2
        )
    }
    switch helperStubborn.result {
    case .failure(let error)?:
        tb.expectEqual(error as? OCRError,
                       .recognitionFailed(L10n.t("文字识别子进程被终止。", "The OCR helper was terminated.")),
                       "忽略 SIGTERM 的子进程超时仍报终止错误")
    case .success?:
        tb.expect(false, "忽略 SIGTERM 的子进程超时不该成功")
    case nil:
        tb.expect(false, "忽略 SIGTERM 的子进程未能被超时清理（4 秒内未返回）")
    }
    if let pidText = try? String(contentsOf: helperPIDFile, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines), let pid = Int32(pidText) {
        errno = 0
        let alive = kill(pid, 0) == 0 || errno == EPERM
        tb.expect(!alive, "SIGKILL 升级后子进程已退出（pid \(pid)）")
    } else {
        tb.expect(false, "未拿到忽略 SIGTERM 子进程的 pid")
    }
    try? FileManager.default.removeItem(at: helperPIDFile)

    // 运行中取消 → 终止子进程并抛 CancellationError
    let cancelSemaphore = DispatchSemaphore(value: 0)
    var cancelResult: Result<Data, Error>?
    let cancelTask = Task {
        do {
            let data = try await VisionOCRRecognizer.runHelperProcess(
                executableURL: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["10"],
                timeout: 10
            )
            cancelResult = .success(data)
        } catch {
            cancelResult = .failure(error)
        }
        cancelSemaphore.signal()
    }
    Thread.sleep(forTimeInterval: 0.2)
    let cancelStarted = Date()
    cancelTask.cancel()
    let cancelWaited = cancelSemaphore.wait(timeout: .now() + 3) == .success
    let cancelElapsed = Date().timeIntervalSince(cancelStarted)
    tb.expect(cancelWaited, "helper 运行中取消 3 秒内返回")
    if cancelWaited {
        switch cancelResult {
        case .failure(let error)?:
            tb.expect(error is CancellationError, "helper 运行中取消抛 CancellationError")
        default:
            tb.expect(false, "helper 运行中取消不该成功")
        }
        tb.expect(cancelElapsed < 2.5, "取消后及时终止子进程（\(cancelElapsed)s）")
    } else {
        tb.expect(false, "取消路径略过")
        tb.expect(false, "取消计时略过")
    }

    // 启动前/中立即取消：不泄漏 continuation，也不启动（或立刻清掉）子进程
    let immediateSemaphore = DispatchSemaphore(value: 0)
    var immediateResult: Result<Data, Error>?
    let immediateTask = Task {
        do {
            let data = try await VisionOCRRecognizer.runHelperProcess(
                executableURL: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["10"],
                timeout: 10
            )
            immediateResult = .success(data)
        } catch {
            immediateResult = .failure(error)
        }
        immediateSemaphore.signal()
    }
    immediateTask.cancel()
    let immediateWaited = immediateSemaphore.wait(timeout: .now() + 3) == .success
    tb.expect(immediateWaited, "helper 启动前/中取消 3 秒内返回")
    if immediateWaited {
        switch immediateResult {
        case .failure(let error)?:
            tb.expect(error is CancellationError, "helper 启动前/中取消抛 CancellationError")
        default:
            tb.expect(false, "helper 启动前/中取消不该成功")
        }
    } else {
        tb.expect(false, "启动前取消略过")
    }

    // 取消与快速完成竞态：只 resume 一次（双 resume 会崩），结果为完整输出或 CancellationError
    let raceSemaphore = DispatchSemaphore(value: 0)
    var raceResult: Result<Data, Error>?
    let raceTask = Task {
        do {
            let data = try await VisionOCRRecognizer.runHelperProcess(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "printf ok"],
                timeout: 5
            )
            raceResult = .success(data)
        } catch {
            raceResult = .failure(error)
        }
        raceSemaphore.signal()
    }
    raceTask.cancel()
    let raceWaited = raceSemaphore.wait(timeout: .now() + 3) == .success
    tb.expect(raceWaited, "helper 取消/完成竞态 3 秒内返回")
    if raceWaited {
        switch raceResult {
        case .success(let data)?:
            tb.expectEqual(String(decoding: data, as: UTF8.self), "ok", "取消竞态命中完成时输出完整")
        case .failure(let error)?:
            tb.expect(error is CancellationError, "取消竞态命中取消时抛 CancellationError")
        case nil:
            tb.expect(false, "取消竞态无结果")
        }
    } else {
        tb.expect(false, "取消竞态略过")
    }

    // ============================================================
    // MARK: - OCR helper 直启鉴权（纵深防御）：父进程同文件 + 私有请求校验
    // ============================================================

    let trustSelf = FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-ocr-trust-self-\(UUID().uuidString).bin")
    let trustOther = FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-ocr-trust-other-\(UUID().uuidString).bin")
    let trustLink = FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-ocr-trust-link-\(UUID().uuidString).bin")
    if (try? Data([1]).write(to: trustSelf)) != nil,
       (try? Data([2]).write(to: trustOther)) != nil {
        try? FileManager.default.createSymbolicLink(at: trustLink, withDestinationURL: trustSelf)
        tb.expect(OCRHelper.isTrustedParent(parentPath: trustSelf.path, ownPath: trustSelf.path),
                  "父进程可执行文件与自身同一文件 → 信任")
        tb.expect(OCRHelper.isTrustedParent(parentPath: trustLink.path, ownPath: trustSelf.path),
                  "同文件经符号链接 → 按文件身份仍信任")
        tb.expect(!OCRHelper.isTrustedParent(parentPath: trustOther.path, ownPath: trustSelf.path),
                  "不同可执行文件 → 拒绝")
        tb.expect(!OCRHelper.isTrustedParent(parentPath: nil, ownPath: trustSelf.path),
                  "缺父进程可执行路径 → 拒绝")
        tb.expect(!OCRHelper.isTrustedParent(parentPath: trustSelf.path, ownPath: ""),
                  "自身可执行路径为空 → 拒绝")
    } else {
        tb.expect(false, "创建信任测试临时文件失败")
    }
    try? FileManager.default.removeItem(at: trustSelf)
    try? FileManager.default.removeItem(at: trustOther)
    try? FileManager.default.removeItem(at: trustLink)

    tb.expect(OCRHelper.isTrustedHelperContext(environment: [OCRHelper.envKey: "1"], parentPID: getpid()),
              "环境标记 + 父进程指向同一可执行文件 → helper 上下文鉴权通过")
    tb.expect(!OCRHelper.isTrustedHelperContext(environment: [:], parentPID: getpid()),
              "缺少 helper 环境标记 → 鉴权拒绝")
    tb.expect(!OCRHelper.isTrustedHelperContext(environment: [OCRHelper.envKey: "1"], parentPID: 1),
              "父进程可执行文件不是自身（launchd 直启）→ 鉴权拒绝")

    if let authWorkDir = try? VisionOCRRecognizer.makePrivateWorkDirectory() {
        let authInputURL = authWorkDir.appendingPathComponent("input.rgba")
        let authInputData = Data([UInt8](repeating: 255, count: 16))
        let authRequestURL = authWorkDir.appendingPathComponent("request.json")
        let authRequest = OCRHelper.makeRequest(inputPath: authInputURL.path, options: helperOptions)
        var authSetupOK = true
        do {
            try VisionOCRRecognizer.writePrivateFile(authInputData, to: authInputURL)
            try VisionOCRRecognizer.writePrivateFile(JSONEncoder().encode(authRequest), to: authRequestURL)
        } catch {
            authSetupOK = false
            tb.expect(false, "写私有 helper 请求/输入失败：\(error)")
        }
        if authSetupOK {
            if let loaded = try? OCRHelper.loadValidatedRequest(atPath: authRequestURL.path) {
                tb.expectEqual(loaded.inputPath, authInputURL.path, "0700/0600 私有请求通过校验并解码")
                tb.expectEqual(loaded.level, authRequest.level, "私有请求字段完整")
            } else {
                tb.expect(false, "合法私有 helper 请求应通过校验")
                tb.expect(false, "合法私有 helper 请求字段略过")
            }

            try? FileManager.default.setAttributes([.posixPermissions: 0o644],
                                                   ofItemAtPath: authRequestURL.path)
            tb.expect((try? OCRHelper.loadValidatedRequest(atPath: authRequestURL.path)) == nil,
                      "0644 请求文件被拒绝")
            try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                   ofItemAtPath: authRequestURL.path)

            try? FileManager.default.setAttributes([.posixPermissions: 0o644],
                                                   ofItemAtPath: authInputURL.path)
            tb.expect((try? OCRHelper.loadValidatedRequest(atPath: authRequestURL.path)) == nil,
                      "0644 输入图被拒绝")
            try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                   ofItemAtPath: authInputURL.path)

            let authLinkURL = authWorkDir.appendingPathComponent("link.json")
            try? FileManager.default.createSymbolicLink(at: authLinkURL, withDestinationURL: authRequestURL)
            tb.expect((try? OCRHelper.loadValidatedRequest(atPath: authLinkURL.path)) == nil,
                      "符号链接请求被拒绝")

            let authInputLinkURL = authWorkDir.appendingPathComponent("input-link.rgba")
            try? FileManager.default.createSymbolicLink(at: authInputLinkURL, withDestinationURL: authInputURL)
            let authInputLinkReqURL = authWorkDir.appendingPathComponent("input-link.json")
            let authInputLinkReq = OCRHelper.makeRequest(inputPath: authInputLinkURL.path, options: helperOptions)
            if let linkReqData = try? JSONEncoder().encode(authInputLinkReq),
               (try? VisionOCRRecognizer.writePrivateFile(linkReqData, to: authInputLinkReqURL)) != nil {
                tb.expect((try? OCRHelper.loadValidatedRequest(atPath: authInputLinkReqURL.path)) == nil,
                          "符号链接输入图被拒绝")
            } else {
                tb.expect(false, "写符号链接输入请求失败")
            }

            let authOutsideURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("tshot-ocr-outside-\(UUID().uuidString).rgba")
            if (try? authInputData.write(to: authOutsideURL)) != nil {
                try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                       ofItemAtPath: authOutsideURL.path)
                let outsideReqURL = authWorkDir.appendingPathComponent("outside.json")
                let outsideReq = OCRHelper.makeRequest(inputPath: authOutsideURL.path, options: helperOptions)
                if let outsideData = try? JSONEncoder().encode(outsideReq),
                   (try? VisionOCRRecognizer.writePrivateFile(outsideData, to: outsideReqURL)) != nil {
                    tb.expect((try? OCRHelper.loadValidatedRequest(atPath: outsideReqURL.path)) == nil,
                              "工作目录外的输入路径被拒绝")
                } else {
                    tb.expect(false, "写工作目录外输入请求失败")
                }
                try? FileManager.default.removeItem(at: authOutsideURL)
            } else {
                tb.expect(false, "写工作目录外测试输入失败")
            }

            tb.expect((try? OCRHelper.loadValidatedRequest(atPath: "request.json")) == nil,
                      "相对请求路径被拒绝")

            try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                   ofItemAtPath: authWorkDir.path)
            tb.expect((try? OCRHelper.loadValidatedRequest(atPath: authRequestURL.path)) == nil,
                      "工作目录 0755 被拒绝")
            try? FileManager.default.setAttributes([.posixPermissions: 0o700],
                                                   ofItemAtPath: authWorkDir.path)

            let bigReqURL = authWorkDir.appendingPathComponent("big.json")
            let bigReqData = Data(repeating: 0x20, count: OCRHelper.maxRequestBytes + 1)
            if (try? VisionOCRRecognizer.writePrivateFile(bigReqData, to: bigReqURL)) != nil {
                tb.expect((try? OCRHelper.loadValidatedRequest(atPath: bigReqURL.path)) == nil,
                          "超过大小上界的请求文件被拒绝")
            } else {
                tb.expect(false, "写超界请求文件失败")
            }

            let badJSONURL = authWorkDir.appendingPathComponent("bad.json")
            if (try? VisionOCRRecognizer.writePrivateFile(Data("not json".utf8), to: badJSONURL)) != nil {
                tb.expect((try? OCRHelper.loadValidatedRequest(atPath: badJSONURL.path)) == nil,
                          "非法 JSON 请求被拒绝")
            } else {
                tb.expect(false, "写非法 JSON 请求失败")
            }
        }
        try? FileManager.default.removeItem(at: authWorkDir)
    } else {
        tb.expect(false, "创建 helper 鉴权测试工作目录失败")
    }

    // ============================================================
    // MARK: - 二维码 / 条形码识别（OCRHelper 顺带检测 + 结果模型）
    // ============================================================

    let qr = OCRBarcode(payload: "https://github.com/gabinlin1990/tShot", symbology: "VNBarcodeSymbologyQR",
                        boundingBox: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.3))
    cfgCheckOCRBarcodeURL(qr)
    let wifiCode = OCRBarcode(payload: "WIFI:T:WPA;S:test;;", symbology: "VNBarcodeSymbologyQR",
                              boundingBox: .zero)
    tb.expect(wifiCode.url == nil, "非 http(s) 条码内容 → 没有可打开链接")
    let barcodeResult = OCRResult(lines: [oLine("扫码下载", x: 0, y: 0, w: 1, h: 0.1)],
                                  engine: "vision", barcodes: [qr])
    tb.expect(barcodeResult.displayText.hasPrefix(qr.payload), "展示文本：条码内容放最前")
    tb.expect(barcodeResult.displayText.contains("扫码下载"), "展示文本：文字接在后面")
    tb.expectEqual(barcodeResult.openableURL?.absoluteString, qr.payload, "可打开链接取自二维码")
    let barcodeOnly = OCRResult(lines: [], engine: "vision", barcodes: [qr])
    tb.expectEqual(barcodeOnly.displayText, qr.payload, "只有二维码没有文字 → 展示条码内容")
    tb.expect(OCRResult(lines: [], engine: "vision").displayText.isEmpty, "都没有 → 空串")
    // 顶部条码提示行（让用户知道顺带认出了码）
    tb.expectEqual(barcodeResult.barcodeNotice, "识别到二维码（QR）", "条码提示：二维码带短码制名（去 VNBarcodeSymbology 前缀）")
    tb.expect(OCRResult(lines: [], engine: "vision").barcodeNotice == nil, "没有条码 → 无提示行")
    let ean = OCRBarcode(payload: "6901234567892", symbology: "VNBarcodeSymbologyEAN13", boundingBox: .zero)
    tb.expectEqual(OCRResult(lines: [], engine: "vision", barcodes: [ean]).barcodeNotice, "识别到条形码（EAN13）",
                   "条码提示：纯条形码")
    let mixedCodes = OCRResult(lines: [], engine: "vision", barcodes: [qr, wifiCode, ean])
    tb.expectEqual(mixedCodes.barcodeNotice, "识别到二维码 / 条形码（QR / EAN13）",
                   "条码提示：混合码型 + 码制去重")
    tb.expect(OCRHelper.makeRequest(inputPath: "/tmp/a.png", options: helperOptions).detectBarcodes,
             "helper 请求默认顺带检测条码")
    let barcodeData = OCRHelper.encodeResponse(lines: helperLines, barcodes: [qr, wifiCode])
    switch OCRHelper.decodePayload(barcodeData) {
    case .success(let decoded):
        tb.expectEqual(decoded.lines.count, 2, "带条码响应仍能解码文字")
        tb.expectEqual(decoded.barcodes.count, 2, "带条码响应解码条码数量")
        tb.expectEqual(decoded.barcodes.first?.payload, qr.payload, "解码条码内容")
        tb.expectEqual(decoded.barcodes.first?.url?.absoluteString, qr.payload, "解码条码可转链接")
    case .failure(let error):
        tb.expect(false, "带条码响应应能解码：\(error)")
    }

    // ============================================================
    // MARK: - OCR 临时目录 / 文件权限（0700 / 0600）
    // ============================================================

    if let workDir = try? VisionOCRRecognizer.makePrivateWorkDirectory() {
        let dirPerms = (try? FileManager.default.attributesOfItem(atPath: workDir.path)[.posixPermissions]
            as? Int) ?? 0
        tb.expectEqual(dirPerms, 0o700, "OCR 工作目录权限应为 0700")
        let fileURL = workDir.appendingPathComponent("input.rgba")
        let payload = Data([1, 2, 3, 4, 5, 6, 7, 8])
        do {
            try VisionOCRRecognizer.writePrivateFile(payload, to: fileURL)
            let filePerms = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.posixPermissions]
                as? Int) ?? 0
            tb.expectEqual(filePerms, 0o600, "OCR input.rgba 权限应为 0600")
            tb.expect((try? Data(contentsOf: fileURL)) == payload, "私有文件内容写全")
            var secondWriteThrew = false
            do {
                try VisionOCRRecognizer.writePrivateFile(payload, to: fileURL)
            } catch {
                secondWriteThrew = true
            }
            tb.expect(secondWriteThrew, "O_EXCL：已存在文件不被覆盖")
        } catch {
            tb.expect(false, "写私有文件失败：\(error)")
        }
        try? FileManager.default.removeItem(at: workDir)
    } else {
        tb.expect(false, "创建 0700 OCR 工作目录失败")
    }

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if tb.failures == 0 {
        print("✅ OCR 能力层 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ OCR 能力层 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
