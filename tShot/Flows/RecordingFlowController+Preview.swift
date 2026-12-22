import Cocoa
import UniformTypeIdentifiers
import os

// 录后预览 + 保存面板
extension RecordingFlowController {
    /// 录后预览：先让你看一眼（临时 mp4 + 时长 / 尺寸 / 文件大小），再决定「保存…」还是「丢弃」
    func showPreview(_ result: RecordingResult) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: result.url.path)
        let fileSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0

        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        let controller = RecordingPreviewWindowController(result: result, fileSize: fileSize)
        controller.onSave = { [weak self] in
            self?.previewController = nil
            self?.promptSave(result)
        }
        controller.onDiscard = { [weak self] in
            self?.previewController = nil
            try? FileManager.default.removeItem(at: result.url)
            recordingFlowLogger.info("录屏已丢弃")
        }
        previewController = controller
        controller.showWindow(nil)
    }

    /// 录完弹系统保存面板：把临时 mp4 移到用户选的位置；取消就删掉临时文件
    func promptSave(_ result: RecordingResult) {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        let panel = NSSavePanel()
        panel.title = L10n.t("保存录屏", "Save Recording")
        panel.prompt = L10n.t("保存", "Save")
        panel.nameFieldStringValue = RecordingGeometry.defaultOutputFileName()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first

        if panel.runModal() == .OK, let url = panel.url {
            do {
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
                try FileManager.default.moveItem(at: result.url, to: url)
                recordingFlowLogger.info("录屏已保存：\(url.path, privacy: .public)")
            } catch {
                try? FileManager.default.removeItem(at: result.url)
                showError(error)
            }
        } else {
            try? FileManager.default.removeItem(at: result.url)
        }
    }
}
