import Foundation
import CoreGraphics

// OCR 能力层单测：纯几何换算、阅读顺序、结果拼文本、能力入口（mock 引擎注入）
private var ocrFailures = 0
private var ocrChecks = 0

private func oExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    ocrChecks += 1
    if !condition {
        ocrFailures += 1
        print("  ✗ OCRTests.swift:\(line)  \(message)")
    }
}

private func oExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    oExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private func oExpectClose(_ actual: CGFloat, _ expected: CGFloat, _ message: String,
                          tolerance: CGFloat = 0.0001, line: Int = #line) {
    oExpect(abs(actual - expected) <= tolerance, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private func cfgCheckOCRBarcodeURL(_ code: OCRBarcode) {
    oExpect(code.url?.absoluteString == code.payload, "http(s) 条码内容 → 可打开链接")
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
    ocrFailures = 0
    ocrChecks = 0

    // ============================================================
    // MARK: - 归一化框 → 选区视图坐标（同是左下原点：只缩放 + 平移）
    // ============================================================

    let selection = CGRect(x: 100, y: 50, width: 400, height: 200)
    let mapped = OCRGeometry.viewRect(
        forNormalizedBox: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25),
        selection: selection
    )
    oExpectClose(mapped.minX, 200, "视图 x 平移+缩放")
    oExpectClose(mapped.minY, 150, "视图 y 平移+缩放")
    oExpectClose(mapped.width, 200, "视图宽度按选区宽缩放")
    oExpectClose(mapped.height, 50, "视图高度按选区高缩放")

    // 整框 → 正好等于选区
    oExpectEqual(OCRGeometry.viewRect(forNormalizedBox: CGRect(x: 0, y: 0, width: 1, height: 1),
                                      selection: selection), selection, "整图框 → 等于选区")

    // ============================================================
    // MARK: - 归一化框 → 图像像素矩形（左下原点 → 左上原点，要翻 Y）
    // ============================================================

    let imageSize = CGSize(width: 800, height: 600)
    let pixel = OCRGeometry.pixelRect(
        forNormalizedBox: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25),
        imageSize: imageSize
    )
    oExpectClose(pixel.minX, 200, "像素 x")
    oExpectClose(pixel.minY, 150, "像素 y 翻转：1 - (0.5+0.25) = 0.25 → 150")
    oExpectClose(pixel.width, 400, "像素宽")
    oExpectClose(pixel.height, 150, "像素高")

    // 贴在左下角（y=0）的框 → 像素图里的最底部
    let bottomBox = OCRGeometry.pixelRect(
        forNormalizedBox: CGRect(x: 0, y: 0, width: 0.5, height: 0.5),
        imageSize: imageSize
    )
    oExpectClose(bottomBox.minY, 300, "左下角框 → 翻转后落在图像下半部")
    oExpectClose(bottomBox.maxY, 600, "贴着图像底边")

    // ============================================================
    // MARK: - 阅读顺序（上→下，同行左→右）
    // ============================================================

    // 两行两列，乱序传入
    let lineA = oLine("左上", x: 0.10, y: 0.80, w: 0.20, h: 0.08)
    let lineB = oLine("右上", x: 0.55, y: 0.82, w: 0.20, h: 0.08)   // 同一行，略高一点
    let lineC = oLine("左下", x: 0.10, y: 0.50, w: 0.20, h: 0.08)
    let lineD = oLine("右下", x: 0.55, y: 0.50, w: 0.20, h: 0.08)
    let ordered = OCRGeometry.readingOrder([lineD, lineB, lineC, lineA])
    oExpectEqual(ordered.map(\.text), ["左上", "右上", "左下", "右下"], "两行两列排序")

    // 单行多段：按 x 从左到右
    let left = oLine("A", x: 0.1, y: 0.4, w: 0.1, h: 0.05)
    let right = oLine("B", x: 0.7, y: 0.4, w: 0.1, h: 0.05)
    oExpectEqual(OCRGeometry.readingOrder([right, left]).map(\.text), ["A", "B"], "同一行内左→右")

    // 垂直中心差超过半行高 → 不算同一行
    let upper = oLine("上", x: 0.5, y: 0.60, w: 0.1, h: 0.05)   // midY 0.625
    let lower = oLine("下", x: 0.1, y: 0.50, w: 0.1, h: 0.05)   // midY 0.525
    oExpectEqual(OCRGeometry.readingOrder([lower, upper]).map(\.text), ["上", "下"], "不同行按上→下")

    // 空 / 单行原样返回
    oExpectEqual(OCRGeometry.readingOrder([]).count, 0, "空列表")
    oExpectEqual(OCRGeometry.readingOrder([lineA]), [lineA], "单行原样")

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
    oExpectEqual(columns.map(\.text), ["左1", "左2", "左3", "左4", "右1", "右2", "右3", "右4"],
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
    oExpectEqual(table.map(\.text), ["标签一", "值1", "标签二", "值2", "标签三", "值3", "标签四", "值4"],
                 "表格（一侧行宽整齐）→ 仍按行读")

    // 行数太少（每栏不到 4 行）不拆栏
    let shortCol = OCRGeometry.readingOrder([lineA, lineB, lineC, lineD])
    oExpectEqual(shortCol.map(\.text), ["左上", "右上", "左下", "右下"], "每栏 2 行的小片段 → 按行读")

    // ============================================================
    // MARK: - OCRResult.text（按阅读顺序拼行）
    // ============================================================

    let result = OCRResult(lines: [lineD, lineB, lineC, lineA], engine: "mock")
    oExpectEqual(result.text, "左上\n右上\n左下\n右下", "结果拼文本按阅读顺序")
    oExpectEqual(OCRResult(lines: [], engine: "mock").text, "", "没识别到文字 → 空串")
    oExpectEqual(result.linesInReadingOrder.map(\.text), ["左上", "右上", "左下", "右下"], "linesInReadingOrder")

    // ============================================================
    // MARK: - 选项默认值
    // ============================================================

    let options = OCROptions.default
    oExpectEqual(options.languages, ["zh-Hans", "en-US"], "默认语言")
    oExpectEqual(options.level, .accurate, "默认精确档")
    oExpect(options.usesLanguageCorrection, "默认开语言校正")
    oExpect(options.automaticallyDetectsLanguage, "默认开自动语言检测")
    oExpectEqual(options.minimumTextHeight, 0, "默认不限最小高度")

    // ============================================================
    // MARK: - OCRService（能力入口 + 引擎注入）
    // ============================================================

    let image = oMakeImage()
    let expectedLines = [lineA]
    let mock = MockOCRRecognizer(lines: expectedLines)
    let service = OCRService(recognizer: mock)

    switch oAwait({ try await service.recognizeText(in: image) }) {
    case .success(let value):
        oExpectEqual(value.lines, expectedLines, "通过能力入口拿到 mock 引擎的结果")
        oExpectEqual(value.engine, "mock", "结果带引擎名")
    case .failure(let error):
        oExpect(false, "mock 识别不该失败：\(error)")
    }

    // 引擎不可用 → OCRError.engineUnavailable
    let unavailable = OCRService(recognizer: MockOCRRecognizer(name: "mock", isAvailable: false))
    switch oAwait({ try await unavailable.recognizeText(in: image) }) {
    case .success:
        oExpect(false, "不可用引擎不该返回成功")
    case .failure(let error):
        oExpectEqual(error as? OCRError, .engineUnavailable("mock"), "不可用引擎抛 engineUnavailable")
    }

    // 引擎内部失败 → 原样透传 OCRError
    let failing = OCRService(recognizer: MockOCRRecognizer(failure: OCRError.recognitionFailed("boom")))
    switch oAwait({ try await failing.recognizeText(in: image) }) {
    case .success:
        oExpect(false, "失败引擎不该返回成功")
    case .failure(let error):
        oExpectEqual(error as? OCRError, .recognitionFailed("boom"), "识别失败透传")
    }

    // OCR 错误描述不空
    oExpect(OCRError.engineUnavailable("mask").errorDescription?.contains("mask") == true, "错误描述含引擎名")
    oExpect(OCRError.recognitionFailed("boom").errorDescription?.contains("boom") == true, "错误描述含原因")
    oExpectEqual(OCRError.dependencyRequirementUnmet("请升级").errorDescription, "请升级", "依赖不满足的错误描述原样透出提示")

    // ============================================================
    // MARK: - 依赖库 / 最低系统版本（OCRDependency）
    // ============================================================

    oExpectEqual(OCRDependency.libraryName, "Vision.framework", "依赖库名")
    oExpectEqual(OCRDependency.minimumOSVersionText, "14.0", "最低系统版本显示 14.0")
    oExpectEqual(OCRDependency.versionText(OperatingSystemVersion(majorVersion: 14, minorVersion: 2, patchVersion: 1)),
                 "14.2.1", "带修订号的版本显示三段")
    oExpectEqual(OCRDependency.versionText(OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)),
                 "14.0", "无修订号只显示两段")
    oExpect(OCRDependency.meetsMinimum(OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)),
            "14.0 恰好满足最低版本")
    oExpect(OCRDependency.meetsMinimum(OperatingSystemVersion(majorVersion: 14, minorVersion: 2, patchVersion: 0)),
            "14.2 满足最低版本")
    oExpect(OCRDependency.meetsMinimum(OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0)),
            "15.0 满足最低版本")
    oExpect(!OCRDependency.meetsMinimum(OperatingSystemVersion(majorVersion: 13, minorVersion: 9, patchVersion: 0)),
            "13.9 低于最低版本")
    oExpect(!OCRDependency.meetsMinimum(OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0),
                                        minimum: OperatingSystemVersion(majorVersion: 14, minorVersion: 1, patchVersion: 0)),
            "同主版本比较次版本")
    oExpect(OCRDependency.isSupported(current: OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)),
            "当前 14.0 → 支持")
    oExpect(!OCRDependency.isSupported(current: OperatingSystemVersion(majorVersion: 13, minorVersion: 6, patchVersion: 0)),
            "当前 13.6 → 不支持")

    // 版本不足时给用户的提示：带依赖库、最低版本、当前版本；满足时无提示
    let unsupportedMessage = OCRDependency.unsupportedMessage(
        current: OperatingSystemVersion(majorVersion: 13, minorVersion: 6, patchVersion: 0)
    )
    oExpect(unsupportedMessage?.contains(OCRDependency.libraryName) == true, "提示含依赖库名")
    oExpect(unsupportedMessage?.contains(OCRDependency.minimumOSVersionText) == true, "提示含最低版本")
    oExpect(unsupportedMessage?.contains("13.6") == true, "提示含当前版本")
    oExpect(OCRDependency.unsupportedMessage(
        current: OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)) == nil,
        "版本满足时无提示文案")

    // OCRService：依赖不满足时调用前直接抛 dependencyRequirementUnmet（带升级提示），不调用引擎
    let blocked = OCRService(recognizer: MockOCRRecognizer(lines: expectedLines),
                             dependencyFailure: { "请先升级 macOS" })
    oExpect(!blocked.isAvailable, "依赖不满足 → isAvailable 为 false")
    oExpect(service.isAvailable, "依赖满足且引擎可用 → isAvailable 为 true")
    switch oAwait({ try await blocked.recognizeText(in: image) }) {
    case .success:
        oExpect(false, "依赖不满足不该返回成功")
    case .failure(let error):
        oExpectEqual(error as? OCRError, .dependencyRequirementUnmet("请先升级 macOS"),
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
    oExpectClose(midHUD.width, 156, "HUD 宽 = 给定宽")
    oExpectClose(midHUD.height, 40, "HUD 高 = 给定高")
    oExpectClose(midHUD.midX, midSel.midX, "水平居中于选区")
    oExpectClose(midHUD.minY, midSel.maxY + 12, "贴在选区上方 12 点")

    // 选区贴顶：上方放不下 → 翻到下方
    let topSel = CGRect(x: 500, y: 820, width: 400, height: 70)
    let topHUD = OCRGeometry.progressHUDFrame(selectionScreen: topSel, screen: hudScreen, size: hudSize)
    oExpectClose(topHUD.maxY, topSel.minY - 12, "上方放不下 → 翻到选区下方 12 点")

    // 选区贴左 / 贴右：水平夹在屏幕内（边距 8）
    let leftSel = CGRect(x: 0, y: 300, width: 60, height: 100)
    let leftHUD = OCRGeometry.progressHUDFrame(selectionScreen: leftSel, screen: hudScreen, size: hudSize)
    oExpectClose(leftHUD.minX, 8, "左边挤不下 → 夹到左边距 8")
    let rightSel = CGRect(x: 1400, y: 300, width: 40, height: 100)
    let rightHUD = OCRGeometry.progressHUDFrame(selectionScreen: rightSel, screen: hudScreen, size: hudSize)
    oExpectClose(rightHUD.maxX, 1440 - 8, "右边挤不下 → 夹到右边距 8")

    // 选区几乎占满整屏（上下都没地方）：仍夹在屏幕内、尺寸不变
    let fullSel = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let fullHUD = OCRGeometry.progressHUDFrame(selectionScreen: fullSel, screen: hudScreen, size: hudSize)
    oExpectEqual(fullHUD.size, hudSize, "占满屏时尺寸不变")
    oExpect(fullHUD.minX >= 8 - 0.0001 && fullHUD.maxX <= 1440 - 8 + 0.0001
            && fullHUD.minY >= 8 - 0.0001 && fullHUD.maxY <= 900 - 8 + 0.0001, "占满屏时仍夹在屏幕边距 8 内")

    // ============================================================
    // MARK: - OCR 选项存储（OCROptionsStore：精度档位持久化）
    // ============================================================

    let suiteName = "tShot.tests.ocrOptions"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)

    oExpectEqual(OCROptionsStore.selectableLevels, [.accurate, .fast], "可选精度档位：精确、快速")
    oExpectEqual(OCROptionsStore.load(defaults: defaults), .accurate, "没保存过 → 默认精确档")

    // 默认整套选项：精度用默认，其余字段沿用 OCROptions.default
    let defaultOptions = OCROptionsStore.options(defaults: defaults)
    oExpectEqual(defaultOptions.level, .accurate, "默认 options 精度 = 精确")
    oExpectEqual(defaultOptions.languages, ["zh-Hans", "en-US"], "默认 options 语言不变")
    oExpect(defaultOptions.usesLanguageCorrection, "默认 options 保留语言校正")

    // 保存快速档 → 读回快速档，其它字段不动
    OCROptionsStore.save(.fast, defaults: defaults)
    oExpectEqual(OCROptionsStore.load(defaults: defaults), .fast, "保存快速 → 读回快速")
    let fastOptions = OCROptionsStore.options(defaults: defaults)
    oExpectEqual(fastOptions.level, .fast, "options 精度跟保存的走")
    oExpectEqual(fastOptions.languages, ["zh-Hans", "en-US"], "改精度不影响其它选项")
    oExpect(fastOptions.usesLanguageCorrection, "改精度不影响语言校正")

    // 切回精确档
    OCROptionsStore.save(.accurate, defaults: defaults)
    oExpectEqual(OCROptionsStore.load(defaults: defaults), .accurate, "切回精确 → 读回精确")

    // 存储里是莫名其妙的字符串 → 回退默认精确档（不崩）
    defaults.set("turbo", forKey: "tShot.ocr.level")
    oExpectEqual(OCROptionsStore.load(defaults: defaults), .accurate, "未知值 → 回退默认精确档")

    // 字符串键互转
    oExpectEqual(OCROptionsStore.string(from: .accurate), "accurate", "精确 → accurate")
    oExpectEqual(OCROptionsStore.string(from: .fast), "fast", "快速 → fast")
    oExpectEqual(OCROptionsStore.level(from: "accurate"), .accurate, "accurate → 精确")
    oExpectEqual(OCROptionsStore.level(from: "fast"), .fast, "fast → 快速")
    oExpect(OCROptionsStore.level(from: "turbo") == nil, "未知字符串 → nil")

    // 中文名（设置窗口长名 / 菜单短名）非空且两档不同
    oExpect(!OCROptionsStore.title(for: .accurate).isEmpty && !OCROptionsStore.title(for: .fast).isEmpty, "长名非空")
    oExpect(OCROptionsStore.title(for: .accurate) != OCROptionsStore.title(for: .fast), "两档长名不同")
    oExpect(OCROptionsStore.shortTitle(for: .accurate) == L10n.t("精确", "Accurate") && OCROptionsStore.shortTitle(for: .fast) == L10n.t("快速", "Fast"), "短名：精确 / 快速（当前语言）")

    defaults.removePersistentDomain(forName: suiteName)

    // ============================================================
    // MARK: - 首次响应降级策略（精确档超时 → 先出快速结果）
    // ============================================================

    oExpect(OCRFirstResponsePolicy.shouldDegradeOnTimeout(configuredLevel: .accurate), "精确档超时 → 降级先出快速结果")
    oExpect(!OCRFirstResponsePolicy.shouldDegradeOnTimeout(configuredLevel: .fast), "快速档不降级")
    oExpectEqual(OCRFirstResponsePolicy.fallbackDelay, 3.0, "降级等待时间默认 3 秒")

    // ============================================================
    // MARK: - OCR 子进程隔离（OCRHelper）：入口判定 + 请求/响应编解码
    // ============================================================

    oExpect(OCRHelper.shouldRun(arguments: ["tShot", "--ocr-helper", "/tmp/req.json"]), "带 --ocr-helper 走子进程入口")
    oExpect(!OCRHelper.shouldRun(arguments: ["tShot"]), "普通启动不走子进程入口")

    let helperOptions = OCROptions(languages: ["zh-Hans", "en-US"], level: .fast,
                                   usesLanguageCorrection: false, automaticallyDetectsLanguage: true,
                                   minimumTextHeight: 0.02)
    let helperRequest = OCRHelper.makeRequest(inputPath: "/tmp/in.png", options: helperOptions)
    oExpectEqual(OCRHelper.options(from: helperRequest), helperOptions, "OCR options ↔ helper 请求互转无损")
    oExpectEqual(helperRequest.level, "fast", "档位映射为字符串")

    let helperLines = [oLine("你好", x: 0.1, y: 0.2, w: 0.3, h: 0.4),
                       oLine("world", x: 0.5, y: 0.6, w: 0.2, h: 0.1, confidence: 0.75)]
    switch OCRHelper.decodeResponse(OCRHelper.encodeResponse(lines: helperLines)) {
    case .success(let decoded):
        oExpectEqual(decoded.count, 2, "响应解码行数")
        oExpectEqual(decoded[0].text, "你好", "响应解码文本")
        oExpectClose(CGFloat(decoded[0].confidence), 0.9, "响应解码置信度")
        oExpectClose(decoded[0].boundingBox.minX, 0.1, "响应解码坐标 x")
        oExpectClose(decoded[0].boundingBox.height, 0.4, "响应解码坐标 h")
    case .failure(let error):
        oExpect(false, "ok 响应应能解码：\(error)")
    }
    switch OCRHelper.decodeResponse(OCRHelper.encodeFailure("boom")) {
    case .failure(let error):
        oExpect(error.localizedDescription.contains("boom"), "失败响应带错误信息")
    case .success:
        oExpect(false, "ok=false 响应应判失败")
    }
    if case .failure = OCRHelper.decodeResponse(Data("not json".utf8)) {
        oExpect(true, "乱码输出判失败")
    } else {
        oExpect(false, "乱码输出应判失败")
    }

    // ============================================================
    // MARK: - 二维码 / 条形码识别（OCRHelper 顺带检测 + 结果模型）
    // ============================================================

    let qr = OCRBarcode(payload: "https://github.com/gabinlin1990/tShot", symbology: "VNBarcodeSymbologyQR",
                        boundingBox: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.3))
    cfgCheckOCRBarcodeURL(qr)
    let wifiCode = OCRBarcode(payload: "WIFI:T:WPA;S:test;;", symbology: "VNBarcodeSymbologyQR",
                              boundingBox: .zero)
    oExpect(wifiCode.url == nil, "非 http(s) 条码内容 → 没有可打开链接")
    let barcodeResult = OCRResult(lines: [oLine("扫码下载", x: 0, y: 0, w: 1, h: 0.1)],
                                  engine: "vision", barcodes: [qr])
    oExpect(barcodeResult.displayText.hasPrefix(qr.payload), "展示文本：条码内容放最前")
    oExpect(barcodeResult.displayText.contains("扫码下载"), "展示文本：文字接在后面")
    oExpectEqual(barcodeResult.openableURL?.absoluteString, qr.payload, "可打开链接取自二维码")
    let barcodeOnly = OCRResult(lines: [], engine: "vision", barcodes: [qr])
    oExpectEqual(barcodeOnly.displayText, qr.payload, "只有二维码没有文字 → 展示条码内容")
    oExpect(OCRResult(lines: [], engine: "vision").displayText.isEmpty, "都没有 → 空串")
    oExpect(OCRHelper.makeRequest(inputPath: "/tmp/a.png", options: helperOptions).detectBarcodes,
             "helper 请求默认顺带检测条码")
    let barcodeData = OCRHelper.encodeResponse(lines: helperLines, barcodes: [qr, wifiCode])
    switch OCRHelper.decodePayload(barcodeData) {
    case .success(let decoded):
        oExpectEqual(decoded.lines.count, 2, "带条码响应仍能解码文字")
        oExpectEqual(decoded.barcodes.count, 2, "带条码响应解码条码数量")
        oExpectEqual(decoded.barcodes.first?.payload, qr.payload, "解码条码内容")
        oExpectEqual(decoded.barcodes.first?.url?.absoluteString, qr.payload, "解码条码可转链接")
    case .failure(let error):
        oExpect(false, "带条码响应应能解码：\(error)")
    }

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if ocrFailures == 0 {
        print("✅ OCR 能力层 \(ocrChecks) 项断言全部通过")
    } else {
        print("❌ OCR 能力层 \(ocrFailures)/\(ocrChecks) 项断言失败")
    }
    return ocrFailures
}
