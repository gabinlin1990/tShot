import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 选字 helper 的私有临时工作目录 / 请求文件读写与校验（纯 Foundation + CoreGraphics，可单测）。
///
/// 目录布局（与 `--ocr-helper` 同一套约定）：
/// - 工作目录 `tshot-livetext-<UUID>`：权限 0700、属于当前用户；
/// - `input.rgba`（或 `input.png`）：权限 0600、普通单链接文件；
/// - `request.json`：权限 0600，`inputPath` 必须在同一工作目录内。
/// helper 进程只接受这种形状的请求，挡住被指向任意输入路径的滥用。
enum LiveTextRequestFiles {
    /// 请求 JSON 大小上界（正常只有几百字节）
    static let maxRequestBytes = 256 * 1024
    /// 校验失败时的错误（统一 EACCES / EINVAL / EIO）
    enum Failure: Error, Equatable {
        case invalidPath
        case permissions
        case invalidFile
        case oversized
        case invalidRequest
    }

    // MARK: - 写入（主进程侧）

    /// 建一次性私有工作目录（0700）
    static func makePrivateWorkDirectory() throws -> URL {
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tshot-livetext-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: workDir.path)
        return workDir
    }

    /// 以 0600 独占创建并写满整个文件（O_EXCL 防符号链接 / 已有文件被劫持）
    static func writePrivateFile(_ data: Data, to url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, mode_t(S_IRUSR | S_IWUSR))
        guard fd >= 0 else { throw Failure.permissions }
        defer { close(fd) }
        guard fchmod(fd, mode_t(S_IRUSR | S_IWUSR)) == 0 else { throw Failure.permissions }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = write(fd, base.advanced(by: offset), raw.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw Failure.invalidFile
                }
                offset += written
            }
        }
    }

    /// 把 CGImage 画成 sRGB RGBA8（预乘 last、32 位大端）写进 `input.rgba`；失败返回 nil（调用方回退 PNG）。
    /// 用 bytesNoCopy 避免大图再多拷一份。
    static func writeRawInput(_ image: CGImage, into workDir: URL) -> URL? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0,
              let layout = LiveTextHelperRequest.validatedRawLayout(width: width, height: height,
                                                                    rowBytes: width * 4),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: layout.rowBytes, space: space,
                                      bitmapInfo: LiveTextHelperRequest.rawBitmapInfoValue),
              let base = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let rawURL = workDir.appendingPathComponent("input.rgba")
        let data = Data(bytesNoCopy: base, count: layout.byteCount, deallocator: .none)
        do {
            try writePrivateFile(data, to: rawURL)
            return rawURL
        } catch {
            return nil
        }
    }

    /// 把选区裁剪图与请求写进 workDir，返回请求 JSON 的路径。
    /// 优先写原始 RGBA（helper 直接按字节建 CGImage，省掉 PNG 编解码）；位图上下文失败时退回 PNG。
    static func writeRequest(image: CGImage, screenRect: CGRect, screenFrame: CGRect,
                             into workDir: URL) throws -> URL {
        let request: LiveTextHelperRequest
        if let raw = writeRawInput(image, into: workDir) {
            request = LiveTextHelperRequest.makeRaw(inputPath: raw.path,
                                                    imageWidth: image.width, imageHeight: image.height,
                                                    bytesPerRow: image.width * 4,
                                                    screenRect: screenRect, screenFrame: screenFrame)
        } else {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                data, UTType.png.identifier as CFString, 1, nil
            ) else { throw Failure.invalidFile }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw Failure.invalidFile }
            let inputURL = workDir.appendingPathComponent("input.png")
            try writePrivateFile(data as Data, to: inputURL)
            request = LiveTextHelperRequest.makePNG(inputPath: inputURL.path,
                                                    imageWidth: image.width, imageHeight: image.height,
                                                    screenRect: screenRect, screenFrame: screenFrame)
        }
        let requestURL = workDir.appendingPathComponent(LiveTextHelperProtocol.requestFileName)
        try writePrivateFile(try JSONEncoder().encode(request), to: requestURL)
        return requestURL
    }

    // MARK: - 读取与校验（helper 侧）

    private static func validatePrivateDirectory(_ path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw Failure.invalidPath }
        guard (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == geteuid(),
              (info.st_mode & 0o777) == 0o700 else { throw Failure.permissions }
    }

    private static func validatePrivateFileMetadata(_ info: stat) throws {
        guard (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(),
              (info.st_mode & 0o777) == 0o600,
              info.st_nlink == 1 else { throw Failure.permissions }
    }

    /// O_NOFOLLOW 打开 + fstat 校验 + 定长读（防符号链接 / 校验后换文件 / 超大分配）
    static func readPrivateRegularFile(atPath path: String, minBytes: Int = 1,
                                       maxBytes: Int) throws -> Data {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.permissions }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Failure.invalidFile }
        try validatePrivateFileMetadata(info)
        guard info.st_size >= off_t(minBytes), info.st_size > 0, info.st_size <= off_t(maxBytes) else {
            throw Failure.oversized
        }
        var data = Data(count: Int(info.st_size))
        try data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let got = read(fd, base.advanced(by: offset), raw.count - offset)
                if got < 0 {
                    if errno == EINTR { continue }
                    throw Failure.invalidFile
                }
                if got == 0 { throw Failure.invalidFile }
                offset += got
            }
        }
        return data
    }

    private static func validatePrivateInputFile(atPath path: String, minBytes: Int) throws {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.permissions }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Failure.invalidFile }
        try validatePrivateFileMetadata(info)
        guard info.st_size >= off_t(max(minBytes, 1)),
              info.st_size <= off_t(LiveTextHelperRequest.maxRawByteCount) else {
            throw Failure.oversized
        }
    }

    /// 读取并校验 helper 请求：
    /// - 请求路径必须绝对；所在目录 0700 属于当前用户；请求文件 0600 普通单链接文件（O_NOFOLLOW）
    /// - 请求 JSON ≤ 256 KB，能解码，screenRect / screenFrame 合法
    /// - `inputPath` 必须在同一工作目录内且为 0600 普通文件；原始 RGBA 布局合法且文件够大
    static func readValidatedRequest(atPath path: String) throws -> LiveTextHelperRequest {
        guard path.hasPrefix("/") else { throw Failure.invalidPath }
        let dirPath = (path as NSString).deletingLastPathComponent
        try validatePrivateDirectory(dirPath)
        let data = try readPrivateRegularFile(atPath: path, maxBytes: maxRequestBytes)
        guard let request = try? JSONDecoder().decode(LiveTextHelperRequest.self, from: data) else {
            throw Failure.invalidRequest
        }
        guard request.screenRectValue != nil, request.screenFrameValue != nil else {
            throw Failure.invalidRequest
        }
        guard request.inputPath.hasPrefix("/") else { throw Failure.invalidPath }
        let inputDir = URL(fileURLWithPath: request.inputPath).standardizedFileURL
            .deletingLastPathComponent().path
        let expectedDir = URL(fileURLWithPath: dirPath).standardizedFileURL.path
        guard inputDir == expectedDir else { throw Failure.permissions }
        let minimumInputBytes: Int
        switch request.inputFormat {
        case "rgba":
            guard let byteCount = request.validatedRawByteCount else { throw Failure.invalidRequest }
            minimumInputBytes = byteCount
        case "png":
            guard request.imageWidth > 0, request.imageHeight > 0 else { throw Failure.invalidRequest }
            minimumInputBytes = 1
        default:
            throw Failure.invalidRequest
        }
        try validatePrivateInputFile(atPath: request.inputPath, minBytes: minimumInputBytes)
        return request
    }

    /// 按请求把输入图读成 CGImage（rgba 直接按字节建图，走文件映射；png 走 ImageIO 且不缓存解码图）
    static func loadImage(from request: LiveTextHelperRequest) -> CGImage? {
        if request.inputFormat == "rgba" {
            guard let byteCount = request.validatedRawByteCount,
                  let rowBytes = request.bytesPerRow,
                  let data = try? Data(contentsOf: URL(fileURLWithPath: request.inputPath),
                                       options: .mappedIfSafe),
                  data.count >= byteCount,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let provider = CGDataProvider(data: data as CFData) else { return nil }
            return CGImage(width: request.imageWidth, height: request.imageHeight,
                           bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: rowBytes, space: space,
                           bitmapInfo: CGBitmapInfo(rawValue: request.bitmapInfo ?? LiveTextHelperRequest.rawBitmapInfoValue),
                           provider: provider, decode: nil, shouldInterpolate: false,
                           intent: .defaultIntent)
        }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: request.inputPath) as CFURL, options),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              image.width == request.imageWidth, image.height == request.imageHeight else { return nil }
        return image
    }
}
