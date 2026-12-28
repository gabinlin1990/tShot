import AVFoundation
import Cocoa
import ImageIO

/// 录后预览小窗：点「停止录制」之后、弹保存面板之前，先让你看一眼录成什么样。
/// - **「自动播放」跟「点 / 拖进度条定位」分开**：底部 `自动播放` 勾选框（持久化，默认关）决定打开预览时是否自动开始播；
///   点裁剪条只把播放头跳到该位置，不改播放状态（正在播就接着播，暂停着就停在那一帧）
/// - 点「播放 / 暂停」（或空格）手动播 / 停；播放中「在此处分割 / 剪掉此段」置灰（不随播放头逐帧闪），暂停后可用
/// - MP4 用 AVPlayerLayer 循环播放；GIF 用按需解码的流式逐帧播放（只保留当前帧，不把整段动图读进内存）
/// - 播放行显示「播放 / 暂停」+ 当前时间 / 总时长 + 「时长 · 尺寸 · 文件大小」
/// - 裁剪条：每段保留区间各有起止把手（去头 / 去尾 / 剪掉中段）；轨道空白处按住可拖动定位播放头，播放头所在段会描边标出，
///   可「在此处分割」成多段、「剪掉此段」，各段按时间顺序拼接；区间等于全程就是不裁剪
/// - 「保存…」→ 走现有的 NSSavePanel 逻辑（`onSave`，带上当前裁剪区间）；
///   「丢弃」/ Esc / 关窗 → 删掉临时文件（`onDiscard`）
/// - 裁剪导出期间由流程层调 `setTrimming(true)`：按钮禁用 + 显示「正在裁剪…」，导出成功后才收窗
/// - 录制已经停了（红框、点击光圈都收掉了），所以用普通 floating 层级就够了
final class RecordingPreviewWindowController: NSWindowController, NSWindowDelegate {
    private static let contentSize = CGSize(width: 520, height: 490)

    /// 点「保存…」：带上当前裁剪区间（等于全程表示没裁剪，流程层直接走原保存流程）
    var onSave: ((RecordingTrim) -> Void)?
    var onDiscard: (() -> Void)?

    private var player: AVPlayer?
    /// GIF 预览：按帧解码只保留当前帧（不再 NSImage(contentsOf:) 整段加载）
    private let gifPlayer: GIFPreviewPlayer?
    private let previewView: PreviewView
    /// 原片时长（裁剪区间的上限）
    private let duration: TimeInterval
    /// 当前裁剪区间
    private var trim: RecordingTrim
    /// 预览播放按裁剪区间走时的时间观察者（不裁剪时为 nil）
    private var timeObserver: Any?
    /// 裁剪条播放头时间观察者（一直跟着播放，不裁剪时也显示播放位置）
    private var playheadObserver: Any?
    private var didFinish = false
    /// 正在按裁剪区间导出：期间忽略丢弃 / 关窗，直到流程层收窗
    private var isTrimming = false
    /// 当前是否在播放（打开时是否自动开始由「自动播放」开关决定；播放中不逐帧重算编辑按钮）
    private var isPlaying = false
    /// 录屏预览偏好（「自动播放」开关，持久化）
    private var previewPreferences = RecordingPreviewPreferencesStore.load()

    /// 当前裁剪区间（= 全程表示不裁剪）
    var currentTrim: RecordingTrim { trim }

