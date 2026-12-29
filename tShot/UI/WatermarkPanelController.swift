import Cocoa
import UniformTypeIdentifiers

/// 水印配置面板（浮窗，层级在截图遮罩之上）：开关 / 水印库 / 编辑区。手动 frame 排版（与仓库其余浮窗一致）。
///
/// 交互约定：
/// - 「为当前图片加水印」开关：开 → 预填上次用过的配置（没有就用默认），关 → `watermark = nil`；
/// - 编辑区任何改动立刻反映到画布预览（`onChange(watermark, continuous)`），
///   拖滑块时 `continuous = true`（视图先不记历史，松手 / 关面板时提交一次）；
/// - 水印库：点条目 = 应用该条目（预览 + 提交一步，可撤销）；「存为库条目…」/「删除条目」；
/// - 关掉面板（红叉 / Esc / 完成）不留半截状态：连续编辑在这里收尾提交，面板状态一并清掉。
final class WatermarkPanelController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, NSMenuDelegate {
    /// 水印变化：`(新值, 是否连续编辑中)`
    var onChange: ((Watermark?, Bool) -> Void)?
    /// 面板关闭（视图用它收尾：提交历史、把键盘还给遮罩）
    var onClose: (() -> Void)?

    /// 手动选过的水印库条目（列表里高亮）
    private var selectedEntryID: UUID?
    /// 当前真正应用在图上的水印（nil = 没开开关）
    private var current: Watermark?
    /// 编辑区正在编辑的配置（关掉开关也留着，再打开时还原）
    private var draft: Watermark
    /// 平铺 / 单条各自的参数（切换布局时互相记住，不丢设置）
    private var tileParams: (horizontal: CGFloat, vertical: CGFloat, staggered: Bool)
    private var singleParams: (anchor: WatermarkAnchor, offsetX: CGFloat, offsetY: CGFloat)
    /// 正在把视图状态灌回控件（避免回调再触发一次应用）
    private var isSyncingUI = false

    private let assetStore = WatermarkAssetStore()
    private let library = WatermarkLibrary()

    // MARK: 控件

    private let contentContainer = FlippedContainerView()
    private let enabledCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let libraryScroll = NSScrollView()
    private let libraryDocument = FlippedContainerView()
    private let saveEntryButton = NSButton(title: "", target: nil, action: nil)
    private let deleteEntryButton = NSButton(title: "", target: nil, action: nil)
    private let kindControl = NSSegmentedControl(labels: ["", ""], trackingMode: .selectOne, target: nil, action: nil)
    private let textField = NSTextField()
    private let fontPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let imageButton = NSButton(title: "", target: nil, action: nil)
    private let imageLabel = NSTextField(labelWithString: "")
    private let sizeLabel = NSTextField(labelWithString: "")
    private let sizeSlider = NSSlider()
    private let colorWell = NSColorWell()
    private var presetColorButtons: [NSButton] = []
    private let strokeCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let opacityLabel = NSTextField(labelWithString: "")
    private let opacitySlider = NSSlider()
    private let angleLabel = NSTextField(labelWithString: "")
    private let angleSlider = NSSlider()
    private let placementControl = NSSegmentedControl(labels: ["", ""], trackingMode: .selectOne, target: nil, action: nil)
    private let horizontalSpacingLabel = NSTextField(labelWithString: "")
    private let horizontalSpacingSlider = NSSlider()
    private let verticalSpacingLabel = NSTextField(labelWithString: "")
    private let verticalSpacingSlider = NSSlider()
    private let staggeredCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let anchorGrid = AnchorGridView()
    private let offsetXLabel = NSTextField(labelWithString: "")
    private let offsetXSlider = NSSlider()
    private let offsetYLabel = NSTextField(labelWithString: "")
    private let offsetYSlider = NSSlider()
    private let closeButton = NSButton(title: "", target: nil, action: nil)

