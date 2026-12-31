import Cocoa
import Foundation
import os

private let liveTextFlowLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot",
                                        category: "LiveTextFlow")

/// 选区遮罩「选字」出口的主进程胶水层：
/// 把选区紧致裁剪图写成私有临时文件 → 拉起短命 `--livetext-helper` 子进程 → 由 helper 显示选字面板；
/// 主进程这边不保留任何图像引用（写完文件即释放），也不碰 VisionKit（Live Text 的 ~10–14MB 缓存
/// 只活在 helper 进程里，helper 退出即整块回收）。
///
/// 同一时间只跑一个选字 helper：再次触发会先关掉上一个（stdin EOF → 它自己退出），
/// 旧的 onExit 仍会清掉旧工作目录。
final class LiveTextFlowController {
    static let shared = LiveTextFlowController()

    private var client: LiveTextHelperClient?
    /// 当前 helper 的私有工作目录（含选区裁剪图文件）：停止 / helper 退出时删掉
    private var workDir: URL?

    private init() {}

    /// 启动一次选字：把裁剪图与屏幕位置写进私有工作目录并拉起 helper。
    /// `onLaunchFailure`：helper 启动失败（没吐出任何事件就退出 / 写请求失败）时回调错误文案。
    func start(croppedImage: CGImage, screenRect: CGRect, screenFrame: CGRect,
               onLaunchFailure: @escaping (String) -> Void) {
        stopCurrent()
        let workDir: URL
        let requestURL: URL
        do {
            // 建私有工作目录 + 写请求：写请求失败时 createWorkDirectoryAndWriteRequest 会删掉刚建好的
            // 目录（含 input.rgba / 半截 request.json），不会把截图残骸留在 tmp 里
            let prepared = try LiveTextRequestFiles.createWorkDirectoryAndWriteRequest(image: croppedImage,
                                                                                       screenRect: screenRect,
                                                                                       screenFrame: screenFrame)
            workDir = prepared.workDir
            requestURL = prepared.requestURL
        } catch {
            onLaunchFailure(L10n.t("选字启动失败：%@", "Could not start Live Text: %@",
                                   "\(error)"))
            return
        }

        let client = LiveTextHelperClient()
        let launchDeadline = Date().addingTimeInterval(20)
        var sawAnyEvent = false
        var reportedFailure = false
        client.onEvent = { event in
            sawAnyEvent = true
            if event.event == .failed {
                liveTextFlowLogger.error("选字 helper 报告失败: \(event.message ?? "", privacy: .public)")
            }
        }
        client.onExit = { [weak self, weak client] in
            // helper 退出（正常 / 失败）：删掉私有工作目录（含裁剪图文件）
            try? FileManager.default.removeItem(at: workDir)
            if let self, let client, self.client === client {
                self.client = nil
                self.workDir = nil
            }
            // 启动失败（自己都没跑到报事件就退出 / 启动超时仍未退出）→ 给用户提示；
            // 主进程主动 stop() 关 stdin 导致的退出（换选区 / 退出 App）不算失败
            let stoppedByUs = client?.wasStoppedByUs ?? true
            if LiveTextLaunchFailurePolicy.shouldReport(sawAnyEvent: sawAnyEvent,
                                                        alreadyReported: reportedFailure,
                                                        stoppedByUs: stoppedByUs,
                                                        withinLaunchDeadline: Date() < launchDeadline) {
                reportedFailure = true
                onLaunchFailure(L10n.t("选字启动失败：选字进程意外退出", "Could not start Live Text: the helper exited unexpectedly"))
            }
        }
        self.client = client
        self.workDir = workDir
        client.run(requestPath: requestURL.path)
    }

    /// 关掉进行中的选字 helper（切新一轮 / 退出 App 时）；helper 读到 stdin EOF 自己退出
    func stopCurrent() {
        client?.stop()
        client = nil
        if let workDir {
            try? FileManager.default.removeItem(at: workDir)
            self.workDir = nil
        }
    }
}
