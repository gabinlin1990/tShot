import AVFoundation
import Cocoa

/// 录后预览小窗：点「停止录制」之后、弹保存面板之前，先让你看一眼录成什么样。
/// - MP4 用 AVPlayerLayer 循环播放；GIF 用 NSImageView 播放动图
/// - 下面一行显示「时长 · 尺寸 · 文件大小」
/// - 「保存…」→ 走现有的 NSSavePanel 逻辑（`onSave`）；「丢弃」/ Esc / 关窗 → 删掉临时文件（`onDiscard`）
/// - 录制已经停了（红框、点击光圈都收掉了），所以用普通 floating 层级就够了
final class RecordingPreviewWindowController: NSWindowController, NSWindowDelegate {
    private static let contentSize = CGSize(width: 480, height: 366)

    var onSave: (() -> Void)?
    var onDiscard: (() -> Void)?

    private var player: AVPlayer?
    private let previewView: PreviewView
    private var didFinish = false

    init(result: RecordingResult, fileSize: Int64, format: VideoFormat = .mp4) {
        if format == .gif {
            player = nil
        } else {
            let avPlayer = AVPlayer(url: result.url)
            player = avPlayer
        }
        previewView = PreviewView(frame: CGRect(origin: .zero, size: Self.contentSize),
                                  summary: RecordingGeometry.previewSummary(duration: result.duration,
                                                                           pixelSize: result.pixelSize,
                                                                           fileSize: fileSize))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: Self.contentSize),
                              styleMask: [.titled, .closable],
                              backing: .buffered,
                              defer: false)
        window.title = L10n.t("录屏预览", "Recording Preview")
        window.contentView = previewView
        // 让内容视图当第一响应者：Esc 才能走到它的 cancelOperation / keyDown（Esc = 丢弃）
        window.initialFirstResponder = previewView
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.hidesOnDeactivate = false
        window.center()
        super.init(window: window)

        window.delegate = self
        if let player {
            previewView.attach(player)
            // 播完自动重播（预览窗里循环看）
            NotificationCenter.default.addObserver(self, selector: #selector(didPlayToEnd),
                                                   name: .AVPlayerItemDidPlayToEndTime, object: player.currentItem)
        } else {
            previewView.attachImage(NSImage(contentsOf: result.url))
        }
        previewView.onSave = { [weak self] in self?.finish(save: true) }
        previewView.onDiscard = { [weak self] in self?.finish(save: false) }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(nil)
        player?.play()
    }

    /// 关闭窗口（红叉）= 丢弃
    func windowWillClose(_ notification: Notification) {
        player?.pause()
        finish(save: false)
    }

    @objc private func didPlayToEnd() {
        player?.seek(to: .zero)
        player?.play()
    }

    /// 只结算一次：保存交给 onSave（后面接 NSSavePanel），丢弃交给 onDiscard（删临时文件）
    private func finish(save: Bool) {
        guard !didFinish else { return }
        didFinish = true
        player?.pause()
        previewView.attach(nil)
        previewView.attachImage(nil)
        let handler = save ? onSave : onDiscard
        onSave = nil
        onDiscard = nil
        // 先收窗，再回调（保存面板 / 删除临时文件都在回调里）
        window?.delegate = nil
        close()
        handler?()
    }

    // MARK: - 内容视图

    private final class PreviewView: NSView {
        var onSave: (() -> Void)?
        var onDiscard: (() -> Void)?

        private let videoView = VideoView(frame: .zero)
        private let imageView = NSImageView(frame: .zero)
        private let summaryLabel = NSTextField(labelWithString: "")
        private let saveButton = NSButton(title: "", target: nil, action: nil)
        private let discardButton = NSButton(title: "", target: nil, action: nil)

        init(frame: NSRect, summary: String) {
            super.init(frame: frame)
            layoutSubviews()

            summaryLabel.stringValue = summary
            summaryLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            summaryLabel.textColor = .secondaryLabelColor
            summaryLabel.alignment = .center

            saveButton.title = L10n.t("保存…", "Save…")
            saveButton.bezelStyle = .rounded
            saveButton.keyEquivalent = "\r"
            saveButton.target = self
            saveButton.action = #selector(didClickSave)

            discardButton.title = L10n.t("丢弃", "Discard")
            discardButton.bezelStyle = .rounded
            discardButton.target = self
            discardButton.action = #selector(didClickDiscard)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func attach(_ player: AVPlayer?) {
            videoView.attach(player)
            videoView.isHidden = player == nil
        }

        func attachImage(_ image: NSImage?) {
            imageView.image = image
            imageView.animates = image != nil
            imageView.isHidden = image == nil
        }

        private func layoutSubviews() {
            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.imageAlignment = .alignCenter
            imageView.imageFrameStyle = .none
            imageView.wantsLayer = true
            imageView.layer?.backgroundColor = NSColor.black.cgColor
            let pad: CGFloat = 16
            let buttonHeight: CGFloat = 28
            let buttonWidth: CGFloat = 96

            let buttonsY = pad
            discardButton.frame = CGRect(x: bounds.maxX - pad - buttonWidth, y: buttonsY,
                                         width: buttonWidth, height: buttonHeight)
            saveButton.frame = CGRect(x: discardButton.frame.minX - 8 - buttonWidth, y: buttonsY,
                                      width: buttonWidth, height: buttonHeight)

            let labelY = buttonsY + buttonHeight + 8
            summaryLabel.frame = CGRect(x: pad, y: labelY, width: bounds.width - pad * 2, height: 16)

            let videoY = labelY + 16 + 10
            let contentFrame = CGRect(x: pad, y: videoY, width: bounds.width - pad * 2,
                                      height: max(0, bounds.height - videoY - pad))
            videoView.frame = contentFrame
            imageView.frame = contentFrame

            addSubview(videoView)
            addSubview(imageView)
            addSubview(summaryLabel)
            addSubview(saveButton)
            addSubview(discardButton)
        }

        /// Esc = 丢弃（窗口成为 key 后 Esc 会走 cancelOperation）
        override func cancelOperation(_ sender: Any?) {
            onDiscard?()
        }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 {   // Esc
                onDiscard?()
                return
            }
            super.keyDown(with: event)
        }

        override var acceptsFirstResponder: Bool { true }

        @objc private func didClickSave() {
            onSave?()
        }

        @objc private func didClickDiscard() {
            onDiscard?()
        }
    }

    /// 播放器画面（AVPlayerLayer，等比缩放、黑底）
    private final class VideoView: NSView {
        private let playerLayer = AVPlayerLayer()

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            playerLayer.videoGravity = .resizeAspect
            layer?.backgroundColor = NSColor.black.cgColor
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func attach(_ player: AVPlayer?) {
            playerLayer.player = player
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }
    }
}
