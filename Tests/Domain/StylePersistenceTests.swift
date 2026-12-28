import Cocoa

private let tb = TestBed("StylePersistenceTests.swift")

// 样式持久化单测：默认载入、保存/载入往返（各工具独立）、损坏数据 / 不识别版本回退默认、清除后回默认

/// 颜色按 sRGB 分量比较（不依赖 NSColor 的颜色空间表示差异）
private func spColorsMatch(_ lhs: NSColor, _ rhs: NSColor) -> Bool {
    guard let a = lhs.usingColorSpace(.sRGB), let b = rhs.usingColorSpace(.sRGB) else { return false }
    return abs(a.redComponent - b.redComponent) < 0.0001
        && abs(a.greenComponent - b.greenComponent) < 0.0001
        && abs(a.blueComponent - b.blueComponent) < 0.0001
        && abs(a.alphaComponent - b.alphaComponent) < 0.0001
}

private func spColorArraysMatch(_ lhs: [NSColor], _ rhs: [NSColor]) -> Bool {
    lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { spColorsMatch($0.0, $0.1) }
}

private let spAllTools: [AnnotationTool] = [.rectangle, .ellipse, .arrow, .line,
                                           .brush, .highlighter, .eraser, .text, .step, .mosaic]

private func spExpectStoreMatchesDefault(_ store: ToolStyleStore, _ message: String, line: Int = #line) {
    let def = ToolStyleStore()
    for tool in spAllTools {
        tb.expect(spColorsMatch(store.style(for: tool).color, def.style(for: tool).color),
                 "\(message)：\(tool) 颜色应为默认", line: line)
        tb.expectClose(store.style(for: tool).lineWidth, def.style(for: tool).lineWidth,
                      "\(message)：\(tool) 线宽应为默认", line: line)
        tb.expectClose(store.style(for: tool).opacity, def.style(for: tool).opacity,
                      "\(message)：\(tool) 不透明度应为默认", line: line)
        tb.expectEqual(store.style(for: tool).textDecoration, def.style(for: tool).textDecoration,
                       "\(message)：\(tool) 文本装饰应为默认", line: line)
    }
    tb.expectEqual(store.textFontFamily, def.textFontFamily, "\(message)：字体家族应为默认", line: line)
    tb.expectEqual(store.lastTool, def.lastTool, "\(message)：lastTool 应为默认", line: line)
}

func runStylePersistenceTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let suiteName = "tShot.tests.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        tb.expect(false, "无法创建测试用 UserDefaults suite")
        print("❌ StylePersistence \(tb.failures)/\(tb.checks) 项断言失败")
        return tb.failures
    }
    defer { defaults.removePersistentDomain(forName: suiteName) }
    ToolStyleStore.clearPersistence(defaults: defaults)

    // MARK: 1) 默认载入 = 默认值（缺失数据不崩）

    tb.expectEqual(ToolStyleStore.defaultPersistenceKey, "tShot.toolStyleStore.v1", "默认持久化键为 tShot.toolStyleStore.v1")
    spExpectStoreMatchesDefault(ToolStyleStore(persistingTo: defaults), "无数据按默认 key 载入")
    spExpectStoreMatchesDefault(ToolStyleStore(persistingTo: defaults, key: ToolStyleStore.defaultPersistenceKey),
                                "无数据显式 key 载入")

    // MARK: 2) 改颜色/线宽/字体/lastTool → save → 新实例载入完全一致，其它工具不受影响

    let blue = NSColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1)
    let green = NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1)
    let purple = NSColor(srgbRed: 0.60, green: 0.20, blue: 0.90, alpha: 0.75)   // 带透明度，验证 alpha 也存

    var store = ToolStyleStore()
    store.setColor(blue, for: .rectangle)
    store.setLineWidth(9, for: .rectangle)
    store.setColor(green, for: .ellipse)
    store.setLineWidth(7, for: .ellipse)
    store.setColor(blue, for: .line)
    store.setLineWidth(11, for: .line)
    store.setColor(green, for: .text)
    store.setLineWidth(30, for: .text)
    let brushAnn = Annotation(
        shape: .brush(points: [.zero, CGPoint(x: 5, y: 5)]),
        color: purple,
        lineWidth: 7
    )
    store.adopt(brushAnn)                     // adopt 改画笔 + lastTool = 画笔
    store.setTextFontFamily("Menlo")
    store.noteUsed(.mosaic)                   // 最后 lastTool = 马赛克
    store.setOpacity(0.5, for: .rectangle)
    store.setTextDecoration(TextDecoration(background: true, border: true, shadow: true))
    store.setLineDash(.dashed, for: .arrow)
    store.setArrowHead(.double, for: .arrow)

    tb.expect(store.save(to: defaults, key: ToolStyleStore.defaultPersistenceKey), "save(to:key:) 返回 true")
    tb.expect(store.save(to: defaults), "save(to:) 默认 key 返回 true")

    // 快照结构检查：版本号 + 稳定字符串键 + sRGB 分量字段
    let rawData = defaults.data(forKey: ToolStyleStore.defaultPersistenceKey)
    tb.expect(rawData != nil, "UserDefaults 里应存有快照 Data")
    let json = rawData.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    tb.expect(json != nil, "快照应是可解析的 JSON")
    tb.expectEqual(json?["version"] as? Int, 1, "快照 version = 1")
    tb.expectEqual(json?["textFontFamily"] as? String, "Menlo", "快照记录 textFontFamily")
    tb.expectEqual(json?["lastTool"] as? String, "mosaic", "快照 lastTool 用稳定字符串键")
    let stylesJSON = json?["styles"] as? [String: Any]
    tb.expect(stylesJSON != nil, "快照含 styles 字典")
    for key in ["rectangle", "ellipse", "arrow", "line", "brush", "highlighter", "eraser", "text", "step", "mosaic"] {
        tb.expect(stylesJSON?[key] != nil, "styles 用稳定字符串键 \(key)")
    }
    let rectRecord = stylesJSON?["rectangle"] as? [String: Any]
    tb.expect(rectRecord?["r"] != nil && rectRecord?["g"] != nil && rectRecord?["b"] != nil
             && rectRecord?["a"] != nil, "每种工具存 r/g/b/a 四个 sRGB 分量")
    tb.expect(rectRecord?["lineWidth"] != nil, "每种工具存 lineWidth")
    tb.expectClose((rectRecord?["opacity"] as? Double) ?? -1, 0.5, "快照记录不透明度 0.5")
    let textRecord = stylesJSON?["text"] as? [String: Any]
    tb.expectEqual(textRecord?["textBackground"] as? Bool, true, "快照记录文本背景开关")
    tb.expectEqual(textRecord?["textBorder"] as? Bool, true, "快照记录文本边框开关")
    tb.expectEqual(textRecord?["textShadow"] as? Bool, true, "快照记录文本阴影开关")
    let arrowRecord = stylesJSON?["arrow"] as? [String: Any]
    tb.expectEqual(arrowRecord?["lineDash"] as? String, "dashed", "快照记录箭头线型 dashed")
    tb.expectEqual(arrowRecord?["arrowHead"] as? String, "double", "快照记录箭头端数 double")

    let reloaded = ToolStyleStore(persistingTo: defaults)
    tb.expectClose(reloaded.style(for: .rectangle).opacity, 0.5, "方框不透明度往返一致")
    tb.expectEqual(reloaded.style(for: .text).textDecoration,
                   TextDecoration(background: true, border: true, shadow: true), "文本装饰往返一致")
    tb.expectEqual(reloaded.style(for: .arrow).lineStyle, LineStyle(dash: .dashed, arrowHead: .double),
                   "箭头线型 / 端数往返一致")
    tb.expectEqual(reloaded.style(for: .line).lineStyle, .plain, "未改的直线保持实线 + 单向")
    tb.expect(spColorsMatch(reloaded.style(for: .rectangle).color, blue), "方框颜色往返一致")
    tb.expectClose(reloaded.style(for: .rectangle).lineWidth, 9, "方框线宽往返一致")
    tb.expect(spColorsMatch(reloaded.style(for: .ellipse).color, green), "椭圆颜色往返一致")
    tb.expectClose(reloaded.style(for: .ellipse).lineWidth, 7, "椭圆线宽往返一致")
    tb.expect(spColorsMatch(reloaded.style(for: .line).color, blue), "直线颜色往返一致")
    tb.expectClose(reloaded.style(for: .line).lineWidth, 11, "直线线宽往返一致")
    tb.expect(spColorsMatch(reloaded.style(for: .text).color, green), "文本颜色往返一致")
    tb.expectClose(reloaded.style(for: .text).lineWidth, 30, "文本字号往返一致")
    tb.expect(spColorsMatch(reloaded.style(for: .brush).color, purple), "画笔颜色往返一致（含透明度）")
    tb.expectClose(reloaded.style(for: .brush).lineWidth, 7, "画笔线宽往返一致")
    let reloadedBrushAlpha = reloaded.style(for: .brush).color.usingColorSpace(.sRGB)?.alphaComponent ?? -1
    tb.expectClose(reloadedBrushAlpha, 0.75, "画笔 alpha 往返一致")
    tb.expectEqual(reloaded.textFontFamily, "Menlo", "字体家族往返一致")
    tb.expectEqual(reloaded.lastTool, .mosaic, "lastTool 往返一致")
    tb.expect(json?["redactionStyle"] as? String == "mosaic", "快照记录 redactionStyle（默认马赛克）")

    // 改打码样式后保存 → 新实例载入保持
    var blurStore = ToolStyleStore()
    blurStore.setRedactionStyle(.gaussianBlur)
    let blurKey = "tShot.toolStyleStore.blur"
    tb.expect(blurStore.save(to: defaults, key: blurKey), "保存打码样式成功")
    tb.expectEqual(ToolStyleStore(persistingTo: defaults, key: blurKey).redactionStyle, .gaussianBlur,
                   "redactionStyle 往返一致（高斯模糊）")
    defaults.removeObject(forKey: blurKey)

    // 老快照没有 redactionStyle 字段 → 默认马赛克；不认识的字符串也回退马赛克
    let legacyKey = "tShot.toolStyleStore.legacy"
    defaults.set(Data("{\"version\":1,\"styles\":{},\"textFontFamily\":\"Menlo\",\"lastTool\":\"mosaic\"}".utf8),
                 forKey: legacyKey)
    tb.expectEqual(ToolStyleStore(persistingTo: defaults, key: legacyKey).redactionStyle, .mosaic,
                   "老快照缺 redactionStyle → 回退马赛克")
    defaults.set(Data("{\"version\":1,\"styles\":{},\"textFontFamily\":\"Menlo\",\"lastTool\":\"mosaic\",\"redactionStyle\":\"spiral\"}".utf8),
                 forKey: legacyKey)
    tb.expectEqual(ToolStyleStore(persistingTo: defaults, key: legacyKey).redactionStyle, .mosaic,
                   "未知 redactionStyle → 回退马赛克")
    defaults.removeObject(forKey: legacyKey)

    // 老快照没有 opacity / 文本装饰字段 → 回退 1 / 全关；越界不透明度夹回 0.2–1
    let legacyStyleKey = "tShot.toolStyleStore.legacyStyle"
    defaults.set(Data("{\"version\":1,\"styles\":{\"rectangle\":{\"r\":1,\"g\":0,\"b\":0,\"a\":1,\"lineWidth\":4}},\"textFontFamily\":\"Menlo\",\"lastTool\":\"rectangle\"}".utf8),
                 forKey: legacyStyleKey)
    let legacyLoaded = ToolStyleStore(persistingTo: defaults, key: legacyStyleKey)
    tb.expectEqual(legacyLoaded.style(for: .rectangle).opacity, 1, "老样式快照缺 opacity → 默认 1")
    tb.expectEqual(legacyLoaded.style(for: .rectangle).textDecoration, .none, "老样式快照缺文本装饰 → 全关")
    tb.expectEqual(legacyLoaded.style(for: .rectangle).lineStyle, .plain, "老样式快照缺线型 → 实线 + 单向")
    tb.expectEqual(legacyLoaded.style(for: .line).isMeasure, false, "老样式快照缺测量模式 → 普通直线")

    // 直线 / 测量模式（模式不是样式：跟线型互不干扰）
    var measureStore = ToolStyleStore()
    tb.expectEqual(measureStore.style(for: .line).isMeasure, false, "直线工具默认普通直线")
    measureStore.setMeasure(true)
    tb.expectEqual(measureStore.style(for: .line).isMeasure, true, "setMeasure 写进直线工具")
    tb.expectEqual(measureStore.style(for: .line).lineStyle, .plain, "开测量模式不改线型")
    tb.expectEqual(measureStore.style(for: .arrow).isMeasure, false, "测量模式只对直线工具有意义")
    measureStore.setLineDash(.dashed, for: .line)
    tb.expectEqual(measureStore.style(for: .line).isMeasure, true, "改线型不清掉测量模式")
    let measureKey = "tShot.toolStyleStore.measure"
    tb.expect(measureStore.save(to: defaults, key: measureKey), "保存测量模式成功")
    let reloadedMeasure = ToolStyleStore(persistingTo: defaults, key: measureKey)
    tb.expectEqual(reloadedMeasure.style(for: .line).isMeasure, true, "测量模式往返一致")
    tb.expectEqual(reloadedMeasure.style(for: .line).lineStyle.dash, .dashed, "线型与测量模式各自往返")
    tb.expectEqual(reloadedMeasure.style(for: .arrow).isMeasure, false, "其它工具不会被写成测量模式")
    defaults.removeObject(forKey: measureKey)
    // adopt 选中标注：测量线 → 直线工具默认变测量；普通直线 → 变回普通直线
    var adoptStore = ToolStyleStore()
    adoptStore.adopt(Annotation(shape: .line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 0)),
                                color: blue, lineWidth: 4, isMeasure: true))
    tb.expectEqual(adoptStore.style(for: .line).isMeasure, true, "adopt 测量线 → 直线工具默认变测量模式")
    adoptStore.adopt(Annotation(shape: .line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 0)),
                                color: blue, lineWidth: 4))
    tb.expectEqual(adoptStore.style(for: .line).isMeasure, false, "adopt 普通直线 → 直线工具默认变回普通直线")
    adoptStore.adopt(Annotation(shape: .rectangle(CGRect(x: 0, y: 0, width: 10, height: 10)),
                                color: blue, lineWidth: 4))
    tb.expectEqual(adoptStore.style(for: .line).isMeasure, false, "adopt 别的形态不动直线工具的测量模式")
    defaults.set(Data("{\"version\":1,\"styles\":{\"rectangle\":{\"r\":1,\"g\":0,\"b\":0,\"a\":1,\"lineWidth\":4,\"opacity\":99,\"textBackground\":true}},\"textFontFamily\":\"Menlo\",\"lastTool\":\"rectangle\"}".utf8),
                 forKey: legacyStyleKey)
    let clampedLoaded = ToolStyleStore(persistingTo: defaults, key: legacyStyleKey)
    tb.expectEqual(clampedLoaded.style(for: .rectangle).opacity, 1, "越界 opacity 载入夹回上限 1")
    tb.expectEqual(clampedLoaded.style(for: .rectangle).textDecoration,
                   TextDecoration(background: true, border: false, shadow: false),
                   "只开的文本装饰开关按字段载入")
    defaults.set(Data("{\"version\":1,\"styles\":{\"arrow\":{\"r\":1,\"g\":0,\"b\":0,\"a\":1,\"lineWidth\":4,\"lineDash\":\"wavy\",\"arrowHead\":\"triple\"}},\"textFontFamily\":\"Menlo\",\"lastTool\":\"arrow\"}".utf8),
                 forKey: legacyStyleKey)
    let unknownLineStyle = ToolStyleStore(persistingTo: defaults, key: legacyStyleKey)
    tb.expectEqual(unknownLineStyle.style(for: .arrow).lineStyle, .plain, "未知线型 / 箭头端数字符串回退默认")
    defaults.removeObject(forKey: legacyStyleKey)

    // 没改过的工具保持默认（各工具互不影响）
    let def = ToolStyleStore()
    tb.expect(spColorsMatch(reloaded.style(for: .arrow).color, def.style(for: .arrow).color), "未改的箭头颜色保持默认")
    tb.expectClose(reloaded.style(for: .arrow).lineWidth, def.style(for: .arrow).lineWidth, "未改的箭头线宽保持默认")
    tb.expect(spColorsMatch(reloaded.style(for: .mosaic).color, def.style(for: .mosaic).color), "未改的马赛克颜色保持默认")
    tb.expectClose(reloaded.style(for: .mosaic).lineWidth, def.style(for: .mosaic).lineWidth, "未改的马赛克格子保持默认")
    tb.expectEqual(reloaded.styles.count, def.styles.count, "十种工具样式都在")

    // 不同 key 互不干扰
    let otherKey = "tShot.toolStyleStore.other"
    var arrowStore = ToolStyleStore()
    arrowStore.setColor(blue, for: .arrow)
    tb.expect(arrowStore.save(to: defaults, key: otherKey), "按指定 key 保存成功")
    let otherLoaded = ToolStyleStore(persistingTo: defaults, key: otherKey)
    tb.expect(spColorsMatch(otherLoaded.style(for: .arrow).color, blue), "指定 key 载入箭头颜色")
    tb.expect(spColorsMatch(otherLoaded.style(for: .rectangle).color, def.style(for: .rectangle).color),
             "另一个 key 不串入方框颜色")
    tb.expect(spColorsMatch(ToolStyleStore(persistingTo: defaults).style(for: .rectangle).color, blue),
             "写另一个 key 不影响默认 key 的数据")
    defaults.removeObject(forKey: otherKey)

    // MARK: 3) 损坏数据 → 回退默认不崩

    let corruptKey = "tShot.toolStyleStore.corrupt"
    defaults.set(Data("不是 JSON".utf8), forKey: corruptKey)
    spExpectStoreMatchesDefault(ToolStyleStore(persistingTo: defaults, key: corruptKey), "非 JSON 文本回退默认")
    defaults.set(Data([0x00, 0xFF, 0x7F, 0x13]), forKey: corruptKey)
    spExpectStoreMatchesDefault(ToolStyleStore(persistingTo: defaults, key: corruptKey), "随机字节回退默认")
    defaults.set(Data(), forKey: corruptKey)
    spExpectStoreMatchesDefault(ToolStyleStore(persistingTo: defaults, key: corruptKey), "空 Data 回退默认")
    defaults.set(Data("{\"version\":1}".utf8), forKey: corruptKey)
    spExpectStoreMatchesDefault(ToolStyleStore(persistingTo: defaults, key: corruptKey), "缺字段 JSON 回退默认")
    let badFieldJSON = "{\"version\":1,\"styles\":{\"rectangle\":{\"r\":1,\"g\":0,\"b\":0,\"a\":1,\"lineWidth\":\"bad\"}},\"textFontFamily\":\"\(ToolStyleStore.defaultFontFamily)\",\"lastTool\":\"rectangle\"}"
    defaults.set(Data(badFieldJSON.utf8), forKey: corruptKey)
    spExpectStoreMatchesDefault(ToolStyleStore(persistingTo: defaults, key: corruptKey),
                                "单条记录字段类型不对：只跳过该工具，其余保持默认")
    defaults.removeObject(forKey: corruptKey)

    // MARK: 4) 不识别版本 → 回退默认

    let versionKey = "tShot.toolStyleStore.version"
    tb.expect(store.save(to: defaults, key: versionKey), "准备合法快照成功")
    if let data = defaults.data(forKey: versionKey),
       let object = try? JSONSerialization.jsonObject(with: data),
       var dict = object as? [String: Any] {
        dict["version"] = 2
        if let modified = try? JSONSerialization.data(withJSONObject: dict) {
            defaults.set(modified, forKey: versionKey)
        } else {
            tb.expect(false, "篡改 version 后仍应能编码 JSON")
        }
        spExpectStoreMatchesDefault(ToolStyleStore(persistingTo: defaults, key: versionKey), "未知版本 2 回退默认")
        dict["version"] = 0
        if let modified = try? JSONSerialization.data(withJSONObject: dict) {
            defaults.set(modified, forKey: versionKey)
        }
        spExpectStoreMatchesDefault(ToolStyleStore(persistingTo: defaults, key: versionKey), "未知版本 0 回退默认")
    } else {
        tb.expect(false, "应能从 UserDefaults 读出合法快照 JSON")
    }
    // 重存 version = 1 后照常载入
    tb.expect(store.save(to: defaults, key: versionKey), "重存 version=1 成功")
    tb.expect(spColorsMatch(ToolStyleStore(persistingTo: defaults, key: versionKey).style(for: .rectangle).color, blue),
             "version=1 快照正常载入")
    defaults.removeObject(forKey: versionKey)

    // MARK: 5) clearPersistence 后回默认

    let clearKey = "tShot.toolStyleStore.clear"
    tb.expect(store.save(to: defaults, key: clearKey), "清除前保存成功")
    tb.expect(defaults.data(forKey: clearKey) != nil, "清除前 UserDefaults 有数据")
    ToolStyleStore.clearPersistence(defaults: defaults, key: clearKey)
    tb.expect(defaults.data(forKey: clearKey) == nil, "clearPersistence 移除指定 key")
    spExpectStoreMatchesDefault(ToolStyleStore(persistingTo: defaults, key: clearKey), "清除后载入回默认")

    tb.expect(store.save(to: defaults), "默认 key 保存成功")
    ToolStyleStore.clearPersistence(defaults: defaults)
    tb.expect(defaults.data(forKey: ToolStyleStore.defaultPersistenceKey) == nil, "默认 key 的 clearPersistence 移除数据")
    spExpectStoreMatchesDefault(ToolStyleStore(persistingTo: defaults), "默认 key 清除后载入回默认")

    // MARK: 6) 容错：缺失工具用默认补齐、越界线宽按工具范围夹回

    let partialKey = "tShot.toolStyleStore.partial"
    let partialJSON = "{\"version\":1,\"styles\":{\"rectangle\":{\"r\":0.04,\"g\":0.52,\"b\":1,\"a\":1,\"lineWidth\":999},\"text\":{\"r\":0,\"g\":0,\"b\":1,\"a\":1,\"lineWidth\":1}},\"textFontFamily\":\"Menlo\",\"lastTool\":\"text\"}"
    defaults.set(Data(partialJSON.utf8), forKey: partialKey)
    let partial = ToolStyleStore(persistingTo: defaults, key: partialKey)
    tb.expectClose(partial.style(for: .rectangle).lineWidth, 20, "载入时越界方框线宽夹到 20")
    tb.expectClose(partial.style(for: .text).lineWidth, 8, "载入时越界文本字号夹到 8")
    tb.expect(spColorsMatch(partial.style(for: .rectangle).color, blue), "部分快照里改过的方框颜色载入")
    tb.expect(spColorsMatch(partial.style(for: .arrow).color, def.style(for: .arrow).color),
             "快照缺失的工具用默认样式补齐")
    tb.expectClose(partial.style(for: .mosaic).lineWidth, def.style(for: .mosaic).lineWidth,
                  "缺失的马赛克保持默认格子大小")
    tb.expectClose(partial.style(for: .ellipse).lineWidth, def.style(for: .ellipse).lineWidth,
                  "老快照没有椭圆 → 回退默认线宽")
    tb.expect(spColorsMatch(partial.style(for: .ellipse).color, def.style(for: .ellipse).color),
             "老快照没有椭圆 → 回退默认颜色")
    tb.expectClose(partial.style(for: .line).lineWidth, def.style(for: .line).lineWidth,
                  "老快照没有直线 → 回退默认线宽")
    tb.expect(spColorsMatch(partial.style(for: .line).color, def.style(for: .line).color),
             "老快照没有直线 → 回退默认颜色")
    tb.expectEqual(partial.lastTool, .text, "部分快照的 lastTool 载入")
    defaults.removeObject(forKey: partialKey)

    // 快照里出现不认识的工具键（未来版本 / 手工改）→ 忽略它，其余照常载入
    let unknownKey = "tShot.toolStyleStore.unknown"
    let unknownJSON = "{\"version\":1,\"styles\":{\"rectangle\":{\"r\":0.04,\"g\":0.52,\"b\":1,\"a\":1,\"lineWidth\":6},\"spiral\":{\"r\":1,\"g\":0,\"b\":0,\"a\":1,\"lineWidth\":4}},\"textFontFamily\":\"Menlo\",\"lastTool\":\"rectangle\"}"
    defaults.set(Data(unknownJSON.utf8), forKey: unknownKey)
    let unknown = ToolStyleStore(persistingTo: defaults, key: unknownKey)
    tb.expectClose(unknown.style(for: .rectangle).lineWidth, 6, "不认识的工具键被忽略，已知工具照常载入")
    tb.expect(unknown.style(for: .ellipse).color.isEqual(def.style(for: .ellipse).color),
             "不认识的工具键不影响椭圆默认样式")
    defaults.removeObject(forKey: unknownKey)

    // 快照里某个工具记录字段类型不对 → 只跳过该记录（回退该工具默认），其余工具照常载入
    let badRecordKey = "tShot.toolStyleStore.badRecord"
    let badRecordJSON = "{\"version\":1,\"styles\":{\"rectangle\":{\"r\":0.04,\"g\":0.52,\"b\":1,\"a\":1,\"lineWidth\":6},\"arrow\":{\"r\":1,\"g\":0,\"b\":0,\"a\":1,\"lineWidth\":\"bad\"},\"text\":{\"r\":0,\"g\":0,\"b\":1,\"a\":1,\"lineWidth\":30,\"opacity\":\"bad\"}},\"textFontFamily\":\"Menlo\",\"lastTool\":\"rectangle\"}"
    defaults.set(Data(badRecordJSON.utf8), forKey: badRecordKey)
    let badRecord = ToolStyleStore(persistingTo: defaults, key: badRecordKey)
    tb.expect(spColorsMatch(badRecord.style(for: .rectangle).color, blue), "单条坏记录跳过：正常方框颜色照常载入")
    tb.expectClose(badRecord.style(for: .rectangle).lineWidth, 6, "单条坏记录跳过：正常方框线宽照常载入")
    tb.expect(spColorsMatch(badRecord.style(for: .arrow).color, def.style(for: .arrow).color),
              "单条坏箭头记录跳过：箭头回退默认颜色")
    tb.expectClose(badRecord.style(for: .arrow).lineWidth, def.style(for: .arrow).lineWidth,
                   "单条坏箭头记录跳过：箭头回退默认线宽")
    tb.expect(spColorsMatch(badRecord.style(for: .text).color, def.style(for: .text).color),
              "坏文本 opacity 记录跳过：文本回退默认颜色")
    tb.expectClose(badRecord.style(for: .text).lineWidth, def.style(for: .text).lineWidth,
                   "坏文本 opacity 记录跳过：文本回退默认字号")
    tb.expectEqual(badRecord.textFontFamily, "Menlo", "单条坏记录不影响顶层字体家族")
    tb.expectEqual(badRecord.lastTool, .rectangle, "单条坏记录不影响 lastTool")
    defaults.removeObject(forKey: badRecordKey)

    // 未知 lastTool → 回退默认工具（矩形），其余样式 / 字体照常保留
    let badLastToolKey = "tShot.toolStyleStore.badLastTool"
    let badLastToolJSON = "{\"version\":1,\"styles\":{\"rectangle\":{\"r\":0.04,\"g\":0.52,\"b\":1,\"a\":1,\"lineWidth\":6}},\"textFontFamily\":\"Menlo\",\"lastTool\":\"spiral\"}"
    defaults.set(Data(badLastToolJSON.utf8), forKey: badLastToolKey)
    let badLastTool = ToolStyleStore(persistingTo: defaults, key: badLastToolKey)
    tb.expectEqual(badLastTool.lastTool, .rectangle, "未知 lastTool 回退默认工具 rectangle")
    tb.expectClose(badLastTool.style(for: .rectangle).lineWidth, 6, "未知 lastTool 不影响已存样式载入")
    tb.expectEqual(badLastTool.textFontFamily, "Menlo", "未知 lastTool 不影响字体家族载入")
    defaults.removeObject(forKey: badLastToolKey)

    // MARK: 色盘常用色使用记录 / 三种排序模式 / 上一色（样式手感）

    let custom1 = NSColor(srgbRed: 0.9, green: 0.3, blue: 0.1, alpha: 1)
    let custom2 = NSColor(srgbRed: 0.1, green: 0.4, blue: 0.9, alpha: 1)
    let custom3 = NSColor(srgbRed: 0.2, green: 0.7, blue: 0.4, alpha: 1)
    let defaultStore = ToolStyleStore()
    tb.expect(defaultStore.colorUsages.isEmpty, "默认没有颜色使用记录")
    tb.expectEqual(ToolStyleStore.maxRecentColors, 6, "色盘最多显示 6 个常用色")
    tb.expectEqual(ToolStyleStore.maxTrackedColors, 16, "内部最多跟踪 16 条颜色使用记录")
    tb.expectEqual(ToolStyleStore.maxUsageWindowDays, 90, "使用时间戳最多保留 90 天（= 最大趋势窗口）")
    tb.expect(ToolStyleStore.colorsEqual(custom1, NSColor(srgbRed: 0.9002, green: 0.3, blue: 0.1, alpha: 1)),
              "颜色容差比较：极微小差异算同色")
    tb.expect(!ToolStyleStore.colorsEqual(custom1, custom2), "不同颜色不算同色")

    // 三种排序模式
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    var usageStore = ToolStyleStore()
    usageStore.recordColorUse(custom1, at: t0)
    usageStore.recordColorUse(custom2, at: t0.addingTimeInterval(60))
    usageStore.recordColorUse(custom1, at: t0.addingTimeInterval(120))
    usageStore.recordColorUse(custom3, at: t0.addingTimeInterval(150))
    let rankNow = t0.addingTimeInterval(180)
    tb.expect(spColorArraysMatch(
        usageStore.rankedRecentColors(now: rankNow, preferences: ColorRankingPreferences.default),
        [custom1, custom3, custom2]),
        "常用优先（默认）：总次数降序，次数相同按最近使用时间降序")
    tb.expect(spColorArraysMatch(
        usageStore.rankedRecentColors(now: rankNow,
                                      preferences: ColorRankingPreferences(mode: .recent, trendWindowDays: 30)),
        [custom3, custom1, custom2]),
        "最近使用：按最近使用时间降序，同时间按总次数")
    tb.expect(spColorArraysMatch(
        usageStore.rankedRecentColors(now: rankNow,
                                      preferences: ColorRankingPreferences(mode: .trend, trendWindowDays: 30)),
        [custom1, custom3, custom2]),
        "近期趋势：窗口内次数与总次数都相同 → 按最近使用时间兜底")

    // 近期趋势：窗口内次数优先 + 窗口档位 + 边界（正好 30 天前算在窗口内）
    let trendBase = Date(timeIntervalSince1970: 1_800_500_000)
    var trendStore = ToolStyleStore()
    for offset in [-40.0, -39.0, -38.0] {
        trendStore.recordColorUse(custom1, at: trendBase.addingTimeInterval(offset * 86400))
    }
    for offset in [-10.0, -9.0] {
        trendStore.recordColorUse(custom2, at: trendBase.addingTimeInterval(offset * 86400))
    }
    trendStore.recordColorUse(custom3, at: trendBase.addingTimeInterval(-1 * 86400))
    let trend30 = ColorRankingPreferences(mode: .trend, trendWindowDays: 30)
    tb.expect(spColorArraysMatch(
        trendStore.rankedRecentColors(now: trendBase, preferences: trend30),
        [custom2, custom3, custom1]),
        "近期趋势 30 天：窗口内次数排序，窗口外按总次数兜底")
    let trend7 = ColorRankingPreferences(mode: .trend, trendWindowDays: 7)
    tb.expect(spColorArraysMatch(
        trendStore.rankedRecentColors(now: trendBase, preferences: trend7),
        [custom3, custom1, custom2]),
        "近期趋势 7 天：窗口内只剩 custom3，其余按总次数")
    var boundaryStore = ToolStyleStore()
    boundaryStore.recordColorUse(custom1, at: trendBase.addingTimeInterval(-30 * 86400))
    boundaryStore.recordColorUse(custom2, at: trendBase.addingTimeInterval(-31 * 86400))
    boundaryStore.recordColorUse(custom2, at: trendBase.addingTimeInterval(-32 * 86400))
    tb.expect(spColorArraysMatch(
        boundaryStore.rankedRecentColors(now: trendBase, preferences: trend30),
        [custom1, custom2]),
        "窗口边界：正好 30 天前算在窗口内，31 天前不算")

    // 显示上限 6 / 内部容量 16（LRU 淘汰）+ 时间戳裁剪 + 同色合并
    var capStore = ToolStyleStore()
    for i in 0..<7 {
        capStore.recordColorUse(NSColor(srgbRed: CGFloat(i) / 10, green: 0.5, blue: 0.25, alpha: 1),
                                at: t0.addingTimeInterval(Double(i + 1)))
    }
    tb.expectEqual(capStore.colorUsages.count, 7, "7 条使用记录都在跟踪容量内")
    let cappedRanked = capStore.rankedRecentColors(now: t0.addingTimeInterval(20), preferences: .default)
    tb.expectEqual(cappedRanked.count, 6, "常用色显示最多 6 个")
    tb.expect(spColorsMatch(cappedRanked.first ?? .black,
                            NSColor(srgbRed: 0.6, green: 0.5, blue: 0.25, alpha: 1)),
              "次数相同按最近使用降序：最新一条排第一")
    var lruStore = ToolStyleStore()
    for i in 0..<17 {
        lruStore.recordColorUse(NSColor(srgbRed: CGFloat(i) / 20, green: 0.1, blue: 0.6, alpha: 1),
                                at: t0.addingTimeInterval(Double(i + 1)))
    }
    tb.expectEqual(lruStore.colorUsages.count, 16, "超出 16 条按 LRU 淘汰")
    tb.expect(!lruStore.colorUsages.contains(where: {
        spColorsMatch($0.color, NSColor(srgbRed: 0, green: 0.1, blue: 0.6, alpha: 1))
    }), "LRU 淘汰最久没用的颜色（第 1 条被淘汰）")
    tb.expect(lruStore.colorUsages.contains(where: {
        spColorsMatch($0.color, NSColor(srgbRed: 16.0 / 20, green: 0.1, blue: 0.6, alpha: 1))
    }), "最新使用的颜色保留")
    var pruneStore = ToolStyleStore()
    pruneStore.recordColorUse(custom1, at: t0)
    pruneStore.recordColorUse(custom1, at: t0.addingTimeInterval(100 * 86400))
    tb.expectEqual(pruneStore.colorUsages.first?.totalCount, 2, "超出窗口的总使用次数仍保留")
    tb.expectEqual(pruneStore.colorUsages.first?.useTimestamps.count, 1, "超过 90 天的时间戳被裁掉")
    let mergedUsages = ToolStyleStore.normalizedColorUsages([
        ToolStyleStore.ColorUsage(color: custom1, totalCount: 2, lastUsedAt: t0, useTimestamps: [t0]),
        ToolStyleStore.ColorUsage(color: NSColor(srgbRed: 0.9002, green: 0.3, blue: 0.1, alpha: 1),
                                  totalCount: 1, lastUsedAt: t0.addingTimeInterval(10),
                                  useTimestamps: [t0.addingTimeInterval(10)])
    ])
    tb.expectEqual(mergedUsages.count, 1, "同色使用记录合并")
    tb.expectEqual(mergedUsages.first?.totalCount, 3, "同色合并次数相加")
    tb.expectEqual(mergedUsages.first?.useTimestamps.count, 2, "同色合并时间戳合并")
    tb.expect(mergedUsages.first?.lastUsedAt == t0.addingTimeInterval(10), "同色合并取较新的最近使用时间")

    // 持久化往返 + JSON 字段 + 旧 recentColors 迁移 + 坏数据回退
    var usageCycle = ToolStyleStore()
    usageCycle.recordColorUse(custom1, at: t0)
    usageCycle.recordColorUse(custom2, at: t0.addingTimeInterval(5))
    usageCycle.recordColorUse(custom1, at: t0.addingTimeInterval(10))
    let usageKey = "tShot.toolStyleStore.colorUsage"
    tb.expect(usageCycle.save(to: defaults, key: usageKey), "保存含颜色使用记录的快照")
    let usageLoaded = ToolStyleStore(persistingTo: defaults, key: usageKey)
    tb.expectEqual(usageLoaded.colorUsages.count, 2, "使用记录往返：2 条")
    tb.expectEqual(usageLoaded.colorUsages.first(where: { spColorsMatch($0.color, custom1) })?.totalCount, 2,
                   "使用记录往返：custom1 总次数 2")
    tb.expectEqual(usageLoaded.colorUsages.first(where: { spColorsMatch($0.color, custom1) })?.useTimestamps.count, 2,
                   "使用记录往返：custom1 时间戳 2 个")
    tb.expect(spColorArraysMatch(
        usageLoaded.rankedRecentColors(now: t0.addingTimeInterval(20), preferences: .default),
        [custom1, custom2]),
        "使用记录往返后排序一致")
    let usageJSON = defaults.data(forKey: usageKey)
        .flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    let usageArray = usageJSON?["colorUsages"] as? [[String: Any]]
    tb.expectEqual(usageArray?.count, 2, "快照 colorUsages 2 条")
    tb.expect(usageArray?.first?["count"] != nil && usageArray?.first?["lastUsedAt"] != nil
              && usageArray?.first?["uses"] != nil, "快照记录 count / lastUsedAt / uses")
    tb.expect(usageJSON?["recentColors"] == nil, "新快照不再写旧 recentColors 字段")
    defaults.removeObject(forKey: usageKey)

    let legacyUsageKey = "tShot.toolStyleStore.legacyUsage"
    let legacyUsageJSON = "{\"version\":1,\"styles\":{\"rectangle\":{\"r\":0.04,\"g\":0.52,\"b\":1,\"a\":1,\"lineWidth\":6}},\"textFontFamily\":\"Menlo\",\"lastTool\":\"rectangle\",\"recentColors\":[{\"r\":0.1,\"g\":0.4,\"b\":0.9,\"a\":1},{\"r\":0.9,\"g\":0.3,\"b\":0.1,\"a\":1}]}"
    defaults.set(Data(legacyUsageJSON.utf8), forKey: legacyUsageKey)
    let legacyUsage = ToolStyleStore(persistingTo: defaults, key: legacyUsageKey)
    tb.expectEqual(legacyUsage.colorUsages.count, 2, "旧 recentColors 迁移成 2 条使用记录")
    tb.expectEqual(legacyUsage.colorUsages.map(\.totalCount), [1, 1], "迁移记录 count = 1")
    tb.expect(spColorArraysMatch(
        legacyUsage.rankedRecentColors(now: Date(timeIntervalSince1970: 3_000_000_000),
                                       preferences: ColorRankingPreferences(mode: .recent, trendWindowDays: 30)),
        [custom2, custom1]),
        "迁移保留旧「最新在前」顺序（最近使用模式）")
    tb.expect(spColorArraysMatch(
        legacyUsage.rankedRecentColors(now: Date(timeIntervalSince1970: 3_000_000_000), preferences: .default),
        [custom2, custom1]),
        "迁移保留旧顺序（常用优先，次数与时间都打平前顺序一致）")
    tb.expectClose(legacyUsage.style(for: .rectangle).lineWidth, 6, "旧 recentColors 迁移不影响样式载入")
    defaults.removeObject(forKey: legacyUsageKey)

    let badUsageKey = "tShot.toolStyleStore.badUsage"
    let badUsageJSON = "{\"version\":1,\"styles\":{\"rectangle\":{\"r\":0.04,\"g\":0.52,\"b\":1,\"a\":1,\"lineWidth\":6}},\"textFontFamily\":\"Menlo\",\"lastTool\":\"rectangle\",\"colorUsages\":[{\"r\":0.9,\"g\":0.3,\"b\":0.1,\"a\":1,\"count\":0,\"lastUsedAt\":100,\"uses\":[]},{\"r\":0.1,\"g\":0.4,\"b\":0.9,\"a\":1,\"count\":2,\"lastUsedAt\":200,\"uses\":[200]}]}"
    defaults.set(Data(badUsageJSON.utf8), forKey: badUsageKey)
    let badUsage = ToolStyleStore(persistingTo: defaults, key: badUsageKey)
    tb.expectEqual(badUsage.colorUsages.count, 1, "坏条目（count 0）跳过，好的记录保留")
    tb.expect(spColorsMatch(badUsage.colorUsages.first?.color ?? .black, custom2), "保留的是一条 custom2 记录")
    tb.expectClose(badUsage.style(for: .rectangle).lineWidth, 6, "坏使用记录不影响样式载入")
    defaults.removeObject(forKey: badUsageKey)

    let wrongUsageKey = "tShot.toolStyleStore.wrongUsage"
    let wrongUsageJSON = "{\"version\":1,\"styles\":{\"rectangle\":{\"r\":0.04,\"g\":0.52,\"b\":1,\"a\":1,\"lineWidth\":6}},\"textFontFamily\":\"Menlo\",\"lastTool\":\"rectangle\",\"colorUsages\":\"oops\"}"
    defaults.set(Data(wrongUsageJSON.utf8), forKey: wrongUsageKey)
    let wrongUsage = ToolStyleStore(persistingTo: defaults, key: wrongUsageKey)
    tb.expect(wrongUsage.colorUsages.isEmpty, "colorUsages 字段类型不对 → 回退空")
    tb.expectClose(wrongUsage.style(for: .rectangle).lineWidth, 6, "colorUsages 坏类型不影响样式载入")
    defaults.removeObject(forKey: wrongUsageKey)

    // 排序偏好（ColorRankingPreferencesStore）：默认 / 往返 / 回退 / 窗口档位
    tb.expectEqual(ColorRankingPreferences.default, ColorRankingPreferences(mode: .frequent, trendWindowDays: 30),
                   "默认排序偏好：常用优先 + 30 天")
    tb.expectEqual(ColorRankingPreferences.trendWindowOptions, [7, 14, 30, 90],
                   "趋势窗口档位：7 / 14 / 30 / 90 天")
    tb.expectEqual(ColorRankingPreferences(mode: .trend, trendWindowDays: 45).trendWindowDays, 30,
                   "非预设窗口回退 30 天")
    let prefKey = "tShot.tests.colorRankingPreferences"
    ColorRankingPreferencesStore.clearPersistence(defaults: defaults, key: prefKey)
    tb.expectEqual(ColorRankingPreferencesStore.load(defaults: defaults, key: prefKey), .default,
                   "偏好缺失 → 默认")
    let trendPrefs = ColorRankingPreferences(mode: .trend, trendWindowDays: 90)
    ColorRankingPreferencesStore.save(trendPrefs, defaults: defaults, key: prefKey)
    tb.expectEqual(ColorRankingPreferencesStore.load(defaults: defaults, key: prefKey), trendPrefs,
                   "偏好往返一致")
    let prefData = ColorRankingPreferencesStore.snapshotData(trendPrefs)
    tb.expect(prefData != nil, "偏好快照可编码")
    tb.expectEqual(prefData.flatMap { ColorRankingPreferencesStore.preferences(from: $0) }, trendPrefs,
                   "偏好快照编解码往返")
    tb.expectEqual(ColorRankingPreferencesStore.preferences(from: Data("not json".utf8)), .default,
                   "坏 JSON 回退默认")
    tb.expectEqual(ColorRankingPreferencesStore.preferences(
        from: Data("{\"version\":1,\"mode\":\"weird\",\"trendWindowDays\":14}".utf8)),
        ColorRankingPreferences(mode: .frequent, trendWindowDays: 14),
        "未知模式回退常用优先（窗口保留 14 天）")
    tb.expectEqual(ColorRankingPreferencesStore.preferences(
        from: Data("{\"version\":99,\"mode\":\"recent\",\"trendWindowDays\":7}".utf8)), .default,
        "未知版本回退默认")
    tb.expectEqual(ColorRankingPreferencesStore.preferences(from: Data("{\"version\":1}".utf8)), .default,
                   "缺字段回退默认（常用优先 + 30 天）")
    ColorRankingPreferencesStore.clearPersistence(defaults: defaults, key: prefKey)
    tb.expectEqual(ColorRankingPreferencesStore.load(defaults: defaults, key: prefKey), .default,
                   "清除偏好 → 默认")

    // 「上一色」：点当前色换回上一色 / 按工具独立 / 拖动中间帧不记
    var prevStore = ToolStyleStore()
    prevStore.setColor(custom1, for: .rectangle)
    tb.expect(spColorsMatch(prevStore.colorAfterTapping(custom1, for: .rectangle), ToolStyleStore.defaultColor),
              "点当前色 → 换回上一色（默认色）")
    tb.expect(spColorsMatch(prevStore.colorAfterTapping(custom2, for: .rectangle), custom2),
              "点别的颜色 → 用点的颜色")
    tb.expect(spColorsMatch(prevStore.colorAfterTapping(custom1, for: .arrow), custom1),
              "上一色按工具独立（箭头没记录 → 用点的颜色）")
    prevStore.setColor(custom2, for: .rectangle, recordingPrevious: false)
    tb.expect(spColorsMatch(prevStore.colorAfterTapping(custom2, for: .rectangle), ToolStyleStore.defaultColor),
              "不记上一色时（色盘拖动中间帧）上一色保持不变")
    prevStore.rememberPreviousColor(custom2, for: .rectangle)
    tb.expect(spColorsMatch(prevStore.colorAfterTapping(custom2, for: .rectangle), ToolStyleStore.defaultColor),
              "记与当前色相同的上一色 → 忽略")
    prevStore.rememberPreviousColor(custom1, for: .rectangle)
    tb.expect(spColorsMatch(prevStore.colorAfterTapping(custom2, for: .rectangle), custom1),
              "色盘松手后上一色 = 拖动前的颜色")
    let toggledBack = prevStore.colorAfterTapping(custom2, for: .rectangle)
    prevStore.setColor(toggledBack, for: .rectangle)
    tb.expect(spColorsMatch(prevStore.colorAfterTapping(toggledBack, for: .rectangle), custom2),
              "换回上一色后再点当前色 → 切回另一色")

    if tb.failures == 0 {
        print("✅ StylePersistence \(tb.checks) 项断言全部通过")
    } else {
        print("❌ StylePersistence \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
