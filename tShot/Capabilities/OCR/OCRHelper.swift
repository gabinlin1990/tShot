import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// OCR 子进程隔离。
///
/// 背景：Vision/CoreML/Espresso 第一次 OCR 会把 OCR 模型（实测常驻 +40~60MB）加载并缓存进
/// 当前进程，没有 API 能释放（调用完、autoreleasepool、等待都不降，只能等进程退出）。
/// 所以识别本身放到一个「用完即退」的子进程里跑：同一个可执行文件 + 隐藏参数 `--ocr-helper`，
/// 结果 JSON 走 stdout 回传；子进程退出后模型内存随之释放，App 主进程保持干净。
///
/// 主进程：`VisionOCRRecognizer` → 写临时 PNG + 请求 JSON → `Process` 拉起 helper → 读响应
/// 子进程：`main.swift` 最顶部（`NSApplication` 之前）看到 `--ocr-helper` 直接跑本文件、不启动 UI
enum OCRHelper {
    /// 隐藏子进程入口参数
    static let flag = "--ocr-helper"
    /// 子进程环境标记（避免 helper 内部再拉起 helper）
    static let envKey = "TSHOT_OCR_HELPER"

    // MARK: - 协议（请求 / 响应 JSON）

    struct Request: Codable, Equatable {
        var inputPath: String
        var level: String            // "accurate" / "fast"
        var usesLanguageCorrection: Bool
        var automaticallyDetectsLanguage: Bool
        var languages: [String]
        var minimumTextHeight: Float
        /// 是否顺带跑一次 Vision 条码检测（默认开）
        var detectBarcodes: Bool = true
        /// 图像格式："rgba" = 原始 RGBA 预乘字节（主进程省掉 PNG 编解码）；nil / "png" = 兼容旧 PNG 路径
        var inputFormat: String? = nil
        var rawWidth: Int? = nil
        var rawHeight: Int? = nil
        var rawBytesPerRow: Int? = nil
        var rawBitmapInfo: UInt32? = nil
    }

    /// 主进程写原始 RGBA 图时用的位图格式（与 `VisionOCRRecognizer` 写入保持一致）
    static let rawBitmapInfoValue: UInt32 = CGImageAlphaInfo.premultipliedLast.rawValue
        | CGBitmapInfo.byteOrder32Big.rawValue

    struct BarcodePayload: Codable, Equatable {
        var payload: String
        var symbology: String
        var x: Double
        var y: Double
        var w: Double
        var h: Double
    }

    struct LinePayload: Codable, Equatable {
        var text: String
        var confidence: Float
        var x: Double
        var y: Double
        var w: Double
        var h: Double
    }

    struct Response: Codable, Equatable {
        var ok: Bool
        var lines: [LinePayload]?
        var barcodes: [BarcodePayload]?
        var error: String?
    }

    /// 解析后的完整识别结果（文字 + 条码）
    struct Decoded: Equatable {
        var lines: [OCRTextLine]
        var barcodes: [OCRBarcode]
    }

    /// 是否应作为 OCR helper 子进程启动（`main.swift` 在创建 NSApplication 之前调用）
    static func shouldRun(arguments: [String] = CommandLine.arguments) -> Bool {
        arguments.contains(flag)
    }

    // MARK: - 选项 ↔ 请求

    static func makeRequest(inputPath: String, options: OCROptions, detectBarcodes: Bool = true) -> Request {
        Request(inputPath: inputPath,
                level: options.level == .accurate ? "accurate" : "fast",
                usesLanguageCorrection: options.usesLanguageCorrection,
                automaticallyDetectsLanguage: options.automaticallyDetectsLanguage,
                languages: options.languages,
                minimumTextHeight: options.minimumTextHeight,
                detectBarcodes: detectBarcodes)
    }

    /// 原始 RGBA 版本请求（跳过 PNG 编解码；字段与 `rawBitmapInfoValue` 配套）
    static func makeRawRequest(inputPath: String, options: OCROptions, width: Int, height: Int,
                               bytesPerRow: Int, bitmapInfo: UInt32 = rawBitmapInfoValue,
                               detectBarcodes: Bool = true) -> Request {
        var request = makeRequest(inputPath: inputPath, options: options, detectBarcodes: detectBarcodes)
        request.inputFormat = "rgba"
        request.rawWidth = width
        request.rawHeight = height
        request.rawBytesPerRow = bytesPerRow
        request.rawBitmapInfo = bitmapInfo
        return request
    }