    /// 与工具栏同一套预设色（红 / 黄 / 绿 / 蓝 / 白）
    private static let presetColors: [NSColor] = [
        NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1),
        NSColor(srgbRed: 1.00, green: 0.80, blue: 0.00, alpha: 1),
        NSColor(srgbRed: 0.28, green: 0.78, blue: 0.42, alpha: 1),
        NSColor(srgbRed: 0.10, green: 0.56, blue: 1.00, alpha: 1),
        NSColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 1)
    ]

    private static let panelWidth: CGFloat = 372
    private static let inset: CGFloat = 14
    private static let rowGap: CGFloat = 8
    private static let sliderWidth: CGFloat = 196
    private static let labelWidth: CGFloat = 96
    private static let valueLabelWidth: CGFloat = 86

    // MARK: 行描述（手动排版）

    private enum RowGroup {
        case always      // 一直显示
        case text        // 文字水印专属
        case image       // 图片水印专属
        case tile        // 平铺专属
        case single      // 单条专属
    }

    private struct Cell {
        let view: NSView
        /// 固定宽度（nil = 用控件自己的 fittingSize 宽度）
        var width: CGFloat?
        var height: CGFloat?
    }

    private struct Row {
        let cells: [Cell]
        let height: CGFloat
        let group: RowGroup
        var spacing: CGFloat = 6
    }

    private var rows: [Row] = []
    /// 水印库列表行（高度随条目数变化）；索引在 buildContent 里记下
    private var libraryRowIndex = 0

    // MARK: - 初始化

    init(watermark: Watermark?) {
        current = watermark
        draft = watermark ?? WatermarkPreferencesStore.load() ?? Watermark.default
        switch draft.placement {
        case .tile(let horizontal, let vertical, let staggered):
            tileParams = (horizontal, vertical, staggered)
            singleParams = (WatermarkAnchor.bottomRight, 0, 0)
        case .single(let anchor, let offsetX, let offsetY):
            tileParams = (Watermark.defaultSpacingPercent, Watermark.defaultSpacingPercent, false)
            singleParams = (anchor, offsetX, offsetY)
        }
        let panel = WatermarkPanel(contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 560),
                                   styleMask: [.titled, .closable],
                                   backing: .buffered,
                                   defer: false)
        super.init(window: panel)
        panel.title = L10n.t("水印", "Watermark")
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.level = FloatingPanel.aboveMaskLevel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        buildContent()
        syncUIFromDraft()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 显示 / 关闭

    /// 贴着工具栏的水印按钮弹出（放不下就翻到上方 / 夹到屏幕里）
    func present(near anchor: CGRect, in view: NSView) {
        guard let panel = window else { return }
        layoutContent()
        let hostWindow = view.window
        let anchorInWindow = view.convert(anchor, to: nil)
        let anchorOnScreen = hostWindow?.convertToScreen(anchorInWindow) ?? anchor
        let visible = (hostWindow?.screen ?? NSScreen.main)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = panel.frame.size
        var origin = CGPoint(x: anchorOnScreen.midX - size.width / 2,
                             y: anchorOnScreen.minY - size.height - 8)
        if origin.y < visible.minY + 8 {
            origin.y = anchorOnScreen.maxY + 8
        }
        origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        panel.setFrameOrigin(origin)
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        panel.makeKeyAndOrderFront(nil)
    }

    override func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    /// 撤销 / 重做 / 从库里选条目后把值灌回控件（不触发回调）
    func refresh(with watermark: Watermark?) {
        current = watermark
        if let watermark {
            draft = watermark
            switch watermark.placement {
            case .tile(let horizontal, let vertical, let staggered):
                tileParams = (horizontal, vertical, staggered)
            case .single(let anchor, let offsetX, let offsetY):
                singleParams = (anchor, offsetX, offsetY)
            }
        }
        syncUIFromDraft()
    }

    // MARK: - 界面搭建

    private func buildContent() {
        window?.contentView = contentContainer

        // 1) 开关
        enabledCheckbox.title = L10n.t("为当前图片加水印", "Add a watermark to this image")
        enabledCheckbox.target = self
        enabledCheckbox.action = #selector(enabledChanged)
        addRow([Cell(view: enabledCheckbox)], height: 22, group: .always)

        // 2) 水印库
        addSection(L10n.t("水印库", "Watermark Library"))
        libraryScroll.hasVerticalScroller = true
        libraryScroll.drawsBackground = false
        libraryScroll.borderType = .bezelBorder
        libraryScroll.documentView = libraryDocument
        libraryRowIndex = rows.count
        addRow([Cell(view: libraryScroll, width: Self.panelWidth - Self.inset * 2, height: 46)],
               height: 46, group: .always)

        saveEntryButton.title = L10n.t("存为库条目…", "Save to Library…")
        saveEntryButton.target = self
        saveEntryButton.action = #selector(saveEntry)
        saveEntryButton.bezelStyle = .rounded
        deleteEntryButton.title = L10n.t("删除条目", "Delete Entry")
        deleteEntryButton.target = self
        deleteEntryButton.action = #selector(deleteEntry)
        deleteEntryButton.bezelStyle = .rounded
        addRow([Cell(view: saveEntryButton), Cell(view: deleteEntryButton)], height: 24, group: .always)

        // 3) 编辑区
        addSection(L10n.t("编辑", "Edit"))
        kindControl.segmentCount = 2
        kindControl.setLabel(WatermarkKind.text.displayName, forSegment: 0)
        kindControl.setLabel(WatermarkKind.image.displayName, forSegment: 1)
        kindControl.target = self
        kindControl.action = #selector(kindChanged)
        kindControl.selectedSegment = 0
        addRow([Cell(view: makeLabel(L10n.t("类型", "Type"), secondary: true)),
                Cell(view: kindControl)], height: 24, group: .always)

        // 文字：文本 + 字体
        textField.placeholderString = L10n.t("水印文字（可用 {date} / {time}）",
                                            "Watermark text ({date} / {time})")
        textField.delegate = self
        textField.font = NSFont.systemFont(ofSize: 12)
        fontPopUp.controlSize = .small
        fontPopUp.font = NSFont.systemFont(ofSize: 11)
        // 字体列表按需：收起时下拉只显示当前字体一行；展开时才铺常用字体，
        // 完整系统字体在「更多字体…」子菜单第一次展开时才枚举（见 FontCatalog）
        fontPopUp.menu?.autoenablesItems = false
        fontPopUp.menu?.delegate = self
        showCurrentFontInPopUp()
        addRow([Cell(view: textField, width: 190, height: 22), Cell(view: fontPopUp, width: 130, height: 22)],
               height: 24, group: .text)

        // 图片：选择按钮 + 文件名
        imageButton.title = L10n.t("选择图片…", "Choose Image…")
        imageButton.target = self
        imageButton.action = #selector(chooseImage)
        imageButton.bezelStyle = .rounded
        imageLabel.font = NSFont.systemFont(ofSize: 11)
        imageLabel.textColor = .secondaryLabelColor
        imageLabel.lineBreakMode = .byTruncatingMiddle
        addRow([Cell(view: imageButton), Cell(view: imageLabel, width: 190, height: 18)],
               height: 24, group: .image)

        // 尺寸（文字 = 字号 / 图片 = 宽度；都按图片短边百分比）
        sizeLabel.font = NSFont.systemFont(ofSize: 12)
        sizeSlider.target = self
        sizeSlider.action = #selector(sizeChanged)
        sizeSlider.isContinuous = true
        sizeSlider.controlSize = .small
        addRow([Cell(view: sizeLabel, width: Self.valueLabelWidth, height: 18),
                Cell(view: sizeSlider, width: Self.sliderWidth, height: 20)],
               height: 22, group: .always)

        // 颜色：5 个预设圆点 + 系统取色器
        var colorCells: [Cell] = [Cell(view: makeLabel(L10n.t("颜色", "Color"), secondary: true))]
        for (index, color) in Self.presetColors.enumerated() {
            let button = NSButton(title: "", target: self, action: #selector(presetColorClicked(_:)))
            button.tag = index
            button.isBordered = false
            button.image = Self.colorSwatch(color)
            button.imagePosition = .imageOnly
            button.toolTip = L10n.t("水印颜色 %@", "Watermark color %@", "\(index + 1)")
            presetColorButtons.append(button)
            colorCells.append(Cell(view: button, width: 22, height: 22))
        }
        colorWell.target = self
        colorWell.action = #selector(colorWellChanged)
        colorCells.append(Cell(view: colorWell, width: 46, height: 24))
        addRow(colorCells, height: 24, group: .text)

        // 描边
        strokeCheckbox.title = L10n.t("描边（自动反色）", "Outline (auto contrast)")
        strokeCheckbox.target = self
        strokeCheckbox.action = #selector(strokeChanged)
        addRow([Cell(view: strokeCheckbox)], height: 22, group: .text)

        // 透明度 5%–50%
        opacityLabel.font = NSFont.systemFont(ofSize: 12)
        opacitySlider.minValue = Double(Watermark.opacityPercentRange.lowerBound)
        opacitySlider.maxValue = Double(Watermark.opacityPercentRange.upperBound)
        opacitySlider.target = self
        opacitySlider.action = #selector(opacityChanged)
        opacitySlider.isContinuous = true
        opacitySlider.controlSize = .small
        addRow([Cell(view: opacityLabel, width: Self.valueLabelWidth, height: 18),
                Cell(view: opacitySlider, width: Self.sliderWidth, height: 20)],
               height: 22, group: .always)

        // 角度 -90…90
        angleLabel.font = NSFont.systemFont(ofSize: 12)
        angleSlider.minValue = Double(Watermark.angleRange.lowerBound)
        angleSlider.maxValue = Double(Watermark.angleRange.upperBound)
        angleSlider.target = self
        angleSlider.action = #selector(angleChanged)
        angleSlider.isContinuous = true
        angleSlider.controlSize = .small
        addRow([Cell(view: angleLabel, width: Self.valueLabelWidth, height: 18),
                Cell(view: angleSlider, width: Self.sliderWidth, height: 20)],
               height: 22, group: .always)

        // 布局
        placementControl.segmentCount = 2
        placementControl.setLabel(L10n.t("平铺", "Tile"), forSegment: 0)
        placementControl.setLabel(L10n.t("单条", "Single"), forSegment: 1)
        placementControl.target = self
        placementControl.action = #selector(placementChanged)
        placementControl.selectedSegment = 0
        addRow([Cell(view: makeLabel(L10n.t("布局", "Layout"), secondary: true)),
                Cell(view: placementControl)], height: 24, group: .always)

        // 平铺：水平 / 垂直间距 + 交错
        horizontalSpacingLabel.font = NSFont.systemFont(ofSize: 12)
        horizontalSpacingSlider.minValue = Double(Watermark.spacingRange.lowerBound)
        horizontalSpacingSlider.maxValue = Double(Watermark.spacingRange.upperBound)
        horizontalSpacingSlider.target = self
        horizontalSpacingSlider.action = #selector(spacingChanged)
        horizontalSpacingSlider.isContinuous = true
        horizontalSpacingSlider.controlSize = .small
        addRow([Cell(view: horizontalSpacingLabel, width: Self.labelWidth, height: 18),
                Cell(view: horizontalSpacingSlider, width: Self.sliderWidth, height: 20)],
               height: 22, group: .tile)

        verticalSpacingLabel.font = NSFont.systemFont(ofSize: 12)
        verticalSpacingSlider.minValue = Double(Watermark.spacingRange.lowerBound)
        verticalSpacingSlider.maxValue = Double(Watermark.spacingRange.upperBound)
        verticalSpacingSlider.target = self
        verticalSpacingSlider.action = #selector(spacingChanged)
        verticalSpacingSlider.isContinuous = true
        verticalSpacingSlider.controlSize = .small
        staggeredCheckbox.title = L10n.t("交错", "Staggered")
        staggeredCheckbox.target = self
        staggeredCheckbox.action = #selector(staggeredChanged)
        addRow([Cell(view: verticalSpacingLabel, width: Self.labelWidth, height: 18),
                Cell(view: verticalSpacingSlider, width: 130, height: 20),
                Cell(view: staggeredCheckbox)],
               height: 22, group: .tile)

        // 单条：九宫格锚点 + 偏移
        anchorGrid.onSelect = { [weak self] anchor in
            guard let self else { return }
            self.singleParams.anchor = anchor
            self.commitDraft(continuous: false)
            self.syncUIFromDraft()
        }
        addRow([Cell(view: makeLabel(L10n.t("锚点", "Anchor"), secondary: true), height: 18),
                Cell(view: anchorGrid, width: AnchorGridView.size.width, height: AnchorGridView.size.height)],
               height: AnchorGridView.size.height, group: .single)

        offsetXLabel.font = NSFont.systemFont(ofSize: 12)
        offsetXSlider.minValue = Double(Watermark.offsetRange.lowerBound)
        offsetXSlider.maxValue = Double(Watermark.offsetRange.upperBound)
        offsetXSlider.target = self
        offsetXSlider.action = #selector(offsetChanged)
        offsetXSlider.isContinuous = true
        offsetXSlider.controlSize = .small
        addRow([Cell(view: offsetXLabel, width: Self.labelWidth, height: 18),
                Cell(view: offsetXSlider, width: Self.sliderWidth, height: 20)],
               height: 22, group: .single)

        offsetYLabel.font = NSFont.systemFont(ofSize: 12)
        offsetYSlider.minValue = Double(Watermark.offsetRange.lowerBound)
        offsetYSlider.maxValue = Double(Watermark.offsetRange.upperBound)
        offsetYSlider.target = self
        offsetYSlider.action = #selector(offsetChanged)
        offsetYSlider.isContinuous = true
        offsetYSlider.controlSize = .small
        addRow([Cell(view: offsetYLabel, width: Self.labelWidth, height: 18),
                Cell(view: offsetYSlider, width: Self.sliderWidth, height: 20)],
               height: 22, group: .single)

        // 4) 完成（Esc 也是关面板）
        closeButton.title = L10n.t("完成", "Done")
        closeButton.target = self
        closeButton.action = #selector(closePanel)
        closeButton.bezelStyle = .rounded
        closeButton.keyEquivalent = "\u{1b}"
        addRow([Cell(view: closeButton)], height: 26, group: .always)

        for row in rows {
            for cell in row.cells { contentContainer.addSubview(cell.view) }
        }
        layoutContent()
    }

    private func makeLabel(_ text: String, secondary: Bool = false) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = NSFont.systemFont(ofSize: 12, weight: secondary ? .regular : .semibold)
        field.textColor = secondary ? .secondaryLabelColor : .labelColor
        return field
    }

    private func addSection(_ title: String) {
        rows.append(Row(cells: [Cell(view: makeLabel(title))], height: 18, group: .always))
    }

    private func addRow(_ cells: [Cell], height: CGFloat, group: RowGroup, spacing: CGFloat = 6) {
        rows.append(Row(cells: cells, height: height, group: group, spacing: spacing))
    }

    private func isVisible(_ group: RowGroup) -> Bool {
        switch group {
        case .always: return true
        case .text: return draft.kind == .text
        case .image: return draft.kind == .image
        case .tile: return draft.placement.isTile
        case .single: return !draft.placement.isTile
        }
    }

    /// 收起状态下字体下拉只放当前字体这一项（不枚举任何字体列表）
    private func showCurrentFontInPopUp() {
        fontPopUp.removeAllItems()
        fontPopUp.addItem(withTitle: TextBoxRenderer.localizedFamilyName(draft.fontFamily))
        fontPopUp.lastItem?.representedObject = draft.fontFamily
        fontPopUp.selectItem(at: 0)
    }

    // MARK: - NSMenuDelegate（字体下拉按需铺开）

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === fontPopUp.menu else { return }
        // 打开字体下拉时后台预热完整列表（缓存失效时 ~60–120ms 完成；用户移到「更多字体…」时已就绪）
        FontCatalog.prewarmFullList()
        FontCatalog.populateMenu(menu,
                                 currentFamily: draft.fontFamily,
                                 target: self,
                                 action: #selector(pickFontFromMenu(_:)))
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === fontPopUp.menu else { return }
        // 选中项会走 pickFontFromMenu 并刷新；点到「更多字体…」 / 取消没选时也把下拉收回成当前字体一行
        DispatchQueue.main.async { [weak self] in
            self?.showCurrentFontInPopUp()
        }
    }

    @objc private func pickFontFromMenu(_ sender: NSMenuItem) {
        guard let family = sender.representedObject as? String else { return }
        draft.fontFamily = family
        commitDraft(continuous: false)
        showCurrentFontInPopUp()
    }

    // MARK: - 手动排版

    /// 按当前可见行重排内容并调整窗口高度（顶部位置不变）
    private func layoutContent() {
        let width = Self.panelWidth
        var y: CGFloat = 12
        for row in rows {
            let visible = isVisible(row.group)
            let rowHeight = visible ? row.height : 0
            var x: CGFloat = Self.inset
            for cell in row.cells {
                cell.view.isHidden = !visible
                guard visible else { continue }
                let available = width - Self.inset - x
                let measured = cell.view.fittingSize
                let cellWidth = min(max(cell.width ?? measured.width, 1), max(available, 1))
                let cellHeight = min(max(cell.height ?? measured.height, 1), rowHeight)
                cell.view.frame = NSRect(x: x, y: y + (rowHeight - cellHeight) / 2,
                                         width: cellWidth, height: cellHeight)
                x += cellWidth + row.spacing
            }
            if visible { y += rowHeight + Self.rowGap }
        }
        let contentHeight = y + 4
        let size = NSSize(width: width, height: contentHeight)
        contentContainer.frame = NSRect(origin: .zero, size: size)
        if let panel = window, panel.frame.size.height != contentHeight || panel.frame.size.width != width {
            let top = panel.frame.maxY
            panel.setContentSize(size)
            panel.setFrameTopLeftPoint(CGPoint(x: panel.frame.minX, y: top))
        }
    }

    /// 水印库列表行高度（条目多时最多显示 3 行半，其余滚动）
    private func updateLibraryHeight(entryCount: Int) {
        guard rows.indices.contains(libraryRowIndex) else { return }
        let rowHeight = min(max(CGFloat(entryCount) * 30 + 8, 46), 100)
        rows[libraryRowIndex] = Row(cells: [Cell(view: libraryScroll,
                                                  width: Self.panelWidth - Self.inset * 2,
                                                  height: rowHeight)],
                                    height: rowHeight, group: .always)
    }

    /// 重建水印库列表（名称 + 小缩略图；点一行 = 应用该条目）
    private func reloadLibrary() {
        for view in libraryDocument.subviews { view.removeFromSuperview() }
        let entries = library.entries()
        let width = Self.panelWidth - Self.inset * 2 - 4
        updateLibraryHeight(entryCount: entries.count)
        let rowHeight = rows[libraryRowIndex].height
        libraryScroll.frame.size.height = rowHeight
        if entries.isEmpty {
            let empty = makeLabel(L10n.t("还没有水印库条目", "No library entries yet"), secondary: true)
            empty.frame = NSRect(x: 6, y: (rowHeight - 16) / 2, width: width - 12, height: 16)
            libraryDocument.addSubview(empty)
            libraryDocument.frame = NSRect(x: 0, y: 0, width: width, height: rowHeight)
            deleteEntryButton.isEnabled = false
            return
        }
        var y: CGFloat = 4
        for (index, entry) in entries.enumerated() {
            let button = NSButton(title: entry.name, target: self, action: #selector(entryClicked(_:)))
            button.tag = index
            button.setButtonType(.pushOnPushOff)
            button.bezelStyle = .rounded
            button.alignment = .left
            button.font = NSFont.systemFont(ofSize: 11)
            button.image = thumbnail(for: entry)
            button.imagePosition = .imageLeading
            button.imageScaling = .scaleProportionallyDown
            button.state = (entry.id == selectedEntryID) ? .on : .off
            button.frame = NSRect(x: 2, y: y, width: width - 4, height: 26)
            button.toolTip = entry.name
            libraryDocument.addSubview(button)
            y += 30
        }
        libraryDocument.frame = NSRect(x: 0, y: 0, width: width, height: max(y + 4, rowHeight))
        deleteEntryButton.isEnabled = true
    }

    /// 库条目的缩略图：文字条目直接画文字预览，图片条目画资产缩略图
    private func thumbnail(for entry: WatermarkLibraryEntry) -> NSImage {
        let size = NSSize(width: 44, height: 20)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor(calibratedWhite: 0.24, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: 4, yRadius: 4).fill()
        switch entry.watermark.kind {
        case .text:
            let text = WatermarkLayout.singleLine(entry.watermark.text)
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byTruncatingTail
            let attributed = NSAttributedString(
                string: text.isEmpty ? L10n.t("水印", "Watermark") : text,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                    .foregroundColor: NSColor.white,
                    .paragraphStyle: paragraph
                ]
            )
            let height = attributed.size().height
            attributed.draw(in: NSRect(x: 3, y: (size.height - height) / 2, width: size.width - 6, height: height))
        case .image:
            if let cgImage = assetStore.image(for: entry.watermark.assetID) {
                let nsImage = NSImage(cgImage: cgImage, size: .zero)
                nsImage.draw(in: NSRect(x: 4, y: 2, width: size.width - 8, height: size.height - 4),
                             from: .zero, operation: .sourceOver, fraction: 1)
            }
        }
        image.unlockFocus()
        return image
    }

    private static func colorSwatch(_ color: NSColor) -> NSImage {
        let size = NSSize(width: 16, height: 16)
        let image = NSImage(size: size)
        image.lockFocus()
        color.setFill()
        NSBezierPath(ovalIn: NSRect(origin: .zero, size: size)).fill()
        NSColor(calibratedWhite: 0, alpha: 0.35).setStroke()
        let ring = NSBezierPath(ovalIn: NSRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5))
        ring.lineWidth = 1
        ring.stroke()
        image.unlockFocus()
        return image
    }

    // MARK: - 控件 → draft

    /// 控件当前值灌回界面（不触发回调）
    private func syncUIFromDraft() {
        isSyncingUI = true
        defer { isSyncingUI = false }
        enabledCheckbox.state = current == nil ? .off : .on
        kindControl.selectedSegment = draft.kind == .text ? 0 : 1
        textField.stringValue = draft.text
        showCurrentFontInPopUp()
        imageLabel.stringValue = draft.assetID.isEmpty
            ? L10n.t("未选择图片", "No image selected")
            : (assetStore.url(for: draft.assetID)?.lastPathComponent ?? draft.assetID)
        let isText = draft.kind == .text
        let sizeRange = isText ? Watermark.textSizeRange : Watermark.imageSizeRange
        sizeSlider.minValue = Double(sizeRange.lowerBound)
        sizeSlider.maxValue = Double(sizeRange.upperBound)
        sizeSlider.doubleValue = Double(Watermark.clampedSizePercent(draft.sizePercent, kind: draft.kind))
        sizeLabel.stringValue = isText
            ? L10n.t("字号 %@%%", "Size %@%%", Self.percentText(draft.sizePercent))
            : L10n.t("宽度 %@%%", "Width %@%%", Self.percentText(draft.sizePercent))
        colorWell.color = draft.color
        strokeCheckbox.state = draft.stroke ? .on : .off
        opacitySlider.doubleValue = Double(Watermark.opacityPercent(draft.opacity))
        opacityLabel.stringValue = L10n.t("透明度 %@%%", "Opacity %@%%", "\(Watermark.opacityPercent(draft.opacity))")
        angleSlider.doubleValue = Double(Watermark.clampedAngle(draft.angle))
        angleLabel.stringValue = L10n.t("角度 %@°", "Angle %@°", "\(Int(Watermark.clampedAngle(draft.angle).rounded()))")
        placementControl.selectedSegment = draft.placement.isTile ? 0 : 1
        horizontalSpacingSlider.doubleValue = Double(tileParams.horizontal)
        horizontalSpacingLabel.stringValue = L10n.t("水平间距 %@%%", "Spacing X %@%%",
                                                    Self.percentText(tileParams.horizontal))
        verticalSpacingSlider.doubleValue = Double(tileParams.vertical)
        verticalSpacingLabel.stringValue = L10n.t("垂直间距 %@%%", "Spacing Y %@%%",
                                                  Self.percentText(tileParams.vertical))
        staggeredCheckbox.state = tileParams.staggered ? .on : .off
        anchorGrid.select(singleParams.anchor)
        offsetXSlider.doubleValue = Double(singleParams.offsetX)
        offsetXLabel.stringValue = L10n.t("X 偏移 %@%%", "Offset X %@%%", Self.percentText(singleParams.offsetX))
        offsetYSlider.doubleValue = Double(singleParams.offsetY)
        offsetYLabel.stringValue = L10n.t("Y 偏移 %@%%", "Offset Y %@%%", Self.percentText(singleParams.offsetY))
        reloadLibrary()
        layoutContent()
    }

    private static func percentText(_ value: CGFloat) -> String {
        let rounded = (value * 10).rounded() / 10
        if rounded == rounded.rounded() { return "\(Int(rounded))" }
        return String(format: "%.1f", rounded)
    }

    /// 把 draft 组装成完整水印（平铺 / 单条参数从这里合进去）
    private func composedDraft() -> Watermark {
        var watermark = draft
        watermark.placement = draft.placement.isTile
            ? .tile(horizontalSpacing: tileParams.horizontal, verticalSpacing: tileParams.vertical,
                    staggered: tileParams.staggered)
            : .single(anchor: singleParams.anchor, offsetX: singleParams.offsetX, offsetY: singleParams.offsetY)
        return watermark
    }

    /// 编辑区改动 → 立刻应用到当前图（拖滑块时先不记历史）
    private func commitDraft(continuous: Bool) {
        guard !isSyncingUI else { return }
        let watermark = composedDraft()
        draft = watermark
        current = watermark
        enabledCheckbox.state = .on
        onChange?(watermark, continuous)
    }

    /// 这次动作是不是「滑块还在拖」：拖的时候先不记历史，松手再提交一次
    private var isContinuousEvent: Bool {
        guard let event = NSApp.currentEvent else { return false }
        switch event.type {
        case .leftMouseDown, .leftMouseDragged:
            return true
        default:
            return false
        }
    }

    // MARK: - 动作

    @objc private func enabledChanged() {
        if enabledCheckbox.state == .on {
            // 开：用编辑区这一套（打开面板时已预填「上次用过的」或默认配置，编辑过程中一直跟着改）
            current = composedDraft()
            commitDraft(continuous: false)
            syncUIFromDraft()
        } else {
            current = nil
            onChange?(nil, false)
        }
    }

    @objc private func closePanel() {
        close()
    }

    @objc private func kindChanged() {
        draft.kind = kindControl.selectedSegment == 1 ? .image : .text
        draft.sizePercent = draft.kind == .text
            ? Watermark.defaultTextSizePercent
            : Watermark.defaultImageSizePercent
        commitDraft(continuous: false)
        syncUIFromDraft()
        if draft.kind == .image, draft.assetID.isEmpty {
            chooseImage()
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard !isSyncingUI else { return }
        draft.text = textField.stringValue
        commitDraft(continuous: false)
    }

    @objc private func chooseImage() {
        let panel = NSOpenPanel()
        panel.title = L10n.t("选择水印图片", "Choose a watermark image")
        panel.prompt = L10n.t("选择", "Choose")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.image]
        // 水印面板本身在 aboveMaskLevel（screenSaver + 1）：它弹出的模态框必须再高一档（overlayLevel，
        // screenSaver + 2），否则同层级被压在面板后面——用户看不见弹窗，但模态会话仍吞掉回车。
        panel.level = AlertPresentation.overlayLevel
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let assetID = assetStore.importFile(at: url) else {
            let alert = NSAlert()
            alert.messageText = L10n.t("导入失败", "Import failed")
            alert.informativeText = L10n.t("这张图片无法读取，换一张试试。",
                                           "This image couldn't be read. Try another one.")
            alert.window.level = AlertPresentation.overlayLevel
            alert.runModal()
            return
        }
        draft.kind = .image
        draft.assetID = assetID
        if draft.sizePercent < Watermark.imageSizeRange.lowerBound {
            draft.sizePercent = Watermark.defaultImageSizePercent
        }
        commitDraft(continuous: false)
        syncUIFromDraft()
    }

    @objc private func sizeChanged() {
        draft.sizePercent = Watermark.clampedSizePercent(CGFloat(sizeSlider.doubleValue), kind: draft.kind)
        sizeLabel.stringValue = draft.kind == .text
            ? L10n.t("字号 %@%%", "Size %@%%", Self.percentText(draft.sizePercent))
            : L10n.t("宽度 %@%%", "Width %@%%", Self.percentText(draft.sizePercent))
        commitDraft(continuous: isContinuousEvent)
    }

    @objc private func presetColorClicked(_ sender: NSButton) {
        guard Self.presetColors.indices.contains(sender.tag) else { return }
        draft.color = Self.presetColors[sender.tag]
        commitDraft(continuous: false)
        syncUIFromDraft()
    }

    @objc private func colorWellChanged() {
        draft.color = colorWell.color
        commitDraft(continuous: false)
    }

    @objc private func strokeChanged() {
        draft.stroke = strokeCheckbox.state == .on
        commitDraft(continuous: false)
    }

    @objc private func opacityChanged() {
        let percent = opacitySlider.doubleValue.rounded()
        draft.opacity = Watermark.clampedOpacity(CGFloat(percent) / 100)
        opacityLabel.stringValue = L10n.t("透明度 %@%%", "Opacity %@%%", "\(Int(percent))")
        commitDraft(continuous: isContinuousEvent)
    }

    @objc private func angleChanged() {
        draft.angle = Watermark.clampedAngle(CGFloat(angleSlider.doubleValue.rounded()))
        angleLabel.stringValue = L10n.t("角度 %@°", "Angle %@°", "\(Int(draft.angle.rounded()))")
        commitDraft(continuous: isContinuousEvent)
    }

    @objc private func placementChanged() {
        if placementControl.selectedSegment == 0 {
            draft.placement = .tile(horizontalSpacing: tileParams.horizontal,
                                    verticalSpacing: tileParams.vertical,
                                    staggered: tileParams.staggered)
        } else {
            draft.placement = .single(anchor: singleParams.anchor,
                                      offsetX: singleParams.offsetX, offsetY: singleParams.offsetY)
        }
        commitDraft(continuous: false)
        syncUIFromDraft()
    }

    @objc private func spacingChanged() {
        tileParams.horizontal = Watermark.clampedSpacing(CGFloat(horizontalSpacingSlider.doubleValue.rounded()))
        tileParams.vertical = Watermark.clampedSpacing(CGFloat(verticalSpacingSlider.doubleValue.rounded()))
        horizontalSpacingLabel.stringValue = L10n.t("水平间距 %@%%", "Spacing X %@%%",
                                                    Self.percentText(tileParams.horizontal))
        verticalSpacingLabel.stringValue = L10n.t("垂直间距 %@%%", "Spacing Y %@%%",
                                                  Self.percentText(tileParams.vertical))
        commitDraft(continuous: isContinuousEvent)
    }

    @objc private func staggeredChanged() {
        tileParams.staggered = staggeredCheckbox.state == .on
        commitDraft(continuous: false)
    }

    @objc private func offsetChanged() {
        singleParams.offsetX = Watermark.clampedOffset(CGFloat(offsetXSlider.doubleValue.rounded()))
        singleParams.offsetY = Watermark.clampedOffset(CGFloat(offsetYSlider.doubleValue.rounded()))
        offsetXLabel.stringValue = L10n.t("X 偏移 %@%%", "Offset X %@%%", Self.percentText(singleParams.offsetX))
        offsetYLabel.stringValue = L10n.t("Y 偏移 %@%%", "Offset Y %@%%", Self.percentText(singleParams.offsetY))
        commitDraft(continuous: isContinuousEvent)
    }

    // MARK: - 水印库操作

    @objc private func entryClicked(_ sender: NSButton) {
        let entries = library.entries()
        guard entries.indices.contains(sender.tag) else { return }
        let entry = entries[sender.tag]
        selectedEntryID = entry.id
        // 应用到当前图 = 值拷贝（之后改库条目不影响这张图）
        draft = entry.watermark
        switch entry.watermark.placement {
        case .tile(let horizontal, let vertical, let staggered):
            tileParams = (horizontal, vertical, staggered)
        case .single(let anchor, let offsetX, let offsetY):
            singleParams = (anchor, offsetX, offsetY)
        }
        current = entry.watermark
        onChange?(entry.watermark, false)
        syncUIFromDraft()
    }

    @objc private func saveEntry() {
        let alert = NSAlert()
        alert.messageText = L10n.t("存为水印库条目", "Save to Watermark Library")
        alert.informativeText = L10n.t("给这套水印配置起个名字，以后可以直接套用到别的图上。",
                                       "Name this watermark so you can reuse it on other images.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = L10n.t("名称", "Name")
        field.stringValue = draft.kind == .text
            ? WatermarkLayout.singleLine(draft.text)
            : L10n.t("图片水印", "Image Watermark")
        alert.accessoryView = field
        alert.addButton(withTitle: L10n.t("保存", "Save"))
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))
        alert.window.level = AlertPresentation.overlayLevel
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let entry = library.add(name: field.stringValue, watermark: composedDraft()) else {
            let failure = NSAlert()
            failure.messageText = L10n.t("保存失败", "Save failed")
            failure.informativeText = L10n.t("水印库写入失败，请稍后重试。",
                                             "The watermark library couldn't be written. Try again later.")
            failure.window.level = AlertPresentation.overlayLevel
            failure.runModal()
            return
        }
        selectedEntryID = entry.id
        reloadLibrary()
        layoutContent()
    }

    @objc private func deleteEntry() {
        let entries = library.entries()
        guard let id = selectedEntryID ?? entries.first?.id,
              let index = entries.firstIndex(where: { $0.id == id }) else {
            NSSound.beep()
            return
        }
        let entry = entries[index]
        let alert = NSAlert()
        alert.messageText = L10n.t("删除水印库条目？", "Delete this watermark?")
        alert.informativeText = L10n.t("会从水印库里删除「%@」。已经应用到图片上的水印不受影响。",
                                       "“%@” will be removed from the library. Watermarks already applied to images stay as they are.",
                                       entry.name)
        alert.addButton(withTitle: L10n.t("删除", "Delete"))
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))
        alert.window.level = AlertPresentation.overlayLevel
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let remaining = library.remove(id: entry.id)
        selectedEntryID = nil
        pruneUnreferencedAssets(entries: remaining)
        reloadLibrary()
        layoutContent()
    }

    /// 删完库条目顺手清掉没人引用的图片资产（库条目 + 当前图的文档 + 暂存里的历史文档都算引用）
    private func pruneUnreferencedAssets(entries: [WatermarkLibraryEntry]) {
        var documents: [Watermark?] = [current]
        let shelf = ShelfStore()
        documents.append(contentsOf: shelf.entries().map { shelf.document(for: $0)?.watermark })
        _ = assetStore.pruneUnreferenced(entries: entries, documents: documents)
    }
}

