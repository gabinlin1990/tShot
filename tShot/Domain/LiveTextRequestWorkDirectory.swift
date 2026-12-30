import CoreGraphics
import Foundation

/// 选字启动时的私有工作目录准备：建 0700 目录 + 写请求；写请求抛错时把刚建好的目录删掉，
/// 不把含截图（`input.rgba` / `input.png` / 半截 `request.json`）的工作目录留在容器 tmp 里。
/// 独立成 `LiveTextRequestFiles` 的扩展（请求文件读写与校验逻辑不变）。
extension LiveTextRequestFiles {
    /// 建私有工作目录并把请求写进去：`write` 失败时删掉刚建好的目录，成功则返回 (workDir, requestURL)
    /// 交给调用方 / helper 收尾时删除。`makeDirectory` / `write` 可注入（单测模拟写请求失败）。
    static func createWorkDirectoryAndWriteRequest(image: CGImage,
                                                   screenRect: CGRect,
                                                   screenFrame: CGRect,
                                                   makeDirectory: () throws -> URL = LiveTextRequestFiles.makePrivateWorkDirectory,
                                                   write: (CGImage, CGRect, CGRect, URL) throws -> URL = LiveTextRequestFiles.writeRequest)
    throws -> (workDir: URL, requestURL: URL) {
        let workDir = try makeDirectory()
        do {
            let requestURL = try write(image, screenRect, screenFrame, workDir)
            return (workDir, requestURL)
        } catch {
            try? FileManager.default.removeItem(at: workDir)
            throw error
        }
    }
}