    init(result: RecordingResult, fileSize: Int64, format: VideoFormat = .mp4) {
        // 动图（GIF / HEIC 序列）用 ImageIO 逐帧播放；MP4（H.264 / HEVC）用 AVPlayer
        let isAnimatedImage = format.supportsSamplingRate
        if isAnimatedImage {
            player = nil
        } else {
            let avPlayer = AVPlayer(url: result.url)
            player = avPlayer
        }
        duration = max(0, result.duration)
        trim = RecordingTrim.full(duration: duration)
        let view = PreviewView(frame: CGRect(origin: .zero, size: Self.contentSize),
                               summary: RecordingGeometry.previewSummary(duration: result.duration,
                                                                         pixelSize: result.pixelSize,
                                                                         fileSize: fileSize))
        previewView = view
        if isAnimatedImage {
            let gif = GIFPreviewPlayer(url: result.url, maxPixelSize: 960, trim: trim)
            gif?.onFrame = { [weak view] image in view?.attachFrame(image) }
            gif?.onTime = { [weak view] seconds in view?.setPlayheadTime(seconds) }
            gifPlayer = gif
        } else {
            gifPlayer = nil
        }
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
        previewView.configure(trim: trim, duration: duration)
        if let player {
            previewView.attach(player)
            // 播完自动重播（预览窗里循环看）
            NotificationCenter.default.addObserver(self, selector: #selector(didPlayToEnd),
                                                   name: .AVPlayerItemDidPlayToEndTime, object: player.currentItem)
            let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
            playheadObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                MainActor.assumeIsolated {
                    guard let self, !self.didFinish else { return }
                    let seconds = time.seconds
                    self.previewView.setPlayheadTime(seconds.isFinite ? seconds : nil)
                }
            }
        }
        previewView.onSave = { [weak self] in self?.finish(save: true) }
        previewView.onDiscard = { [weak self] in self?.finish(save: false) }
        previewView.onTrimChanged = { [weak self] newTrim in self?.applyTrim(newTrim, committed: false) }
        previewView.onTrimCommitted = { [weak self] newTrim in self?.applyTrim(newTrim, committed: true) }
        previewView.onResetTrim = { [weak self] in
            guard let self else { return }
            self.applyTrim(.full(duration: self.duration), committed: true)
        }
        previewView.onTogglePlayback = { [weak self] in self?.togglePreviewPlayback() }
        previewView.onSeekTime = { [weak self] time in self?.seekPreview(to: time) }
        previewView.configureAutoPlay(previewPreferences.autoPlay)
        previewView.onAutoPlayToggled = { [weak self] on in
            guard let self else { return }
            self.previewPreferences.autoPlay = on
            RecordingPreviewPreferencesStore.save(self.previewPreferences)
            // 勾上立刻开始播；取消时若正在播就停下（之后打开预览停在第一帧）
            if on {
                self.playPreview()
            } else if self.isPlaying {
                self.pausePreview()
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        if let playheadObserver, let player {
            player.removeTimeObserver(playheadObserver)
        }
        gifPlayer?.stop()
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(nil)
        // 先把播放头摆在开头第一帧；要不要自动开始播由「自动播放」开关决定（默认关）
        setPlaying(false)
        if let player {
            player.pause()
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            previewView.setPlayheadTime(0)
        } else {
            gifPlayer?.prepare()
            previewView.setPlayheadTime(gifPlayer == nil ? nil : trim.start)
        }
        if previewPreferences.autoPlay {
            playPreview()
        }
    }

    /// 关闭窗口（红叉）= 丢弃（裁剪导出中关窗不算丢弃，导出会继续走完）
    func windowWillClose(_ notification: Notification) {
        isPlaying = false
        previewView.setPlaying(false)
        player?.pause()
        gifPlayer?.stop()
        finish(save: false)
    }

    @objc private func didPlayToEnd() {
        guard !didFinish else { return }
        if trim.isFull(duration: duration) {
            player?.seek(to: .zero)
            player?.play()
        } else {
            seekPlayerToTrimStart()
        }
    }

    // MARK: - 裁剪

    /// 裁剪条变了：记下新区间（不改播放状态）；松手时把预览播放头挪回保留区间（落在空隙里就跳到下一段）
    private func applyTrim(_ newTrim: RecordingTrim, committed: Bool) {
        guard !isTrimming else { return }
        let clamped = newTrim.clamped(to: duration)
        trim = clamped
        previewView.configure(trim: clamped, duration: duration)
        if committed, let gifPlayer {
            gifPlayer.setTrim(clamped)
        }
        syncPlaybackRange()
        if committed {
            seekPlaybackIfOutsideKept()
        }
    }

    /// 预览播放只播保留段：段尾 / 剪掉的空隙直接跳到下一段开头（最后一段播完回到第一段循环）。
    /// 区间回到全程时卸掉观察者，播放行为和改版前完全一致。
    /// 观察者只跟「裁没裁」有关（区间值每次都现读 trim），所以拖把手时不会反复装卸。
    private func syncPlaybackRange() {
        let trimmed = !trim.isFull(duration: duration)
        if trimmed && timeObserver != nil { return }        // 已在盯着区间了，不用重装
        if !trimmed && timeObserver == nil { return }       // 没裁剪也没装，不用动
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        guard let player, !trim.isFull(duration: duration) else { return }
        let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.didFinish else { return }
                let current = time.seconds
                guard current.isFinite else { return }
                // 播到段尾 / 落在剪掉的空隙里 → 跳到下一段开头（播完最后一段回到开头循环）
                if let target = self.trim.playbackJump(from: current, totalDuration: self.duration) {
                    self.player?.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                                      toleranceBefore: .zero, toleranceAfter: .zero)
                }
            }
        }
    }

    /// 播放按钮 / 空格：开始 ↔ 暂停预览（MP4 和 GIF 都响应）
    private func togglePreviewPlayback() {
        guard !isTrimming, !didFinish else { return }
        if isPlaying {
            pausePreview()
        } else {
            playPreview()
        }
    }

    private func playPreview() {
        guard !isTrimming, !didFinish else { return }
        if let player {
            player.play()
        } else {
            gifPlayer?.play()
        }
        setPlaying(true)
    }

    private func pausePreview() {
        guard !didFinish else { return }
        if let player {
            player.pause()
        } else {
            gifPlayer?.pause()
        }
        setPlaying(false)
    }

    /// 记录播放状态并同步到界面（按钮标题 + 暂停时按当前播放头刷新编辑按钮可用性）
    private func setPlaying(_ playing: Bool) {
        isPlaying = playing
        previewView.setPlaying(playing)
    }

    /// 点裁剪条轨道：只把播放头跳到该时刻（落在剪掉的空隙里就取最近的保留位置）；
    /// 不改播放状态——正在播就接着从新位置播，暂停着就停在那一帧
    private func seekPreview(to time: TimeInterval) {
        guard !isTrimming, !didFinish else { return }
        let target = trim.nearestKeptTime(to: time, totalDuration: duration)
        previewView.setPlayheadTime(target)
        if let player {
            player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            gifPlayer?.seek(to: target)
        }
    }

    /// 把播放头挪到（当前若在保留区间里就不动）最近的保留位置（不改播放状态）
    private func seekPlaybackIfOutsideKept() {
        guard let player else { return }
        let current = player.currentTime().seconds
        guard current.isFinite,
              let target = trim.playbackJump(from: current, totalDuration: duration) else { return }
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        previewView.setPlayheadTime(target)
    }

    /// 把播放头挪到第一段保留区间开头并继续播（循环播完一段回到开头）
    private func seekPlayerToTrimStart() {
        guard let player else { return }
        let start = trim.isFull(duration: duration) ? 0 : trim.start
        player.seek(to: CMTime(seconds: start, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        if !didFinish {
            player.play()
        }
    }

    /// 流程层调：按裁剪区间导出中（禁用按钮 + 显示「正在裁剪…」）；失败时传 false 恢复可操作
    func setTrimming(_ trimming: Bool) {
        guard !didFinish else { return }
        isTrimming = trimming
        if trimming { pausePreview() }
        gifPlayer?.setSuspended(trimming)
        previewView.setBusy(trimming)
    }

    // MARK: - 收尾

    /// 停播 + 断开视图 + 摘 delegate（`close()` 会走 windowWillClose，所以先摘 delegate）
    private func teardown() {
        isPlaying = false
        previewView.setPlaying(false)
        player?.pause()
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        if let playheadObserver, let player {
            player.removeTimeObserver(playheadObserver)
        }
        playheadObserver = nil
        gifPlayer?.stop()
        previewView.attach(nil)
        previewView.attachFrame(nil)
        onSave = nil
        onDiscard = nil
        window?.delegate = nil
        close()
    }

    /// 流程层收窗（裁剪导出完成 / 已交给保存面板）：不再回调 onSave / onDiscard
    func dismiss() {
        guard !didFinish else { return }
        didFinish = true
        teardown()
    }

    /// 只结算一次：
    /// - 保存 → 把当前裁剪区间交给 onSave，窗口留给流程层收（导出期间还要显示「正在裁剪…」）
    /// - 丢弃 → 收窗后交给 onDiscard（删临时文件）
    private func finish(save: Bool) {
        guard !didFinish, !isTrimming else { return }
        if save {
            onSave?(trim)
            return
        }
        let handler = onDiscard
        dismiss()
        handler?()
    }

    // MARK: - 内容视图

    private final class PreviewView: NSView {
        var onSave: (() -> Void)?
        var onDiscard: (() -> Void)?
        /// 拖动把手过程中（实时刷新区间文案）
        var onTrimChanged: ((RecordingTrim) -> Void)?
        /// 松手（把预览播放头挪到新区间）
        var onTrimCommitted: ((RecordingTrim) -> Void)?
        var onResetTrim: (() -> Void)?
        /// 播放按钮 / 空格：暂停 / 继续预览
        var onTogglePlayback: (() -> Void)?
        /// 勾 / 取消「自动播放」：由控制器持久化并决定立即播放或暂停
        var onAutoPlayToggled: ((Bool) -> Void)?
        /// 点裁剪条空白：预览跳到该时刻（只定位，不改播放状态）
        var onSeekTime: ((TimeInterval) -> Void)?

        private let videoView = VideoView(frame: .zero)
        private let imageView = NSImageView(frame: .zero)
        private let trimBar = TrimBarView(frame: .zero)
        private let summaryLabel = NSTextField(labelWithString: "")
        private let rangeLabel = NSTextField(labelWithString: "")
        private let hintLabel = NSTextField(labelWithString: "")
        private let playButton = NSButton(title: "", target: nil, action: nil)
        private let timeLabel = NSTextField(labelWithString: "")
        private let autoPlayCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        private let resetButton = NSButton(title: "", target: nil, action: nil)
        private let splitButton = NSButton(title: "", target: nil, action: nil)
        private let deleteSegmentButton = NSButton(title: "", target: nil, action: nil)
        private let spinner = NSProgressIndicator(frame: .zero)
        private let saveButton = NSButton(title: "", target: nil, action: nil)
        private let discardButton = NSButton(title: "", target: nil, action: nil)
        private var trim = RecordingTrim(start: 0, end: 0)
        private var duration: TimeInterval = 0
        private var isBusy = false
        /// 当前是否在播放：播放中不逐帧重算编辑按钮（避免按钮随播放头来回闪）
        private(set) var isPlaying = false
        /// 当前播放头位置（秒）；「在此处分割 / 剪掉此段」都以它为准
        private var playheadTime: TimeInterval?

        init(frame: NSRect, summary: String) {
            super.init(frame: frame)
            // 默认两个画面都隐藏；MP4 走 attach(player:) 只显示 videoView，GIF 走 attachFrame(_:) 只显示 imageView。
            // 之前 imageView 在 MP4 模式下也可见（黑底盖在 AVPlayerLayer 上面）→ 预览窗黑屏但文件本身正常。
            videoView.isHidden = true
            imageView.isHidden = true

            summaryLabel.stringValue = summary
            summaryLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            summaryLabel.textColor = .secondaryLabelColor
            summaryLabel.alignment = .right
            summaryLabel.lineBreakMode = .byTruncatingHead
            summaryLabel.setAccessibilityHelp(L10n.t("时长 · 尺寸 · 文件大小", "Duration · size · file size"))

            rangeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            rangeLabel.textColor = .labelColor
            rangeLabel.lineBreakMode = .byTruncatingTail

            // 一句人话说明操作逻辑（按钮名字和播放头的关系都在这）
            hintLabel.stringValue = L10n.t(
                "拖动两端把手调整要保留的片段；点或拖进度条把播放头移到该位置（不改播放状态），暂停后用「在此处分割」切成两段，或「剪掉此段」删掉这一段。",
                "Drag handles to choose what to keep. Click or drag the bar to move the playhead (play state stays as is); when paused, split or cut the segment there.")
            hintLabel.font = .systemFont(ofSize: 12)
            hintLabel.textColor = .secondaryLabelColor
            hintLabel.maximumNumberOfLines = 2
            hintLabel.lineBreakMode = .byWordWrapping
            hintLabel.cell?.wraps = true
            hintLabel.cell?.isScrollable = false
            hintLabel.cell?.usesSingleLineMode = false

            playButton.bezelStyle = .rounded
            playButton.imagePosition = .imageLeading
            playButton.target = self
            playButton.action = #selector(didClickPlayPause)
            playButton.toolTip = L10n.t("播放 / 暂停预览（空格）", "Play / pause preview (Space)")
            playButton.setAccessibilityHelp(L10n.t("播放 / 暂停预览（空格）", "Play / pause preview (Space)"))

            timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            timeLabel.textColor = .labelColor
            timeLabel.alignment = .left
            timeLabel.lineBreakMode = .byTruncatingTail

            // 「自动播放」开关：跟「点 / 拖进度条定位」分开——进度条只负责跳转，要不要自动播由这里决定
            autoPlayCheckbox.title = L10n.t("自动播放", "Auto-play")
            autoPlayCheckbox.font = .systemFont(ofSize: 13)
            autoPlayCheckbox.toolTip = L10n.t("打开预览时自动开始播放；关掉后每次打开停在第一帧，点「播放」/ 空格才播（进度条定位不受影响）",
                                              "Start playing automatically when the preview opens; when off, it stays on the first frame until you press Play / Space (clicking the bar just seeks)")
            autoPlayCheckbox.setAccessibilityHelp(L10n.t("打开预览时自动开始播放", "Start playing automatically when the preview opens"))
            autoPlayCheckbox.target = self
            autoPlayCheckbox.action = #selector(didClickAutoPlay)

            videoView.setAccessibilityElement(true)
            videoView.setAccessibilityRole(.image)
            videoView.setAccessibilityLabel(AccessibilityLabels.recordingPreviewImage())
            videoView.setAccessibilityHelp(AccessibilityLabels.recordingPreviewImageHelp())
            imageView.setAccessibilityLabel(AccessibilityLabels.recordingPreviewImage())
            imageView.setAccessibilityHelp(AccessibilityLabels.recordingPreviewImageHelp())

            resetButton.title = L10n.t("恢复全程", "Full Length")
            resetButton.bezelStyle = .rounded
            resetButton.target = self
            resetButton.action = #selector(didClickReset)
            resetButton.toolTip = L10n.t("取消裁剪，保留整段录制", "Clear the trim and keep the whole recording")
            resetButton.setAccessibilityHelp(L10n.t("取消裁剪，保留整段录制", "Clear the trim and keep the whole recording"))

            splitButton.title = L10n.t("在此处分割", "Split Here")
            splitButton.bezelStyle = .rounded
            splitButton.target = self
            splitButton.action = #selector(didClickSplit)
            splitButton.toolTip = L10n.t("在播放头当前位置把保留片段切成两段（先暂停并点进度条定位）",
                                         "Split the kept segment at the playhead (pause and click the bar to position it)")
            splitButton.setAccessibilityHelp(L10n.t("在播放头当前位置把保留片段切成两段",
                                                    "Split the kept segment at the playhead"))
            deleteSegmentButton.title = L10n.t("剪掉此段", "Cut Segment")
            deleteSegmentButton.bezelStyle = .rounded
            deleteSegmentButton.target = self
            deleteSegmentButton.action = #selector(didClickDeleteSegment)
            deleteSegmentButton.toolTip = L10n.t("剪掉播放头所在的那一段（只剩一段时不可用）",
                                                 "Remove the kept segment at the playhead (needs more than one segment)")
            deleteSegmentButton.setAccessibilityHelp(L10n.t("剪掉播放头所在的那一段（只剩一段时不可用）",
                                                            "Remove the kept segment at the playhead (needs more than one segment)"))

            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.isDisplayedWhenStopped = false
            spinner.isHidden = true
            spinner.setAccessibilityLabel(AccessibilityLabels.recordingPreviewBusy())

            saveButton.title = L10n.t("保存…", "Save…")
            saveButton.bezelStyle = .rounded
            saveButton.keyEquivalent = "\r"
            saveButton.target = self
            saveButton.action = #selector(didClickSave)

            discardButton.title = L10n.t("丢弃", "Discard")
            discardButton.bezelStyle = .rounded
            discardButton.target = self
            discardButton.action = #selector(didClickDiscard)

            trimBar.onChange = { [weak self] newTrim in
                guard let self else { return }
                self.trim = newTrim
                self.refreshRangeLabel()
                self.updateEditButtons()
                self.onTrimChanged?(newTrim)
            }
            trimBar.onCommit = { [weak self] newTrim in
                self?.onTrimCommitted?(newTrim)
            }
            trimBar.onSeek = { [weak self] time in
                self?.onSeekTime?(time)
            }
            trimBar.onTogglePlayback = { [weak self] in self?.onTogglePlayback?() }
            trimBar.onDiscard = { [weak self] in self?.onDiscard?() }

            layoutSubviews()
            refreshPlayButton()
            refreshTimeLabel()
            wireKeyViewLoop()
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        /// 播放头位置（nil = 隐藏）；播放中只更新画面 / 时间文案，不重算编辑按钮（按钮不会跟着播放闪）
        func setPlayheadTime(_ seconds: TimeInterval?) {
            playheadTime = seconds
            trimBar.playheadTime = seconds
            refreshTimeLabel()
            if !isPlaying {
                updateEditButtons()
            }
        }

        /// 播放状态切换：按钮换成「播放 / 暂停」；编辑按钮只在暂停时可用（播放中变灰，不随播放头闪）
        func setPlaying(_ playing: Bool) {
            isPlaying = playing
            refreshPlayButton()
            updateEditButtons()
        }

        /// 同步「自动播放」勾选状态（不回调）
        func configureAutoPlay(_ on: Bool) {
            autoPlayCheckbox.state = on ? .on : .off
        }

        private func refreshPlayButton() {
            playButton.title = isPlaying ? L10n.t("暂停", "Pause") : L10n.t("播放", "Play")
            playButton.image = NSImage(systemSymbolName: isPlaying ? "pause.fill" : "play.fill",
                                       accessibilityDescription: nil)
            playButton.setAccessibilityLabel(isPlaying ? L10n.t("暂停预览", "Pause preview")
                                                       : L10n.t("播放预览", "Play preview"))
        }

        private func refreshTimeLabel() {
            timeLabel.stringValue = "\(RecordingTrim.formatTime(playheadTime ?? 0)) / \(RecordingTrim.formatTime(duration))"
            if window?.isVisible == true {
                NSAccessibility.post(element: timeLabel, notification: .valueChanged)
            }
        }

        func configure(trim: RecordingTrim, duration: TimeInterval) {
            self.trim = trim
            self.duration = duration
            trimBar.configure(trim: trim, duration: duration)
            let trimmable = RecordingTrim.isTrimmable(duration: duration)
            let trimmed = !trim.isFull(duration: duration)
            trimBar.isEnabled = trimmable && !isBusy
            resetButton.isHidden = !trimmable
            resetButton.isEnabled = trimmable && !isBusy && trimmed
            splitButton.isHidden = !trimmable
            deleteSegmentButton.isHidden = !trimmable
            saveButton.title = trimmed ? L10n.t("保存裁剪…", "Save Trim…") : L10n.t("保存…", "Save…")
            refreshRangeLabel()
            refreshTimeLabel()
            wireKeyViewLoop()
            updateEditButtons()
            postAccessibilityLayoutChanged()
        }

        /// 在此处分割 / 剪掉此段按当前播放头位置能不能用（播放中一律不可用：先暂停再编辑）
        private func updateEditButtons() {
            let usable = RecordingTrim.isTrimmable(duration: duration) && !isBusy && !isPlaying
            let time = playheadTime
            splitButton.isEnabled = usable && time != nil
                && time.flatMap { trim.splitting(at: $0, totalDuration: duration) } != nil
            deleteSegmentButton.isEnabled = usable && time != nil
                && time.flatMap { trim.removingSegment(containing: $0, totalDuration: duration) } != nil
            playButton.isEnabled = !isBusy
        }

        /// 导出中：按钮全部禁用 + 转圈 + 「正在裁剪…」
        func setBusy(_ busy: Bool) {
            isBusy = busy
            saveButton.isEnabled = !busy
            discardButton.isEnabled = !busy
            playButton.isEnabled = !busy
            resetButton.isEnabled = !busy && RecordingTrim.isTrimmable(duration: duration)
                && !trim.isFull(duration: duration)
            trimBar.isEnabled = !busy && RecordingTrim.isTrimmable(duration: duration)
            updateEditButtons()
            if busy {
                spinner.isHidden = false
                spinner.startAnimation(nil)
            } else {
                spinner.stopAnimation(nil)
                spinner.isHidden = true
            }
            refreshRangeLabel()
            postAccessibilityLayoutChanged()
        }

        private func refreshRangeLabel() {
            if isBusy {
                rangeLabel.stringValue = L10n.t("正在裁剪…", "Trimming…")
            } else if !RecordingTrim.isTrimmable(duration: duration) {
                rangeLabel.stringValue = L10n.t("片段太短，无法裁剪", "Too short to trim")
            } else {
                rangeLabel.stringValue = "\(trim.rangeText()) · \(trim.durationText)"
            }
            if window?.isVisible == true {
                NSAccessibility.post(element: rangeLabel, notification: .valueChanged)
            }
        }

        /// 显式键盘焦点顺序：自动播放 → 播放 → 裁剪条 → 在此处分割 → 剪掉此段 → 恢复全程（显示时）→ 保存 → 丢弃 → 回到自动播放
        private func wireKeyViewLoop() {
            nextKeyView = autoPlayCheckbox
            autoPlayCheckbox.nextKeyView = playButton
            playButton.nextKeyView = trimBar
            trimBar.nextKeyView = splitButton.isHidden ? (resetButton.isHidden ? saveButton : resetButton) : splitButton
            splitButton.nextKeyView = deleteSegmentButton
            deleteSegmentButton.nextKeyView = resetButton.isHidden ? saveButton : resetButton
            resetButton.nextKeyView = saveButton
            saveButton.nextKeyView = discardButton
            discardButton.nextKeyView = self
        }

        func attach(_ player: AVPlayer?) {
            videoView.attach(player)
            videoView.isHidden = player == nil
            if player != nil {
                // MP4 预览：隐藏 GIF 帧视图，避免黑底 imageView 盖住 AVPlayerLayer
                imageView.image = nil
                imageView.isHidden = true
            }
        }

        /// GIF 流式预览：每次只换当前帧（NSImageView 不开 animates，避免整段动图解码常驻）
        func attachFrame(_ image: CGImage?) {
            imageView.animates = false
            imageView.image = image.map { NSImage(cgImage: $0, size: CGSize(width: $0.width, height: $0.height)) }
            imageView.isHidden = image == nil
            if image != nil {
                videoView.isHidden = true
            }
        }

        private func layoutSubviews() {
            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.imageAlignment = .alignCenter
            imageView.imageFrameStyle = .none
            imageView.wantsLayer = true
            imageView.layer?.backgroundColor = NSColor.black.cgColor
            let pad: CGFloat = 16
            let actionHeight: CGFloat = 30
            let actionWidth: CGFloat = 104
            let rowGap: CGFloat = 6

            // 底部主操作：保存（默认按钮）/ 丢弃；左边是「自动播放」开关
            discardButton.frame = CGRect(x: bounds.maxX - pad - actionWidth, y: pad,
                                         width: actionWidth, height: actionHeight)
            saveButton.frame = CGRect(x: discardButton.frame.minX - 10 - actionWidth, y: pad,
                                      width: actionWidth, height: actionHeight)
            let autoSize = autoPlayCheckbox.sizeThatFits(NSSize(width: bounds.width, height: 24))
            autoPlayCheckbox.frame = CGRect(x: pad, y: pad + (actionHeight - 22) / 2,
                                            width: ceil(autoSize.width) + 4, height: 22)

            // 裁剪编辑行：[在此处分割] [剪掉此段] ……… [恢复全程]（统一 13pt 常规按钮，不再用 11pt 小字）
            let editRowY = pad + actionHeight + 10
            let editRowHeight: CGFloat = 28
            var editX = pad
            for button in [splitButton, deleteSegmentButton] {
                let fitted = button.sizeThatFits(NSSize(width: bounds.width, height: editRowHeight))
                let width = max(88, ceil(fitted.width) + 20)
                button.frame = CGRect(x: editX, y: editRowY, width: width, height: editRowHeight)
                editX += width + 10
            }
            let resetFitted = resetButton.sizeThatFits(NSSize(width: bounds.width, height: editRowHeight))
            let resetWidth = max(92, ceil(resetFitted.width) + 20)
            resetButton.frame = CGRect(x: bounds.maxX - pad - resetWidth, y: editRowY,
                                       width: resetWidth, height: editRowHeight)

            // 区间文案（保留区间 + 保留时长）
            let rangeY = editRowY + editRowHeight + rowGap
            spinner.frame = CGRect(x: bounds.maxX - pad - 12, y: rangeY + 3, width: 12, height: 12)
            rangeLabel.frame = CGRect(x: pad, y: rangeY,
                                      width: max(0, spinner.frame.minX - 8 - pad), height: 18)

            // 裁剪条（拖动把手 / 点轨道定位）
            let trimBarY = rangeY + 18 + rowGap
            trimBar.frame = CGRect(x: pad, y: trimBarY, width: bounds.width - pad * 2, height: 36)

            // 操作说明（两行内讲清：拖把手、点或拖进度条定位、分割 / 剪掉此段）
            let hintY = trimBar.frame.maxY + rowGap
            hintLabel.frame = CGRect(x: pad, y: hintY, width: bounds.width - pad * 2, height: 32)

            // 播放行：[▶ 播放] [00:03.0 / 00:12.3] ……… [时长 · 尺寸 · 文件大小]
            let playY = hintY + 32 + rowGap
            playButton.frame = CGRect(x: pad, y: playY, width: 104, height: actionHeight)
            timeLabel.frame = CGRect(x: playButton.frame.maxX + 10, y: playY, width: 150, height: actionHeight)
            summaryLabel.frame = CGRect(x: timeLabel.frame.maxX + 8, y: playY,
                                        width: max(0, bounds.maxX - pad - timeLabel.frame.maxX - 8),
                                        height: actionHeight)

            // 画面（占满上方剩余空间）
            let videoY = playY + actionHeight + rowGap
            let contentFrame = CGRect(x: pad, y: videoY, width: bounds.width - pad * 2,
                                      height: max(0, bounds.height - videoY - pad))
            videoView.frame = contentFrame
            imageView.frame = contentFrame

            addSubview(videoView)
            addSubview(imageView)
            addSubview(playButton)
            addSubview(timeLabel)
            addSubview(summaryLabel)
            addSubview(hintLabel)
            addSubview(trimBar)
            addSubview(rangeLabel)
            addSubview(spinner)
            addSubview(resetButton)
            addSubview(splitButton)
            addSubview(deleteSegmentButton)
            addSubview(autoPlayCheckbox)
            addSubview(saveButton)
            addSubview(discardButton)
            wireKeyViewLoop()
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
            if event.keyCode == 49 {   // Space：暂停 / 继续预览
                onTogglePlayback?()
                return
            }
            if event.keyCode == 48 {   // Tab / Shift+Tab
                if event.modifierFlags.contains(.shift) {
                    window?.selectPreviousKeyView(self)
                } else {
                    window?.selectNextKeyView(self)
                }
                return
            }
            super.keyDown(with: event)
        }

        override var acceptsFirstResponder: Bool { true }

        @objc private func didClickPlayPause() {
            onTogglePlayback?()
        }

        @objc private func didClickAutoPlay() {
            onAutoPlayToggled?(autoPlayCheckbox.state == .on)
        }

        @objc private func didClickSave() {
            onSave?()
        }

        @objc private func didClickDiscard() {
            onDiscard?()
        }

        @objc private func didClickReset() {
            onResetTrim?()
        }

        /// 在播放头处把当前保留段切成两段（播放中按钮是禁用的；暂停后按当前位置切）
        @objc private func didClickSplit() {
            guard !isBusy, !isPlaying,
                  let time = playheadTime,
                  let updated = trim.splitting(at: time, totalDuration: duration) else {
                NSSound.beep()
                return
            }
            self.trim = updated
            trimBar.configure(trim: updated, duration: duration)
            refreshRangeLabel()
            updateEditButtons()
            onTrimCommitted?(updated)
        }

        /// 剪掉播放头所在的保留段（其余段自动接起来）
        @objc private func didClickDeleteSegment() {
            guard !isBusy, !isPlaying,
                  let time = playheadTime,
                  let updated = trim.removingSegment(containing: time, totalDuration: duration) else {
                NSSound.beep()
                return
            }
            self.trim = updated
            trimBar.configure(trim: updated, duration: duration)
            refreshRangeLabel()
            updateEditButtons()
            onTrimCommitted?(updated)
        }
    }

    /// 多段裁剪条：整条 = 原片全长，每段高亮的是「保留」区间，每段的起止各有一个把手。
    /// 相邻两段的把手贴在一起时（刚分割开），往左拖收左段终点、往右拖收右段起点，直接拉出剪掉的空隙。
    /// 拖动结果交给 `RecordingTrim` 算（夹取 / 最短时长 / 不越过相邻段都在纯逻辑里，可单测）。
    private final class TrimBarView: NSView {
        var onChange: ((RecordingTrim) -> Void)?
        var onCommit: ((RecordingTrim) -> Void)?
        var onSeek: ((TimeInterval) -> Void)?
        var onTogglePlayback: (() -> Void)?
        var onDiscard: (() -> Void)?

        var isEnabled = true {
            didSet {
                if !isEnabled {
                    draggingHandle = nil
                    isScrubbing = false
                    junctionAlternate = nil
                    hoveredHandle = nil
                    if window?.firstResponder === self { window?.makeFirstResponder(nil) }
                }
                needsDisplay = true
                postAccessibilityLayoutChanged()
            }
        }

        private static let handleWidth = RecordingTrimLayout.handleWidth
        private static let trackHeight = RecordingTrimLayout.trackHeight
        /// 下面 18pt 是轨道和把手，上面 18pt 留给拖动/悬停时的时间气泡
        private static let trackAreaHeight = RecordingTrimLayout.trackAreaHeight
        private static let bubbleHeight = RecordingTrimLayout.bubbleHeight

        private var trim = RecordingTrim(start: 0, end: 0)
        private var duration: TimeInterval = 0
        private var draggingHandle: RecordingTrimHandle?
        /// 正在轨道空白处按住拖动定位：播放头连续跟随鼠标（不是拖把手）
        private var isScrubbing = false
        /// 贴合接缝上的另一侧把手（按下时暂存，按拖动方向决定拖哪一侧）
        private var junctionAlternate: RecordingTrimHandle?
        private var dragOriginX: CGFloat = 0
        /// 当前播放位置（秒）；只在值变化时重画
        var playheadTime: TimeInterval? {
            didSet {
                if playheadTime != oldValue { needsDisplay = true }
            }
        }
        private var hoveredHandle: RecordingTrimHandle?
        /// 键盘焦点落在哪个把手上（Tab 在全部把手间切换，方向键调整它）
        private var focusedHandle: RecordingTrimHandle = .start {
            didSet { if focusedHandle != oldValue { needsDisplay = true } }
        }
        private var hoverTrackingArea: NSTrackingArea?

        /// 当前所有把手（按段顺序：段 0 起点 / 终点、段 1 起点 / 终点……）
        private var handles: [RecordingTrimHandle] {
            (0..<max(1, trim.segments.count)).flatMap {
                [RecordingTrimHandle(segment: $0, edge: .start),
                 RecordingTrimHandle(segment: $0, edge: .end)]
            }
        }

        /// 段数变化（删除 / 归位）后把焦点与拖动状态收回到仍存在的把手上
        private func normalizeFocus() {
            let list = handles
            if !list.contains(focusedHandle) {
                focusedHandle = list.first ?? .start
            }
            if let draggingHandle, !list.contains(draggingHandle) {
                self.draggingHandle = nil
                junctionAlternate = nil
            }
        }

        // MARK: - 无障碍（VoiceOver）

        override func isAccessibilityElement() -> Bool { false }

        override func accessibilityRole() -> NSAccessibility.Role? { .group }

        override func accessibilityLabel() -> String? { AccessibilityLabels.recordingTrimGroup() }

        override func accessibilityHelp() -> String? { AccessibilityLabels.recordingTrimHelp() }

        override func accessibilityChildren() -> [Any]? {
            let items = AccessibilityItems.recordingTrimItems(trim: trim, duration: duration,
                                                              bounds: bounds, isEnabled: isEnabled)
            return AccessibilityElementFactory.make(items, in: self) { [weak self] action, invocation in
                guard case .recordingTrim(let handle) = action else { return }
                let step = invocation == .decrement ? -RecordingTrim.nudgeStep : RecordingTrim.nudgeStep
                _ = self?.adjustTrim(handle, by: step)
            }
        }

        /// 键盘 / VoiceOver 共用的微调（写入和拖动同一份 `RecordingTrim.nudging`）
        func adjustTrim(_ handle: RecordingTrimHandle, by delta: TimeInterval) -> Bool {
            guard isEnabled else { return false }
            let updated = trim.nudging(handle, by: delta, totalDuration: duration)
            guard updated != trim else { return false }
            trim = updated
            normalizeFocus()
            needsDisplay = true
            onChange?(trim)
            onCommit?(trim)
            postAccessibilityLayoutChanged()
            return true
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            rebuildHoverTrackingArea(&hoverTrackingArea, mouseMoved: true, alwaysActive: false)
        }

        override func mouseMoved(with event: NSEvent) {
            let handle = nearestHandle(toX: convert(event.locationInWindow, from: nil).x)
            if hoveredHandle != handle {
                hoveredHandle = handle
                needsDisplay = true
            }
        }

        override func mouseExited(with event: NSEvent) {
            if hoveredHandle != nil {
                hoveredHandle = nil
                needsDisplay = true
            }
        }

        /// 离鼠标最近的把手（超过把手宽度 + 4pt 不算悬停）
        private func nearestHandle(toX pointX: CGFloat) -> RecordingTrimHandle? {
            var best: RecordingTrimHandle?
            var bestDistance = CGFloat.greatestFiniteMagnitude
            for handle in handles {
                let distance = abs(pointX - x(for: trim.time(for: handle)))
                if distance < bestDistance {
                    bestDistance = distance
                    best = handle
                }
            }
            return bestDistance <= Self.handleWidth / 2 + 4 ? best : nil
        }

        /// 贴在同一接缝上的另一侧把手（相邻两段首尾相接时）
        private func coincidentAlternate(for handle: RecordingTrimHandle) -> RecordingTrimHandle? {
            let segments = trim.segments
            guard segments.indices.contains(handle.segment) else { return nil }
            if handle.edge == .end, handle.segment + 1 < segments.count,
               abs(segments[handle.segment + 1].start - segments[handle.segment].end) <= RecordingTrim.tolerance {
                return RecordingTrimHandle(segment: handle.segment + 1, edge: .start)
            }
            if handle.edge == .start, handle.segment > 0,
               abs(segments[handle.segment].start - segments[handle.segment - 1].end) <= RecordingTrim.tolerance {
                return RecordingTrimHandle(segment: handle.segment - 1, edge: .end)
            }
            return nil
        }

        func configure(trim: RecordingTrim, duration: TimeInterval) {
            self.trim = trim
            self.duration = max(0, duration)
            normalizeFocus()
            needsDisplay = true
            postAccessibilityLayoutChanged()
        }

        private func x(for time: TimeInterval) -> CGFloat {
            RecordingTrimLayout.handleCenterX(fraction: trim.fraction(of: time, totalDuration: duration),
                                              width: bounds.width)
        }

        private func fraction(atX x: CGFloat) -> Double {
            let usable = max(0, bounds.width - Self.handleWidth)
            guard usable > 0, duration > 0 else { return 0 }
            return Double(min(max((x - Self.handleWidth / 2) / usable, 0), 1))
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            let palette = PanelStyle.currentPalette
            let highContrast = palette.options.increaseContrast
            let midY = Self.trackAreaHeight / 2
            let trackRect = CGRect(x: Self.handleWidth / 2, y: midY - Self.trackHeight / 2,
                                   width: max(0, bounds.width - Self.handleWidth),
                                   height: highContrast ? Self.trackHeight + 1 : Self.trackHeight)
            // 全片底的细条（未选中的部分）；Increase Contrast 时用更实的灰
            if highContrast {
                NSColor.labelColor.withAlphaComponent(0.38).setFill()
            } else {
                NSColor.quaternaryLabelColor.setFill()
            }
            context.addPath(CGPath(roundedRect: trackRect, cornerWidth: Self.trackHeight / 2,
                                   cornerHeight: Self.trackHeight / 2, transform: nil))
            context.fillPath()

            // 各保留段（高亮）；段与段之间留出的就是剪掉的空隙
            let accent = isEnabled ? NSColor.controlAccentColor : NSColor.disabledControlTextColor
            context.setFillColor(accent.withAlphaComponent(highContrast ? 1.0 : 0.9).cgColor)
            for segment in trim.segments {
                let startX = x(for: segment.start)
                let endX = x(for: segment.end)
                let selectedRect = CGRect(x: startX, y: trackRect.minY, width: max(0, endX - startX),
                                          height: trackRect.height)
                context.addPath(CGPath(roundedRect: selectedRect, cornerWidth: Self.trackHeight / 2,
                                       cornerHeight: Self.trackHeight / 2, transform: nil))
                context.fillPath()
            }

            // 播放头所在的那一段描个白边：「剪掉此段」剪的就是它，一眼能看出「此段」是哪段
            if let playheadTime, duration > 0,
               let current = trim.segments.first(where: {
                   playheadTime >= $0.start - RecordingTrim.tolerance && playheadTime <= $0.end + RecordingTrim.tolerance
               }) {
                let startX = x(for: current.start)
                let endX = x(for: current.end)
                let outline = NSBezierPath(roundedRect: CGRect(x: startX, y: trackRect.minY - 1,
                                                               width: max(0, endX - startX),
                                                               height: trackRect.height + 2),
                                           xRadius: (trackRect.height + 2) / 2,
                                           yRadius: (trackRect.height + 2) / 2)
                NSColor.white.withAlphaComponent(highContrast ? 0.95 : 0.7).setStroke()
                outline.lineWidth = 1.5
                outline.stroke()
            }

            // 播放头：细竖线（白线配深描边，在浅色/高亮区间上都看得清）。
            // 平时画在把手下面（别挡住把手）；按住轨道拖动定位（isScrubbing）时改画在把手上面，
            // 免得播放头扫过把手被盖住、看不出当前拖的是哪一条
            let drawPlayheadLine: () -> Void = { [self] in
                guard let playheadTime, duration > 0 else { return }
                let fraction = trim.fraction(of: playheadTime, totalDuration: duration)
                let px = RecordingTrimLayout.handleCenterX(fraction: fraction, width: bounds.width)
                let line = NSBezierPath()
                line.move(to: CGPoint(x: px, y: 1))
                line.line(to: CGPoint(x: px, y: Self.trackAreaHeight - 1))
                line.lineWidth = 3
                NSColor(calibratedWhite: 0, alpha: 0.35).setStroke()
                line.stroke()
                line.lineWidth = highContrast ? 2.5 : 1.5
                NSColor.white.setStroke()
                line.stroke()
            }
            if !isScrubbing {
                drawPlayheadLine()
            }

            // 各段起止把手（悬停 / 拖动 / 键盘焦点提亮 + 白描边）；当前操作的把手最后画，叠在贴合的把手上层
            let isFirstResponder = window?.firstResponder === self && isEnabled
            let topHandle = draggingHandle ?? hoveredHandle ?? focusedHandle
            var drawOrder = handles.filter { $0 != topHandle }
            if handles.contains(topHandle) { drawOrder.append(topHandle) }
            for handle in drawOrder {
                let handleX = x(for: trim.time(for: handle))
                let active = isEnabled && (draggingHandle == handle || hoveredHandle == handle || focusedHandle == handle)
                let handleRect = CGRect(x: handleX - Self.handleWidth / 2, y: 0,
                                        width: Self.handleWidth, height: Self.trackAreaHeight)
                let fill = active ? (accent.blended(withFraction: 0.22, of: .white) ?? accent) : accent
                context.setFillColor(fill.cgColor)
                context.addPath(CGPath(roundedRect: handleRect, cornerWidth: 4, cornerHeight: 4, transform: nil))
                context.fillPath()
                if active {
                    context.setStrokeColor(NSColor.white.withAlphaComponent(0.55).cgColor)
                    context.setLineWidth(highContrast ? 1.5 : 1)
                    context.stroke(handleRect.insetBy(dx: 0.5, dy: 0.5))
                }
                // 把手中间的竖线（提示可拖）
                let grip = CGRect(x: handleRect.midX - 0.5, y: midY - 5, width: 1, height: 10)
                context.setFillColor(NSColor.white.withAlphaComponent(0.85).cgColor)
                context.fill(grip)
                if isFirstResponder, handle == focusedHandle {
                    drawAccessibilityFocusRing(in: handleRect, cornerRadius: 4, palette: palette)
                }
            }
            if isScrubbing {
                drawPlayheadLine()
            }

            // 时间气泡：拖动或悬停把手时显示该端时间；轨道拖动定位时显示播放头当前时间
            if isEnabled, isScrubbing, draggingHandle == nil, hoveredHandle == nil,
               let playheadTime, duration > 0 {
                drawTimeBubble(atX: x(for: playheadTime), time: playheadTime, highContrast: highContrast)
            } else if isEnabled, let activeHandle = draggingHandle ?? hoveredHandle {
                let time = trim.time(for: activeHandle)
                drawTimeBubble(atX: x(for: time), time: time, highContrast: highContrast)
            }
        }

        /// 时间气泡：贴在给定 X 上方，显示该时刻（把手悬停 / 拖动或轨道滚动定位共用）
        private func drawTimeBubble(atX handleX: CGFloat, time: TimeInterval, highContrast: Bool) {
            let text = RecordingTrim.formatTime(time)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.labelColor
            ]
            let textSize = (text as NSString).size(withAttributes: attrs)
            let bubbleWidth = ceil(textSize.width) + 12
            let bubbleX = min(max(handleX - bubbleWidth / 2, 0), max(bounds.width - bubbleWidth, 0))
            let bubbleRect = CGRect(x: bubbleX, y: Self.trackAreaHeight + 2,
                                    width: bubbleWidth, height: Self.bubbleHeight)
            let bubblePath = NSBezierPath(roundedRect: bubbleRect, xRadius: 4, yRadius: 4)
            NSColor.controlBackgroundColor.setFill()
            bubblePath.fill()
            if highContrast {
                NSColor.labelColor.withAlphaComponent(0.6).setStroke()
            } else {
                NSColor.separatorColor.setStroke()
            }
            bubblePath.lineWidth = highContrast ? 1.5 : 1
            bubblePath.stroke()
            (text as NSString).draw(at: CGPoint(x: bubbleRect.midX - textSize.width / 2,
                                                y: bubbleRect.midY - textSize.height / 2),
                                    withAttributes: attrs)
        }

        override func mouseDown(with event: NSEvent) {
            guard isEnabled else { return }
            let pointX = convert(event.locationInWindow, from: nil).x
            // 点在把手上（含 4pt 缓冲）→ 拖动；点在轨道空白 → 预览播放头跳到该时刻
            if let handle = nearestHandle(toX: pointX) {
                window?.makeFirstResponder(self)
                focusedHandle = handle
                draggingHandle = handle
                hoveredHandle = handle
                dragOriginX = pointX
                junctionAlternate = coincidentAlternate(for: handle)
                needsDisplay = true
                drag(toX: pointX)
            } else if duration > 0 {
                // 点在轨道空白 → 按下即定位，按住拖动时播放头连续跟着鼠标走（不改播放状态）
                isScrubbing = true
                needsDisplay = true
                onSeek?(fraction(atX: pointX) * duration)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            let pointX = convert(event.locationInWindow, from: nil).x
            if isScrubbing {
                guard isEnabled, duration > 0 else { return }
                onSeek?(fraction(atX: pointX) * duration)
                return
            }
            guard isEnabled, let current = draggingHandle else { return }
            // 贴合接缝：往右拖改拖右段起点（剪掉右段开头），往左拖改拖左段终点（剪掉左段结尾）
            if let alternate = junctionAlternate {
                let draggingRightSegment = current.edge == .end && alternate.edge == .start
                let movedRight = pointX > dragOriginX + 1
                let movedLeft = pointX < dragOriginX - 1
                if (draggingRightSegment && movedRight) || (!draggingRightSegment && movedLeft) {
                    draggingHandle = alternate
                    focusedHandle = alternate
                    junctionAlternate = nil
                }
            }
            drag(toX: pointX)
        }

        override func mouseUp(with event: NSEvent) {
            if isScrubbing {
                isScrubbing = false
                needsDisplay = true
                return
            }
            guard draggingHandle != nil else { return }
            draggingHandle = nil
            junctionAlternate = nil
            needsDisplay = true
            onCommit?(trim)
        }

        private func drag(toX pointX: CGFloat) {
            guard let handle = draggingHandle else { return }
            let updated = trim.dragging(handle, toFraction: fraction(atX: pointX), totalDuration: duration)
            guard updated != trim else { return }
            trim = updated
            needsDisplay = true
            onChange?(trim)
        }

        // MARK: - 键盘（焦点在裁剪条上时）

        override var acceptsFirstResponder: Bool { isEnabled }

        override func becomeFirstResponder() -> Bool {
            needsDisplay = true
            return isEnabled
        }

        override func resignFirstResponder() -> Bool {
            needsDisplay = true
            return true
        }

        override func cancelOperation(_ sender: Any?) {
            onDiscard?()
        }

        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 48:   // Tab：在各段起点 / 终点间依次切换 → 离开到下一个控件；Shift+Tab 反向
                let list = handles
                let index = list.firstIndex(of: focusedHandle) ?? (event.modifierFlags.contains(.shift) ? 0 : list.count)
                if event.modifierFlags.contains(.shift) {
                    if index > 0, index <= list.count {
                        focusedHandle = list[index - 1]
                    } else {
                        window?.selectPreviousKeyView(self)
                    }
                } else if index + 1 < list.count {
                    focusedHandle = list[index + 1]
                } else {
                    window?.selectNextKeyView(self)
                }
            case 123:  // ← 微调当前把手
                let step = event.modifierFlags.contains(.shift) ? RecordingTrim.coarseNudgeStep : RecordingTrim.nudgeStep
                _ = adjustTrim(focusedHandle, by: -step)
            case 124:  // →
                let step = event.modifierFlags.contains(.shift) ? RecordingTrim.coarseNudgeStep : RecordingTrim.nudgeStep
                _ = adjustTrim(focusedHandle, by: step)
            case 126:  // ↑ 切到上一个把手
                moveFocus(by: -1)
            case 125:  // ↓ 切到下一个把手
                moveFocus(by: 1)
            case 49:   // 空格：暂停 / 继续预览
                onTogglePlayback?()
            case 53:   // Esc 丢弃
                onDiscard?()
            default:
                super.keyDown(with: event)
            }
        }

        /// 键盘焦点挪到相邻把手（夹在第一个 / 最后一个）
        private func moveFocus(by offset: Int) {
            let list = handles
            guard !list.isEmpty else { return }
            let current = list.firstIndex(of: focusedHandle) ?? 0
            let next = min(max(current + offset, 0), list.count - 1)
            focusedHandle = list[next]
        }

        override func resetCursorRects() {
            super.resetCursorRects()
            guard isEnabled else { return }
            addCursorRect(bounds, cursor: .resizeLeftRight)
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
            syncPlayerLayerMetrics()
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func attach(_ player: AVPlayer?) {
            playerLayer.player = player
            if player != nil { syncPlayerLayerMetrics() }
        }

        override func layout() {
            super.layout()
            syncPlayerLayerMetrics()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            syncPlayerLayerMetrics()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncPlayerLayerMetrics()
        }

        /// AVPlayerLayer 手动子层不会跟着 NSView frame 自动变：每次 frame / 窗口 / 附着变化都同步尺寸与 Retina 缩放
        private func syncPlayerLayerMetrics() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if playerLayer.frame != bounds {
                playerLayer.frame = bounds
            }
            if let scale = window?.backingScaleFactor, playerLayer.contentsScale != scale {
                playerLayer.contentsScale = scale
            }
            CATransaction.commit()
        }
    }
}