    static func options(from request: Request) -> OCROptions {
        OCROptions(languages: request.languages,
                   level: request.level == "accurate" ? .accurate : .fast,
                   usesLanguageCorrection: request.usesLanguageCorrection,
                   automaticallyDetectsLanguage: request.automaticallyDetectsLanguage,
                   minimumTextHeight: request.minimumTextHeight)
    }

    // MARK: - 响应编解码

    static func encodeResponse(lines: [OCRTextLine], barcodes: [OCRBarcode] = []) -> Data {
        let payloads = lines.map { line in
            LinePayload(text: line.text,
                        confidence: line.confidence,
                        x: Double(line.boundingBox.origin.x),
                        y: Double(line.boundingBox.origin.y),
                        w: Double(line.boundingBox.size.width),
                        h: Double(line.boundingBox.size.height))
        }
        let barcodePayloads = barcodes.map { code in
            BarcodePayload(payload: code.payload, symbology: code.symbology,
                           x: Double(code.boundingBox.origin.x), y: Double(code.boundingBox.origin.y),
                           w: Double(code.boundingBox.size.width), h: Double(code.boundingBox.size.height))
        }
        let response = Response(ok: true, lines: payloads,
                                barcodes: barcodePayloads.isEmpty ? nil : barcodePayloads, error: nil)
        return (try? JSONEncoder().encode(response)) ?? Data()
    }

    static func encodeFailure(_ message: String) -> Data {
        (try? JSONEncoder().encode(Response(ok: false, lines: nil, barcodes: nil, error: message))) ?? Data()
    }

