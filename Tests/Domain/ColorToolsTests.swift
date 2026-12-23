import CoreGraphics
import Foundation

// 取色类单测：色值格式化（HEX / RGB / HSL，含边界与四舍五入）、取色格式偏好持久化（版本化快照 + 损坏回退）、
// 最近取色历史（去重 / 上限 / 新在前 / 损坏回退）、全局取色「最近取色」色块行布局
private var ctFailures = 0
private var ctChecks = 0

private func ctExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    ctChecks += 1
    if !condition {
        ctFailures += 1
        print("  ✗ ColorToolsTests.swift:\(line)  \(message)")
    }
}

private func ctExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    ctExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private func ctSample(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> ColorMagnifier.Sample {
    ColorMagnifier.Sample(red: red, green: green, blue: blue)
}

func runColorToolsTests() -> Int {
    ctFailures = 0
    ctChecks = 0

    // ============================================================
    // MARK: - 1) 色值格式化：HEX / RGB / HSL
    // ============================================================

    let orange = ctSample(255, 136, 0)
    let black = ctSample(0, 0, 0)
    let white = ctSample(255, 255, 255)
    let gray = ctSample(128, 128, 128)

    // HEX：大写、补零，与旧 `C` 键复制行为一致
    ctExpectEqual(ColorValueFormat.hex.string(for: orange), "#FF8800", "HEX 大写")
    ctExpectEqual(ColorValueFormat.hex.string(for: ctSample(10, 11, 12)), "#0A0B0C", "HEX 补零")
    ctExpectEqual(ColorValueFormat.hex.string(for: black), "#000000", "HEX 黑")
    ctExpectEqual(ColorValueFormat.hex.string(for: white), "#FFFFFF", "HEX 白")

    // RGB：固定 `rgb(r, g, b)` 文本，含空格与极值
    ctExpectEqual(ColorValueFormat.rgb.string(for: orange), "rgb(255, 136, 0)", "RGB 常规")
    ctExpectEqual(ColorValueFormat.rgb.string(for: black), "rgb(0, 0, 0)", "RGB 黑")
    ctExpectEqual(ColorValueFormat.rgb.string(for: white), "rgb(255, 255, 255)", "RGB 白")
    ctExpectEqual(ColorValueFormat.rgb.string(for: ctSample(1, 2, 3)), "rgb(1, 2, 3)", "RGB 小值不补零")

    // HSL：h 0...360、s / l 0...100，都是整数百分比
    ctExpectEqual(ColorValueFormat.hsl.string(for: orange), "hsl(32, 100%, 50%)", "HSL 橙（文档样例）")
    ctExpectEqual(ColorValueFormat.hsl.string(for: ctSample(255, 0, 0)), "hsl(0, 100%, 50%)", "HSL 纯红")
    ctExpectEqual(ColorValueFormat.hsl.string(for: ctSample(0, 255, 0)), "hsl(120, 100%, 50%)", "HSL 纯绿")
    ctExpectEqual(ColorValueFormat.hsl.string(for: ctSample(0, 0, 255)), "hsl(240, 100%, 50%)", "HSL 纯蓝")
    ctExpectEqual(ColorValueFormat.hsl.string(for: ctSample(255, 255, 0)), "hsl(60, 100%, 50%)", "HSL 黄")
    ctExpectEqual(ColorValueFormat.hsl.string(for: ctSample(0, 255, 255)), "hsl(180, 100%, 50%)", "HSL 青")
    ctExpectEqual(ColorValueFormat.hsl.string(for: ctSample(255, 0, 255)), "hsl(300, 100%, 50%)", "HSL 品红")

    // 边界：黑 / 白 / 灰阶（delta = 0）→ 色相 0、饱和度 0
    ctExpectEqual(ColorValueFormat.hsl.string(for: black), "hsl(0, 0%, 0%)", "HSL 黑：h=0 s=0 l=0")
    ctExpectEqual(ColorValueFormat.hsl.string(for: white), "hsl(0, 0%, 100%)", "HSL 白：h=0 s=0 l=100")
    ctExpectEqual(ColorValueFormat.hsl.string(for: gray), "hsl(0, 0%, 50%)", "HSL 中灰：s=0，l≈50.196 → 50")

    // 四舍五入：s / l 进位与舍去（用整数百分比四舍五入，不截断）
    ctExpectEqual(ColorValueFormat.hsl.string(for: ctSample(12, 34, 56)), "hsl(210, 65%, 13%)",
                  "HSL 12/34/56：s≈64.7 → 65，l≈13.3 → 13")
    ctExpectEqual(ColorValueFormat.hsl.string(for: ctSample(200, 100, 50)), "hsl(20, 60%, 49%)",
                  "HSL 200/100/50：l≈49.02 → 49（不是 50）")
    ctExpectEqual(ColorValueFormat.hsl.string(for: ctSample(1, 2, 3)), "hsl(210, 50%, 1%)",
                  "HSL 1/2/3：l≈0.78 → 1")
    ctExpectEqual(ColorValueFormat.hsl.string(for: ctSample(254, 128, 1)), "hsl(30, 99%, 50%)",
                  "HSL 254/128/1：s≈99.2 → 99，l=50")
    ctExpectEqual(ColorValueFormat.hsl.string(for: ctSample(18, 52, 86)), "hsl(210, 65%, 20%)",
                  "HSL 18/52/86：s≈65.38 → 65，l≈20.39 → 20")

    // 色相回绕：进位到 360 时回绕成 0（不是 360）
    let nearRed = ColorValueFormat.hslComponents(ctSample(255, 0, 2))
    ctExpectEqual(nearRed.hue, 0, "色相 359.5 → 四舍五入 360 → 回绕成 0")
    ctExpectEqual(ColorValueFormat.hsl.string(for: ctSample(255, 0, 2)), "hsl(0, 100%, 50%)", "近纯红 HSL 回绕")
    // 分量始终落在合法区间
    for value in [ctSample(0, 0, 0), ctSample(255, 255, 255), ctSample(1, 255, 128), ctSample(17, 3, 200)] {
        let components = ColorValueFormat.hslComponents(value)
        ctExpect((0...359).contains(components.hue), "hue 在 0...359（实际 \(components.hue)）")
        ctExpect((0...100).contains(components.saturation), "saturation 在 0...100（实际 \(components.saturation)）")
        ctExpect((0...100).contains(components.lightness), "lightness 在 0...100（实际 \(components.lightness)）")
    }

    // 格式枚举：默认顺序 / 短名 / 下拉标题
    ctExpectEqual(ColorValueFormat.allCases, [.hex, .rgb, .hsl], "格式顺序：HEX / RGB / HSL")
    ctExpectEqual(ColorValueFormat.allCases.map(\.rawValue), ["hex", "rgb", "hsl"], "rawValue 稳定（持久化用）")
    ctExpectEqual(ColorValueFormat.allCases.map(\.shortName), ["HEX", "RGB", "HSL"], "短名")
    ctExpect(ColorValueFormat.allCases.allSatisfy { !$0.title.isEmpty }, "下拉标题都非空")

    // ============================================================
    // MARK: - 2) 取色格式偏好持久化（版本化快照）
    // ============================================================

    let suiteName = "tShot.tests.colorTools"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)

    ctExpectEqual(ColorCopyFormatStore.currentSnapshotVersion, 1, "取色格式快照版本 = 1")
    ctExpect(ColorCopyFormatStore.defaultPersistenceKey.hasSuffix(".v1"), "快照键带版本后缀")
    ctExpectEqual(ColorCopyFormatStore.load(defaults: defaults), .hex, "没有配置 → 默认 HEX（保持旧行为）")

    ColorCopyFormatStore.save(.hsl, defaults: defaults)
    ctExpectEqual(ColorCopyFormatStore.load(defaults: defaults), .hsl, "存 HSL → 读回 HSL")
    if let data = defaults.data(forKey: ColorCopyFormatStore.defaultPersistenceKey),
       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        ctExpectEqual(json["version"] as? Int, 1, "快照带 version = 1")
        ctExpectEqual(json["format"] as? String, "hsl", "快照存 rawValue")
    } else {
        ctExpect(false, "取色格式应存成 JSON 快照 Data")
    }

    ColorCopyFormatStore.save(.rgb, defaults: defaults)
    ctExpectEqual(ColorCopyFormatStore.load(defaults: defaults), .rgb, "改存 RGB → 读回 RGB")

    // 损坏 / 未知版本 / 未知格式 / 缺字段 → 回退默认 HEX（不崩）
    defaults.set(Data("{not json".utf8), forKey: ColorCopyFormatStore.defaultPersistenceKey)
    ctExpectEqual(ColorCopyFormatStore.load(defaults: defaults), .hex, "快照损坏 → 回退 HEX")
    ctExpectEqual(ColorCopyFormatStore.format(from: Data("{not json".utf8)), .hex, "损坏 Data 解析 → HEX")
    defaults.set(Data(#"{"version":7,"format":"rgb"}"#.utf8), forKey: ColorCopyFormatStore.defaultPersistenceKey)
    ctExpectEqual(ColorCopyFormatStore.load(defaults: defaults), .hex, "未知版本 → 回退 HEX")
    ctExpectEqual(ColorCopyFormatStore.format(from: Data(#"{"version":7,"format":"rgb"}"#.utf8)), .hex,
                  "未知版本解析 → HEX")
    defaults.set(Data(#"{"version":1,"format":"cmyk"}"#.utf8), forKey: ColorCopyFormatStore.defaultPersistenceKey)
    ctExpectEqual(ColorCopyFormatStore.load(defaults: defaults), .hex, "未知格式值 → 回退 HEX")
    defaults.set(Data(#"{"version":1}"#.utf8), forKey: ColorCopyFormatStore.defaultPersistenceKey)
    ctExpectEqual(ColorCopyFormatStore.load(defaults: defaults), .hex, "缺字段 → 回退 HEX")
    ctExpectEqual(ColorCopyFormatStore.format(from: nil), .hex, "nil Data → HEX")

    ColorCopyFormatStore.clearPersistence(defaults: defaults)
    ctExpectEqual(ColorCopyFormatStore.load(defaults: defaults), .hex, "清掉持久化 → 回到默认 HEX")

    // ============================================================
    // MARK: - 3) 最近取色历史（去重 / 上限 / 最新在前 / 损坏回退）
    // ============================================================

    let red = ctSample(255, 0, 0)
    let green = ctSample(0, 255, 0)
    let blue = ctSample(0, 0, 255)
    let yellow = ctSample(255, 255, 0)

    ctExpectEqual(RecentColorStore.currentSnapshotVersion, 1, "最近取色快照版本 = 1")
    ctExpect(RecentColorStore.defaultPersistenceKey.hasSuffix(".v1"), "最近取色快照键带版本后缀")
    ctExpectEqual(RecentColorStore.load(defaults: defaults), [], "没有配置 → 空历史")
    ctExpectEqual(RecentColorStore.colors(from: nil), [], "nil Data → 空历史")

    // 纯逻辑：最新在前 + 去重
    ctExpectEqual(RecentColorStore.normalize([red, green, blue, red]), [red, green, blue],
                  "规整：重复色只保留最前（最新）那次")
    ctExpectEqual(RecentColorStore.normalize([red, red, red]), [red], "全同色 → 只剩一条")
    ctExpectEqual(RecentColorStore.normalize([]), [], "空 → 空")
    ctExpectEqual(RecentColorStore.normalize([red, green, blue], maxCount: 2), [red, green], "上限截断取前 N")
    ctExpectEqual(RecentColorStore.normalize([red, green, blue], maxCount: 0), [], "maxCount = 0 → 空")
    ctExpectEqual(RecentColorStore.normalize([red, green], maxCount: -3), [], "负上限 → 空（不崩）")

    // 记录：置顶、去重后重排、超过上限丢最旧
    ctExpectEqual(RecentColorStore.appending(green, to: [red, blue]), [green, red, blue], "新取到的置顶")
    ctExpectEqual(RecentColorStore.appending(blue, to: [red, green, blue]), [blue, red, green],
                  "取到已有的颜色 → 置顶去重（不留重复项）")
    ctExpectEqual(RecentColorStore.appending(yellow, to: [red, green, blue], maxCount: 3), [yellow, red, green],
                  "超过上限 → 丢最旧")

    // 持久化读写 + 上限（默认 10 条）
    ctExpectEqual(RecentColorStore.defaultMaxCount, 10, "默认最多 10 条（8~12 区间）")
    RecentColorStore.clearPersistence(defaults: defaults)
    var history: [ColorMagnifier.Sample] = []
    for index in 0..<12 {
        history = RecentColorStore.record(ctSample(UInt8(index), 0, 0), defaults: defaults)
        ctExpectEqual(history.count, min(index + 1, RecentColorStore.defaultMaxCount), "第 \(index + 1) 次记录后条数受上限约束")
    }
    ctExpectEqual(history.first, ctSample(11, 0, 0), "最新一条在最前")
    ctExpectEqual(history.count, RecentColorStore.defaultMaxCount, "超上限后只剩 \(RecentColorStore.defaultMaxCount) 条")
    ctExpect(!history.contains(ctSample(0, 0, 0)), "最旧的那条被丢掉")
    ctExpectEqual(RecentColorStore.load(defaults: defaults), history, "写盘后读回一致")

    // 再记一个重复色：置顶且不新增条目
    let afterRepeat = RecentColorStore.record(ctSample(5, 0, 0), defaults: defaults)
    ctExpectEqual(afterRepeat.count, RecentColorStore.defaultMaxCount, "重复色不增加条数")
    ctExpectEqual(afterRepeat.first, ctSample(5, 0, 0), "重复色置顶")
    ctExpectEqual(afterRepeat.filter { $0 == ctSample(5, 0, 0) }.count, 1, "历史里没有重复项")
    ctExpectEqual(afterRepeat[1], ctSample(11, 0, 0), "原来的最新一条顺延一位")

    // 损坏 / 未知版本 → 回退空历史
    let key = RecentColorStore.defaultPersistenceKey
    defaults.set(Data("{not json".utf8), forKey: key)
    ctExpectEqual(RecentColorStore.load(defaults: defaults), [], "快照损坏 → 回退空历史")
    defaults.set(Data(#"{"version":9,"colors":[]}"#.utf8), forKey: key)
    ctExpectEqual(RecentColorStore.load(defaults: defaults), [], "未知版本 → 回退空历史")
    defaults.set(Data(#"{"version":1,"colors":[{"red":300,"green":0,"blue":0},{"red":255,"green":0,"blue":0}]}"#.utf8),
                 forKey: key)
    ctExpectEqual(RecentColorStore.load(defaults: defaults), [red], "越界元素跳过，合法项照常读回")
    defaults.set(Data(#"{"version":1,"colors":[{"red":255,"green":0,"blue":0},{"red":255,"green":0,"blue":0}]}"#.utf8),
                 forKey: key)
    ctExpectEqual(RecentColorStore.load(defaults: defaults), [red], "手改出重复条目 → 读回时去重")

    // 新记录写在损坏数据之后仍能恢复（不因坏数据崩）
    defaults.set(Data("garbage".utf8), forKey: key)
    ctExpectEqual(RecentColorStore.record(green, defaults: defaults), [green], "损坏后再记录 → 从空历史重新开始")

    RecentColorStore.clearPersistence(defaults: defaults)
    ctExpectEqual(RecentColorStore.load(defaults: defaults), [], "清掉持久化 → 空历史")

    // ============================================================
    // MARK: - 4) 全局取色「最近取色」色块行布局
    // ============================================================

    let screenBounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
    ctExpect(ColorPickerOverlayLayout.swatchRow(count: 0, in: screenBounds) == nil, "没有历史 → 不画色块行")
    ctExpect(ColorPickerOverlayLayout.swatchRow(count: 3, in: .zero) == nil, "视图无尺寸 → 不画")

    if let row = ColorPickerOverlayLayout.swatchRow(count: 3, in: screenBounds) {
        ctExpectEqual(row.swatches.count, 3, "3 条历史 → 3 个色块")
        ctExpectEqual(row.panel.midX, screenBounds.midX, "面板水平居中（按整点取整误差 ≤ 0.5）")
        ctExpect(screenBounds.contains(row.panel), "面板不越出屏幕")
        ctExpectEqual(row.panel.minY, ColorPickerOverlayLayout.bottomMargin, "面板贴屏幕底部留白")
        ctExpect(row.title.maxY <= row.panel.maxY && row.title.minY >= row.swatches[0].maxY,
                 "标题在色块上方、面板内")
        for (index, rect) in row.swatches.enumerated() {
            ctExpectEqual(rect.size, CGSize(width: ColorPickerOverlayLayout.swatchSide,
                                            height: ColorPickerOverlayLayout.swatchSide),
                          "色块 \(index) 是正方形")
            ctExpect(row.panel.contains(rect), "色块 \(index) 在面板内")
            if index > 0 {
                ctExpect(!rect.intersects(row.swatches[index - 1]), "色块 \(index) 与前一个不重叠")
                ctExpectEqual(rect.minX - row.swatches[index - 1].maxX, ColorPickerOverlayLayout.swatchGap,
                              "色块间距一致")
            }
        }
        ctExpectEqual(row.index(at: CGPoint(x: row.swatches[1].midX, y: row.swatches[1].midY)), 1,
                      "点中第二个色块 → 下标 1")
        ctExpect(row.index(at: CGPoint(x: row.swatches[0].midX, y: row.panel.maxY - 1)) == nil,
                 "点到标题区 → 不算色块")
        ctExpect(row.index(at: CGPoint(x: row.panel.maxX + 20, y: row.panel.midY)) == nil, "点到面板外 → nil")
    } else {
        ctExpect(false, "3 条历史应能算出色块行布局")
    }

    // 超出上限的历史只画最多 maxSwatches 个
    if let full = ColorPickerOverlayLayout.swatchRow(count: 50, in: screenBounds) {
        ctExpectEqual(full.swatches.count, ColorPickerOverlayLayout.maxSwatches, "色块行最多画 \(ColorPickerOverlayLayout.maxSwatches) 个")
    } else {
        ctExpect(false, "50 条历史也应能算出色块行布局（画前 N 个）")
    }

    // 很窄的屏幕：自动减少可见个数，面板不越界
    let narrow = CGRect(x: 0, y: 0, width: 200, height: 300)
    if let compact = ColorPickerOverlayLayout.swatchRow(count: 10, in: narrow) {
        ctExpect(compact.swatches.count < 10, "窄屏自动少画几个色块（实际 \(compact.swatches.count)）")
        ctExpect(compact.panel.minX >= narrow.minX && compact.panel.maxX <= narrow.maxX, "窄屏面板不越出屏幕")
        ctExpect(compact.swatches.allSatisfy { compact.panel.contains($0) }, "窄屏色块都在面板内")
    } else {
        ctExpect(false, "窄屏也应能放下至少一个色块")
    }

    defaults.removePersistentDomain(forName: suiteName)

    if ctFailures == 0 {
        print("✅ 取色格式 / 最近取色历史 / 色块行布局 \(ctChecks) 项断言全部通过")
    } else {
        print("❌ 取色格式 / 最近取色历史 / 色块行布局 \(ctFailures)/\(ctChecks) 项断言失败")
    }
    return ctFailures
}