/// GIF 流式预览播放器：按 ImageIO 逐帧解码（缩到 maxPixelSize 供预览），只保留当前帧；
/// 支持多段保留区间循环（setTrim）、暂停/继续（togglePause）、点击跳转（seek），不再用 NSImage(contentsOf:) 整段加载。
private final class GIFPreviewPlayer {
    var onFrame: ((CGImage?) -> Void)?
    /// 当前播放位置（秒）：给裁剪条播放头 / 分割按钮用
    var onTime: ((TimeInterval) -> Void)?

    private let source: CGImageSource
    private let maxPixelSize: Int
    private let timings: [(index: Int, start: TimeInterval, end: TimeInterval)]
    private let totalDuration: TimeInterval
    private var trim: RecordingTrim
    private var currentTime: TimeInterval = 0
    private var currentIndex = -1
    private var timer: Timer?
    private var isActive = false
    private var isPaused = false
    private var isSuspended = false

    init?(url: URL, maxPixelSize: Int = 960, trim: RecordingTrim) {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        var timings: [(index: Int, start: TimeInterval, end: TimeInterval)] = []
        var cursor = 0.0
        for index in 0..<count {
            let delay = Self.frameDelay(of: source, index: index)
            timings.append((index, cursor, cursor + delay))
            cursor += delay
        }
        guard cursor > 0 else { return nil }
        self.source = source
        self.maxPixelSize = max(64, maxPixelSize)
        self.timings = timings
        self.totalDuration = cursor
        self.trim = trim.clamped(to: cursor)
        self.currentTime = self.trim.start
    }