/// 内容容器：左上角为原点，方便手动摆纵向布局
private final class FlippedContainerView: NSView {
    override var isFlipped: Bool { true }
}

/// 面板子类：普通 NSPanel 不一定肯接键盘焦点（文本框要输入），这里强制可以
private final class WatermarkPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// 九宫格锚点选择：3×3 小按钮，选中态 = 按下
private final class AnchorGridView: NSView {
    static let size = CGSize(width: 100, height: 76)
    private static let buttonSize: CGFloat = 30
    private static let spacing: CGFloat = 2

    var onSelect: ((WatermarkAnchor) -> Void)?
    private var buttons: [NSButton] = []

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(origin: .zero, size: AnchorGridView.size))
        for (index, anchor) in WatermarkAnchor.allCases.enumerated() {
            let button = NSButton(title: "", target: self, action: #selector(clicked(_:)))
            button.tag = index
            button.setButtonType(.pushOnPushOff)
            button.bezelStyle = .rounded
            button.image = AnchorGridView.icon(anchor)
            button.imagePosition = .imageOnly
            button.toolTip = anchor.displayName
            button.setAccessibilityLabel(anchor.displayName)
            addSubview(button)
            buttons.append(button)
        }
        layoutButtons()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutButtons()
    }

    private func layoutButtons() {
        let step = Self.buttonSize + Self.spacing
        for (index, button) in buttons.enumerated() {
            let row = index / 3
            let column = index % 3
            button.frame = NSRect(x: CGFloat(column) * step, y: CGFloat(row) * step,
                                  width: Self.buttonSize, height: Self.buttonSize)
        }
    }

    /// 选中的锚点（更新按下态）
    func select(_ anchor: WatermarkAnchor) {
        for (index, button) in buttons.enumerated() {
            button.state = WatermarkAnchor.allCases[index] == anchor ? .on : .off
        }
    }

    @objc private func clicked(_ sender: NSButton) {
        let anchors = WatermarkAnchor.allCases
        guard anchors.indices.contains(sender.tag) else { return }
        onSelect?(anchors[sender.tag])
    }

    /// 小图标：方框 + 一个点表示锚点位置
    private static func icon(_ anchor: WatermarkAnchor) -> NSImage {
        let size = NSSize(width: 16, height: 16)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor(calibratedWhite: 0.55, alpha: 1).setStroke()
        let frame = NSBezierPath(rect: NSRect(x: 2, y: 2, width: 12, height: 12))
        frame.lineWidth = 1
        frame.stroke()
        let unit = anchor.unitPoint
        NSColor.labelColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: 2 + 12 * unit.x - 2, y: 2 + 12 * unit.y - 2, width: 4, height: 4)).fill()
        image.unlockFocus()
        return image
    }
}