    /// 解析 helper 输出（文字 + 条码）。`ok == false` / 解析失败 → OCRError.recognitionFailed
    static func decodePayload(_ data: Data) -> Result<Decoded, OCRError> {
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            return .failure(.recognitionFailed(L10n.t("文字识别子进程输出无法解析。",
                                                      "Could not parse the OCR helper output.")))
        }
        guard response.ok else {
            return .failure(.recognitionFailed(response.error ?? L10n.t("未知错误", "Unknown error")))
        }
        let lines = (response.lines ?? []).map { payload in
            OCRTextLine(text: payload.text,
                        confidence: payload.confidence,
                        boundingBox: CGRect(x: payload.x, y: payload.y,
                                            width: payload.w, height: payload.h))
        }
        let barcodes = (response.barcodes ?? []).map { payload in
            OCRBarcode(payload: payload.payload, symbology: payload.symbology,
                       boundingBox: CGRect(x: payload.x, y: payload.y,
                                           width: payload.w, height: payload.h))
        }
        return .success(Decoded(lines: lines, barcodes: barcodes))
    }

    /// 兼容旧调用：只要文字行
    static func decodeResponse(_ data: Data) -> Result<[OCRTextLine], OCRError> {
        decodePayload(data).map(\.lines)
    }

    // MARK: - 子进程入口

    /// 子进程入口：读请求 → 直接跑 Vision → 响应 JSON 写到 stdout → 退出（不返回）
    static func runAsHelperAndExit(arguments: [String] = CommandLine.arguments) -> Never {
        guard let flagIndex = arguments.firstIndex(of: flag), flagIndex + 1 < arguments.count else {
            FileHandle.standardError.write(Data("missing request path\n".utf8))
            exit(2)
        }
        let requestPath = arguments[flagIndex + 1]
        do {
            let requestData = try Data(contentsOf: URL(fileURLWithPath: requestPath))
            let request = try JSONDecoder().decode(Request.self, from: requestData)
            let recognized = try recognizeAll(request: request)
            let data = encodeResponse(lines: recognized.lines, barcodes: recognized.barcodes)
            FileHandle.standardOutput.write(data)
            exit(0)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            let data = encodeFailure(message)
            FileHandle.standardOutput.write(data)
            exit(1)
        }
    }

    /// 直接在本进程里跑 Vision（**只有 helper 子进程会调**；主进程调会把模型常驻在 App 里）
    static func recognizeDirectly(inputPath: String, options: OCROptions) throws -> [OCRTextLine] {
        try recognizeAllDirectly(inputPath: inputPath, options: options, detectBarcodes: true).lines
    }

    /// 读取原始 RGBA 字节的尺寸 / 步长上界（防恶意请求用超大尺寸触发乘法溢出 / 超大内存分配）
    static let maxRawDimension = 32_768
    static let maxRawByteCount = 512 * 1024 * 1024

    /// 校验原始 RGBA 请求布局：合法返回总字节数，非法 / 溢出返回 nil
    static func validatedRawLayout(width: Int, height: Int, rowBytes: Int) -> (rowBytes: Int, byteCount: Int)? {
        guard width > 0, height > 0,
              width <= maxRawDimension, height <= maxRawDimension else { return nil }
        let (minRowBytes, rowOverflow) = width.multipliedReportingOverflow(by: 4)
        guard !rowOverflow, rowBytes >= minRowBytes, rowBytes <= maxRawByteCount else { return nil }
        let (byteCount, byteOverflow) = rowBytes.multipliedReportingOverflow(by: height)
        guard !byteOverflow, byteCount > 0, byteCount <= maxRawByteCount else { return nil }
        return (rowBytes, byteCount)
    }

    /// 按请求读取输入图：优先原始 RGBA（主进程省掉 PNG 编解码），兼容旧 PNG 路径
    static func loadInputImage(from request: Request) throws -> CGImage {
        if request.inputFormat == "rgba" {
            guard let width = request.rawWidth,
                  let height = request.rawHeight,
                  let rowBytes = request.rawBytesPerRow,
                  let layout = validatedRawLayout(width: width, height: height, rowBytes: rowBytes),
                  let bitmapInfo = request.rawBitmapInfo else {
                throw OCRError.invalidImage
            }
            let inputURL = URL(fileURLWithPath: request.inputPath)
            // 先看文件大小，避免为非法 / 超大请求把整份文件读进内存
            guard let fileSize = (try? inputURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
                  fileSize >= layout.byteCount, fileSize <= maxRawByteCount,
                  let data = try? Data(contentsOf: inputURL),
                  data.count >= layout.byteCount,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let provider = CGDataProvider(data: data as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                      bytesPerRow: layout.rowBytes, space: space,
                                      bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                                      provider: provider, decode: nil, shouldInterpolate: false,
                                      intent: .defaultIntent) else {
                throw OCRError.invalidImage
            }
            return image
        }
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: request.inputPath) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw OCRError.invalidImage
        }
        return image
    }

    /// helper 按请求识别（rgba / png 都走这里）
    static func recognizeAll(request: Request) throws -> Decoded {
        let image = try loadInputImage(from: request)
        return try recognizeAll(image: image, options: options(from: request),
                                detectBarcodes: request.detectBarcodes)
    }

    /// 一次调用识别文字 + 二维码/条码（条码检测失败不影响文字结果）
    static func recognizeAllDirectly(inputPath: String, options: OCROptions,
                                     detectBarcodes: Bool) throws -> Decoded {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: inputPath) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw OCRError.invalidImage
        }
        return try recognizeAll(image: image, options: options, detectBarcodes: detectBarcodes)
    }

    static func recognizeAll(image: CGImage, options: OCROptions, detectBarcodes: Bool) throws -> Decoded {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = options.level == .accurate ? .accurate : .fast
        request.usesLanguageCorrection = options.usesLanguageCorrection
        request.automaticallyDetectsLanguage = options.automaticallyDetectsLanguage
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        let languages = OCRLanguage.effectiveLanguages(requested: options.languages, supported: supported)
        if !languages.isEmpty {
            request.recognitionLanguages = languages
        }
        request.minimumTextHeight = options.minimumTextHeight

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])

        let lines: [OCRTextLine] = (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let box = observation.boundingBox
            return OCRTextLine(
                text: candidate.string,
                confidence: candidate.confidence,
                boundingBox: CGRect(x: box.minX, y: box.minY, width: box.width, height: box.height)
            )
        }

        var barcodes: [OCRBarcode] = []
        if detectBarcodes {
            let barcodeRequest = VNDetectBarcodesRequest()
            let barcodeHandler = VNImageRequestHandler(cgImage: image, options: [:])
            if (try? barcodeHandler.perform([barcodeRequest])) != nil {
                var seen = Set<String>()
                for observation in barcodeRequest.results ?? [] {
                    guard let payload = observation.payloadStringValue, !payload.isEmpty,
                          seen.insert(payload).inserted else { continue }
                    let box = observation.boundingBox
                    barcodes.append(OCRBarcode(
                        payload: payload,
                        symbology: observation.symbology.rawValue,
                        boundingBox: CGRect(x: box.minX, y: box.minY, width: box.width, height: box.height)
                    ))
                }
            }
        }
        return Decoded(lines: lines, barcodes: barcodes)
    }
}
