import Cocoa

/// 「下载更新」进度面板：固定小窗，显示当前阶段文案 + 进度条 + 取消按钮。
/// 非模态（不挡主线程；下载完由调用方关掉再装），Esc / 取消按钮 = 取消下载。
@MainActor
final class UpdateProgressPanelController: NSObject, NSWindowDelegate {
    /// 面板固定内容尺寸（宽 × 高）
    static let contentSize = NSSize(width: 420, height: 156)

    /// 点了「取消」/ 按 Esc
    var onCancel: (() -> Void)?

    private let version: String
    private var window: NSWindow?
    private var progressBar: NSProgressIndicator?
    private var statusLabel: NSTextField?
    private var sourceLabel: NSTextField?
    private var cancelButton: NSButton?
    private var currentPhase: UpdateProgressPhase = .downloading(UpdateDownloadProgress())
    /// 当前（或最后一次）显示过的下载源名，校验 / 解压阶段继续保留
    private var sourceName: String?

    init(version: String) {
        self.version = version
        super.init()
    }

    /// 显示面板（已显示则提到最前）
    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.contentSize),
                              styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.title = L10n.t("下载更新", "Download Update")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.contentView = makeContentView()
        self.window = window
        apply(currentPhase)
        window.makeKeyAndOrderFront(nil)
    }

    /// 刷新阶段（文案 / 进度条 / 取消按钮）
    func update(_ phase: UpdateProgressPhase) {
        currentPhase = phase
        apply(phase)
    }

    /// 刷新当前下载源提示（nil = 暂无 / 未知时不显示；已有过的下载源会一直保留到面板关闭）
    func updateSource(_ source: URL?) {
        guard let source else { return }
        sourceName = UpdateProgressText.sourceName(for: source)
        applySourceText()
    }

    /// 关掉面板（不触发取消）
    func close() {
        guard let window else { return }
        window.delegate = nil
        window.orderOut(nil)
        window.close()
        self.window = nil
        self.progressBar = nil
        self.statusLabel = nil
        self.sourceLabel = nil
        self.cancelButton = nil
        self.sourceName = nil
    }

    // MARK: - 内容

    private func makeContentView() -> NSView {
        let width = Self.contentSize.width
        let height = Self.contentSize.height
        let content = UpdateProgressContentView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let margin: CGFloat = 24
        let innerWidth = width - margin * 2

        let title = NSTextField(labelWithString: L10n.t("正在下载更新 %@", "Downloading Update %@",
                                                        String(describing: version)))
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = .labelColor
        title.lineBreakMode = .byTruncatingTail
        title.frame = NSRect(x: margin, y: 20, width: innerWidth, height: 22)
        content.addSubview(title)

        let bar = NSProgressIndicator()
        bar.style = .bar
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 100
        bar.doubleValue = 0
        bar.controlSize = .regular
        bar.frame = NSRect(x: margin, y: 56, width: innerWidth, height: 18)
        bar.setAccessibilityLabel(L10n.t("下载进度", "Download progress"))
        content.addSubview(bar)
        progressBar = bar

        let status = NSTextField(labelWithString: "")
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingMiddle
        status.frame = NSRect(x: margin, y: 84, width: innerWidth, height: 18)
        content.addSubview(status)
        statusLabel = status

        let cancelWidth: CGFloat = 88
        // 「下载源：GitHub」提示：和取消按钮同一行，靠左
        let source = NSTextField(labelWithString: "")
        source.font = .systemFont(ofSize: 11)
        source.textColor = .tertiaryLabelColor
        source.lineBreakMode = .byTruncatingMiddle
        source.frame = NSRect(x: margin, y: height - 22 - 30 + 6, width: innerWidth - cancelWidth - 12, height: 18)
        content.addSubview(source)
        sourceLabel = source
        applySourceText()

        let cancel = NSButton(title: L10n.t("取消", "Cancel"), target: self, action: #selector(cancelTapped))
        cancel.bezelStyle = .rounded
        cancel.controlSize = .regular
        cancel.keyEquivalent = "\u{1b}"
        cancel.frame = NSRect(x: width - margin - cancelWidth, y: height - 22 - 30, width: cancelWidth, height: 30)
        content.addSubview(cancel)
        cancelButton = cancel
        return content
    }

    private func apply(_ phase: UpdateProgressPhase) {
        guard let progressBar, let statusLabel, let cancelButton else { return }
        statusLabel.stringValue = phase.statusText
        if let fraction = phase.fraction {
            progressBar.stopAnimation(nil)
            progressBar.isIndeterminate = false
            progressBar.doubleValue = min(100, max(0, fraction * 100))
        } else {
            if !progressBar.isIndeterminate { progressBar.isIndeterminate = true }
            progressBar.startAnimation(nil)
        }
        cancelButton.isEnabled = phase.allowsCancel
    }

    private func applySourceText() {
        guard let sourceLabel else { return }
        if let sourceName, !sourceName.isEmpty {
            sourceLabel.stringValue = L10n.t("下载源：%@", "Download source: %@", sourceName)
        } else {
            sourceLabel.stringValue = ""
        }
    }

    // MARK: - 交互

    @objc private func cancelTapped() {
        onCancel?()
    }

    /// 用户点窗口关闭按钮 = 取消
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        onCancel?()
        return false
    }
}

/// 面板内容视图：左上原点（方便按顶边排布）
private final class UpdateProgressContentView: NSView {
    override var isFlipped: Bool { true }
}