    /// 打开预览先停在第一帧（不自动播放）；之后点「播放」/ 空格才走 timer
    func prepare() {
        guard !isActive else { return }
        isActive = true
        isPaused = true
        isSuspended = false
        currentTime = trim.start
        currentIndex = -1
        showFrame(at: currentTime)
    }

    /// 开始 / 继续播放（已定位过就从当前位置接着播；首次从保留区间开头播）
    func play() {
        if !isActive {
            isActive = true
            currentTime = trim.start
            currentIndex = -1
        }
        isPaused = false
        isSuspended = false
        schedule()
    }

    func pause() {
        guard isActive else { return }
        isPaused = true
        timer?.invalidate()
        timer = nil
    }

    func stop() {
        isActive = false
        isPaused = false
        isSuspended = false
        timer?.invalidate()
        timer = nil
        currentIndex = -1
        onFrame?(nil)
    }

    func togglePause() {
        guard isActive, !isSuspended else { return }
        if isPaused {
            play()
        } else {
            pause()
        }
    }

    /// 导出裁剪中暂停预览，失败恢复时接着播（不改变用户手动暂停状态）
    func setSuspended(_ suspended: Bool) {
        guard isSuspended != suspended else { return }
        isSuspended = suspended
        if suspended {
            timer?.invalidate()
            timer = nil
        } else if isActive, !isPaused {
            schedule()
        }
    }

