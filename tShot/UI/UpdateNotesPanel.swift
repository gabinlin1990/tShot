import Cocoa
import QuartzCore

/// 「发现新版本」面板：**固定尺寸**（不随更新说明长短伸缩）、可滚动、原生富文本排版。
/// 跨版本更新时把当前版本之后每个版本的说明都列出来（`UpdateFeed.notesSince`）。
@MainActor
final class UpdateNotesPanelController: NSObject, NSWindowDelegate {
    enum Choice {
        case install
        case openReleases
        case later
    }

    /// 面板固定内容尺寸（宽 × 高）
    static let contentSize = NSSize(width: 520, height: 430)

    private var window: NSWindow?
    private var choice: Choice = .later
    /// 更新说明正文的丝滑滚动（妙控鼠标 / 触控板精确像素增量 + 传统滚轮共用缓动）
    private var smoothScroll: UpdateNotesSmoothScroller?
    private var scrollMonitor: Any?

    /// 同步弹窗（模态），返回用户的选择
    static func run(version: String, currentVersion: String,
                    entries: [UpdateFeed.HistoryEntry]) -> Choice {
        let controller = UpdateNotesPanelController()
        return controller.runModal(version: version, currentVersion: currentVersion, entries: entries)
    }

    private func runModal(version: String, currentVersion: String,
                          entries: [UpdateFeed.HistoryEntry]) -> Choice {
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }

        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.contentSize),
                              styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = L10n.t("发现新版本", "Update Available")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.contentView = makeContentView(version: version, currentVersion: currentVersion, entries: entries)
        self.window = window

        window.makeKeyAndOrderFront(nil)
        NSApp.runModal(for: window)
        window.orderOut(nil)
        window.delegate = nil
        window.close()
        tearDownSmoothScroll()
        self.window = nil
        return choice
    }

    private func tearDownSmoothScroll() {
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
        smoothScroll?.stop()
        smoothScroll = nil
    }

    // MARK: - 内容

    private func makeContentView(version: String, currentVersion: String,
                                 entries: [UpdateFeed.HistoryEntry]) -> NSView {
        let width = Self.contentSize.width
        let height = Self.contentSize.height
        let content = UpdateNotesContentView(frame: NSRect(x: 0, y: 0, width: width, height: height))

        let margin: CGFloat = 24
        let innerWidth = width - margin * 2

        // 标题
        let title = NSTextField(labelWithString: L10n.t("发现新版本 \(version)", "Update Available: \(version)"))
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = .labelColor
        title.lineBreakMode = .byTruncatingTail
        title.frame = NSRect(x: margin, y: 20, width: innerWidth, height: 24)
        content.addSubview(title)

        // 副标题：当前版本 → 目标版本
        let subtitleText: String
        if entries.count > 1 {
            subtitleText = L10n.t("当前版本 \(currentVersion) → \(version)（含 \(entries.count) 个版本的更新说明）",
                                  "Current version \(currentVersion) → \(version) (notes for \(entries.count) versions)")
        } else {
            subtitleText = L10n.t("当前版本 \(currentVersion) → \(version)",
                                  "Current version \(currentVersion) → \(version)")
        }
        let subtitle = NSTextField(labelWithString: subtitleText)
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.textColor = .secondaryLabelColor
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.frame = NSRect(x: margin, y: 48, width: innerWidth, height: 18)
        content.addSubview(subtitle)

        // 可滚动的说明正文（固定大小）：圆角卡片底 + 透明文本视图（去掉旧式 bezel 边框）
        let buttonsHeight: CGFloat = 68
        let scrollFrame = NSRect(x: margin, y: 78, width: innerWidth,
                                 height: height - 78 - buttonsHeight)
        content.addSubview(UpdateNotesCardView(frame: scrollFrame))
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = scrollFrame
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        // 滚轮速度：NSScrollView 的 verticalLineScroll 默认只有 10pt（不到一行正文高），
        // 传统滚轮（hasPreciseScrollingDeltas = false，按「行」给增量）滚一格只挪约 10pt，
        // 长更新说明会明显发黏、「阻力大」。按正文行高 × 3 设置（如走原生兜底也有 3 行/格）；
        // 实际滚动由 UpdateNotesSmoothScroller 统一接管：妙控鼠标 / 触控板的精确像素增量和
        // 传统滚轮都在同一个目标偏移上做 60fps 缓动，不再是一格一格硬跳。
        let bodyFont = NSFont.systemFont(ofSize: UpdateNotesFormatter.bodyFontSize)
        let bodyLineHeight = ceil(bodyFont.ascender - bodyFont.descender + bodyFont.leading) + 3
        let lineStep = bodyLineHeight * 3
        scroll.verticalLineScroll = lineStep
        scroll.verticalPageScroll = max(scrollFrame.height - bodyLineHeight * 2, bodyLineHeight)
        if let textView = scroll.documentView as? NSTextView {
            textView.drawsBackground = false
            textView.isEditable = false
            textView.isSelectable = true
            textView.textContainerInset = NSSize(width: 14, height: 12)
            // 其余（isVerticallyResizable / 宽度跟随 / containerSize）保持 scrollableTextView 自带配置；
            // 不手改 containerSize（无穷高度会干扰 TextKit 2 视口布局）
            let body: NSAttributedString
            if entries.isEmpty {
                body = NSAttributedString(string: L10n.t("本次更新没有附带说明。", "No update notes were provided."),
                                          attributes: [
                                              .font: NSFont.systemFont(ofSize: UpdateNotesFormatter.bodyFontSize),
                                              .foregroundColor: NSColor.secondaryLabelColor
                                          ])
            } else {
                body = UpdateNotesFormatter.attributedNotes(entries: entries)
            }
            textView.textStorage?.setAttributedString(body)
            textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
        }
        content.addSubview(scroll)

        // 丝滑滚动：本地面板事件监听（只吃鼠标在正文区域内的 scrollWheel，自己驱动 NSClipView 缓动）
        let smooth = UpdateNotesSmoothScroller(scrollView: scroll, lineStep: lineStep)
        smoothScroll = smooth
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self, weak scroll] event in
            MainActor.assumeIsolated {
                guard let self, let scroll, let window = scroll.window, event.window === window else {
                    return event
                }
                let point = scroll.convert(event.locationInWindow, from: nil)
                guard scroll.bounds.contains(point) else { return event }
                return self.smoothScroll?.handle(event) == true ? nil : event
            }
        }

        // 底部按钮：稍后 / 打开发布页 / 下载并安装（默认）
        let buttonHeight: CGFloat = 30
        let buttonY = height - 24 - buttonHeight
        let later = makeButton(title: L10n.t("稍后", "Later"), action: #selector(laterTapped))
        later.keyEquivalent = "\u{1b}"
        later.frame = NSRect(x: margin, y: buttonY, width: 72, height: buttonHeight)

        let install = makeButton(title: L10n.t("下载并安装", "Download & Install"), action: #selector(installTapped))
        install.keyEquivalent = "\r"
        install.frame = NSRect(x: width - margin - 116, y: buttonY, width: 116, height: buttonHeight)

        let releases = makeButton(title: L10n.t("打开发布页", "Open Releases Page"), action: #selector(releasesTapped))
        releases.frame = NSRect(x: install.frame.minX - 10 - 110, y: buttonY, width: 110, height: buttonHeight)

        let separator = NSBox(frame: NSRect(x: 0, y: height - 62, width: width, height: 1))
        separator.boxType = .custom
        separator.borderWidth = 0
        separator.fillColor = .separatorColor
        separator.contentViewMargins = .zero
        content.addSubview(separator)

        content.addSubview(later)
        content.addSubview(releases)
        content.addSubview(install)
        return content
    }

    private func makeButton(title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    // MARK: - 交互

    @objc private func installTapped() {
        choice = .install
        finishModal()
    }

    @objc private func releasesTapped() {
        choice = .openReleases
        finishModal()
    }

    @objc private func laterTapped() {
        choice = .later
        finishModal()
    }

    private func finishModal() {
        NSApp.stopModal()
    }

    /// 点窗口关闭按钮 = 稍后
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        choice = .later
        NSApp.stopModal()
        return false
    }
}

/// 更新说明正文的丝滑滚动：
/// - 妙控鼠标 / 触控板：`hasPreciseScrollingDeltas` 为 true，按系统像素增量累加到目标偏移，
///   再用 60fps 指数缓动追过去（消除小增量抖动 / 惯性末端顿一下）；
/// - 传统滚轮：按行增量 × `lineStep` 换算成目标偏移，同样缓动推进，不再一格一格硬跳；
/// - 缓动在两端夹紧，滚动条由 `reflectScrolledClipView` 同步；不用改 NSTextView / TextKit 2 的布局配置。
@MainActor
private final class UpdateNotesSmoothScroller {
    private weak var scrollView: NSScrollView?
    private let lineStep: CGFloat
    /// 缓动时间常数（秒）：越小越跟手，越大越绵；0.055 兼顾妙控鼠标跟手与滚轮一格的柔和收尾
    private let timeConstant: CFTimeInterval = 0.055
    private var targetOffset: CGFloat = 0
    private var timer: Timer?
    private var lastTickTime: CFTimeInterval = 0

    init(scrollView: NSScrollView, lineStep: CGFloat) {
        self.scrollView = scrollView
        self.lineStep = lineStep
    }

    deinit {
        timer?.invalidate()
    }

    /// 消费一次滚轮事件；返回 false 表示交给系统默认处理（内容不足一屏 / 横向滚动等）
    func handle(_ event: NSEvent) -> Bool {
        guard let scrollView, let documentView = scrollView.documentView,
              let clip = scrollView.contentView as? NSClipView else { return false }
        let maxOffset = max(0, documentView.frame.height - clip.bounds.height)
        guard maxOffset > 0 else { return false }
        let rawDelta = event.scrollingDeltaY
        guard rawDelta != 0 else { return false }
        let delta = event.hasPreciseScrollingDeltas ? rawDelta : rawDelta * lineStep
        if timer == nil {
            targetOffset = clip.bounds.origin.y
        }
        // NSEvent 正 delta = 向上滚（内容下移 / 偏移减小），与 NSScrollView 一致
        targetOffset = min(max(targetOffset - delta, 0), maxOffset)
        if abs(targetOffset - clip.bounds.origin.y) < 0.2 {
            stop()
        } else {
            start()
        }
        return true
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        lastTickTime = 0
    }

    private func start() {
        guard timer == nil else { return }
        lastTickTime = 0
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard let scrollView, let documentView = scrollView.documentView,
              let clip = scrollView.contentView as? NSClipView else {
            stop()
            return
        }
        let maxOffset = max(0, documentView.frame.height - clip.bounds.height)
        let target = min(max(targetOffset, 0), maxOffset)
        let current = clip.bounds.origin.y
        let diff = target - current
        if abs(diff) < 0.2 {
            applyScroll(to: target, clip: clip, scrollView: scrollView)
            stop()
            return
        }
        let now = CACurrentMediaTime()
        let dt = lastTickTime > 0
            ? min(max(now - lastTickTime, 1.0 / 240.0), 1.0 / 30.0)
            : 1.0 / 60.0
        lastTickTime = now
        let factor = 1 - exp(-dt / timeConstant)
        applyScroll(to: current + diff * factor, clip: clip, scrollView: scrollView)
    }

    private func applyScroll(to y: CGFloat, clip: NSClipView, scrollView: NSScrollView) {
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clip)
    }
}

/// 面板内容视图：左上原点（方便按顶边排布）
private final class UpdateNotesContentView: NSView {
    override var isFlipped: Bool { true }
}


/// 更新说明正文的圆角卡片底（跟随系统深浅色）
private final class UpdateNotesCardView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        NSColor.separatorColor.withAlphaComponent(0.6).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}