    /// 保留段变了：播放头若落到被剪掉的空隙里就挪到下一段开头，继续播（即使暂停也先显示当前帧）
    func setTrim(_ newTrim: RecordingTrim) {
        trim = newTrim.clamped(to: totalDuration)
        if let jump = trim.playbackJump(from: currentTime, totalDuration: totalDuration) {
            currentTime = jump
            currentIndex = -1
        }
        timer?.invalidate()
        timer = nil
        guard isActive else { return }
        showFrame(at: currentTime)
        if !isPaused, !isSuspended {
            scheduleTimer()
        }
    }

    func seek(to time: TimeInterval) {
        let target = trim.nearestKeptTime(to: time, totalDuration: totalDuration)
        currentTime = target
        currentIndex = -1
        timer?.invalidate()
        timer = nil
        guard isActive else { return }
        showFrame(at: currentTime)
        if !isPaused, !isSuspended {
            scheduleTimer()
        }
    }

    private func schedule() {
        guard isActive, !isPaused, !isSuspended else { return }
        if let jump = trim.playbackJump(from: currentTime, totalDuration: totalDuration) {
            currentTime = jump
            currentIndex = -1
        }
        showFrame(at: currentTime)
        scheduleTimer()
    }

    private func scheduleTimer() {
        timer?.invalidate()
        timer = nil
        guard let timing = timing(at: currentTime) else { return }
        let keptEnd = trim.keptEnd(for: currentTime) ?? totalDuration
        let frameEnd = min(timing.end, keptEnd)
        let wait = max(0.01, frameEnd - currentTime)
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        timer = nil
        guard isActive, !isPaused, !isSuspended else { return }
        guard let timing = timing(at: currentTime) else { return }
        let keptEnd = trim.keptEnd(for: currentTime) ?? totalDuration
        currentTime = min(timing.end, keptEnd)
        if let jump = trim.playbackJump(from: currentTime, totalDuration: totalDuration) {
            currentTime = jump
            currentIndex = -1
        }
        schedule()
    }

    private func showFrame(at time: TimeInterval) {
        onTime?(currentTime)
        guard let timing = timing(at: time) else { return }
        guard timing.index != currentIndex else { return }
        currentIndex = timing.index
        if let image = frameImage(at: timing.index) {
            onFrame?(image)
        }
    }

    private func timing(at time: TimeInterval) -> (index: Int, start: TimeInterval, end: TimeInterval)? {
        if let match = timings.first(where: { time >= $0.start && time < $0.end - 0.0005 }) {
            return match
        }
        return timings.last(where: { time >= $0.start }) ?? timings.first
    }

    /// 解一帧并缩到预览尺寸（原图帧在函数结束即释放，只留当前显示的小帧）
    private func frameImage(at index: Int) -> CGImage? {
        guard let full = CGImageSourceCreateImageAtIndex(source, index, nil) else { return nil }
        let width = full.width
        let height = full.height
        let maxSide = max(width, height)
        guard maxSide > maxPixelSize, maxSide > 0 else { return full }
        let scale = Double(maxPixelSize) / Double(maxSide)
        let outW = max(1, Int((Double(width) * scale).rounded()))
        let outH = max(1, Int((Double(height) * scale).rounded()))
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: outW, height: outH,
                                  bitsPerComponent: 8, bytesPerRow: outW * 4, space: space,
                                  bitmapInfo: bitmapInfo) else { return full }
        ctx.interpolationQuality = .medium
        ctx.draw(full, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        return ctx.makeImage() ?? full
    }

    private static func frameDelay(of source: CGImageSource, index: Int) -> TimeInterval {
        // GIF 看 GIF 字典、HEIC 图像序列看 HEICS 字典（两套键名不同，逐个认）
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any] else { return 0.1 }
        let dictionaries: [(String, String, String)] = [
            (kCGImagePropertyGIFDictionary as String, kCGImagePropertyGIFUnclampedDelayTime as String, kCGImagePropertyGIFDelayTime as String),
            (kCGImagePropertyHEICSDictionary as String, kCGImagePropertyHEICSUnclampedDelayTime as String, kCGImagePropertyHEICSDelayTime as String)
        ]
        for (dictionaryKey, unclampedKey, clampedKey) in dictionaries {
            guard let frame = properties[dictionaryKey] as? [String: Any] else { continue }
            let unclamped = (frame[unclampedKey] as? NSNumber)?.doubleValue
            let clamped = (frame[clampedKey] as? NSNumber)?.doubleValue
            if let delay = unclamped ?? clamped, delay > 0 { return delay }
        }
        return 0.1
    }
}
