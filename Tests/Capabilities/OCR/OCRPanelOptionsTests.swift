import CoreGraphics
import Foundation

private let tb = TestBed("OCRPanelOptionsTests.swift")

// OCR 结果面板增强项（纯逻辑）单测：
// 1) 默认值（合段开、其余关）
// 2) 持久化往返 / 损坏回退 / 部分字段兼容 / 清除
// 3) 窗口层级策略（置顶 = .floating vs 默认高于遮罩）
// 4) 固定区域有效性判定 + 固定区域持久化
// 5) 确认 / Esc 后的去向（连续识别 / 固定区域 / 退出）
// 6) 顶部开关网格布局 + 按钮条最小宽度（固定区域动作行）
// 7) 新增 UIHelper 消息往返（ocrContinue / ocrReselect / ocrRecapture / ocrFixedRegionLost）

func runOCRPanelOptionsTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // 1) 默认值
    // ============================================================

    let defaults = OCRPanelPreferences.default
    tb.expectEqual(defaults.mergeParagraphs, true, "默认：智能合段 = 开")
    tb.expectEqual(defaults.punctuationMode, OCRPunctuationMode.none, "默认：标点模式 = 不转换")
    tb.expectEqual(defaults.alwaysOnTop, false, "默认：窗口置顶 = 关")
    tb.expectEqual(defaults.closeAfterCopy, false, "默认：拷贝后关闭 = 关")
    tb.expectEqual(defaults.continuousOCR, false, "默认：连续识别 = 关")
    tb.expectEqual(defaults.fixedRegion, false, "默认：固定区域 = 关")
    var custom = defaults
    custom.mergeParagraphs = false
    custom.punctuationMode = .chinese
    tb.expectEqual(custom.mergeParagraphs, false, "可改合段开关")
    tb.expectEqual(custom.punctuationMode, .chinese, "可改标点模式")

    // ============================================================
    // 2) 持久化
    // ============================================================

    let suiteName = "tShot.tests.ocrPanelOptions"
    guard let defaultsStore = UserDefaults(suiteName: suiteName) else {
        tb.expect(false, "应能创建测试 UserDefaults suite")
        return tb.failures
    }
    defaultsStore.removePersistentDomain(forName: suiteName)
    defer { defaultsStore.removePersistentDomain(forName: suiteName) }

    tb.expectEqual(OCRPanelPreferencesStore.load(defaults: defaultsStore), OCRPanelPreferences.default,
                   "没存过 → 默认")
    var saved = OCRPanelPreferences.default
    saved.mergeParagraphs = false
    saved.punctuationMode = .english
    saved.alwaysOnTop = true
    saved.closeAfterCopy = true
    saved.continuousOCR = true
    saved.fixedRegion = true
    OCRPanelPreferencesStore.save(saved, defaults: defaultsStore)
    tb.expectEqual(OCRPanelPreferencesStore.load(defaults: defaultsStore), saved, "全部开启 → 往返一致")
    saved.mergeParagraphs = true
    saved.continuousOCR = false
    OCRPanelPreferencesStore.save(saved, defaults: defaultsStore)
    tb.expectEqual(OCRPanelPreferencesStore.load(defaults: defaultsStore), saved,
                   "改回部分开关 → 二次保存往返一致")
    OCRPanelPreferencesStore.clearPersistence(defaults: defaultsStore)
    tb.expectEqual(OCRPanelPreferencesStore.load(defaults: defaultsStore), OCRPanelPreferences.default,
                   "clearPersistence → 回默认")

    // Data 层：空 / 坏 JSON / 未知版本 / 尾部垃圾 → nil 默认
    tb.expectEqual(OCRPanelPreferencesStore.preferences(fromSnapshot: nil), OCRPanelPreferences.default,
                   "空快照 → 默认")
    tb.expectEqual(OCRPanelPreferencesStore.preferences(fromSnapshot: Data("not json".utf8)), OCRPanelPreferences.default,
                   "坏 JSON → 默认")
    tb.expectEqual(OCRPanelPreferencesStore.preferences(fromSnapshot: Data(#"{"version":99,"mergeParagraphs":false}"#.utf8)),
                   OCRPanelPreferences.default, "未知版本 → 默认")
    tb.expectEqual(OCRPanelPreferencesStore.preferences(fromSnapshot: Data(#"{"version":1,"mergeParagraphs":false} trailing"#.utf8)),
                   OCRPanelPreferences.default, "尾部垃圾 → 默认")
    let encoded = OCRPanelPreferencesStore.snapshotData(saved) ?? Data()
    tb.expectEqual(OCRPanelPreferencesStore.preferences(fromSnapshot: encoded), saved, "snapshotData → 解码往返")

    // 老 / 部分快照：缺的字段回退默认，有的字段照读
    let partial = Data(#"{"version":1,"punctuationMode":"chinese"}"#.utf8)
    var expectedPartial = OCRPanelPreferences.default
    expectedPartial.punctuationMode = .chinese
    tb.expectEqual(OCRPanelPreferencesStore.preferences(fromSnapshot: partial), expectedPartial,
                   "部分快照：缺字段回退默认、已写字段照读")
    // 未知标点模式 → 回退默认（不转换），其余字段照读
    let unknownMode = Data(#"{"version":1,"punctuationMode":"klingon","alwaysOnTop":true}"#.utf8)
    var expectedUnknownMode = OCRPanelPreferences.default
    expectedUnknownMode.alwaysOnTop = true
    tb.expectEqual(OCRPanelPreferencesStore.preferences(fromSnapshot: unknownMode), expectedUnknownMode,
                   "未知标点模式 → 回退不转换")
    let partial2 = Data(#"{"version":1,"mergeParagraphs":false,"fixedRegion":true}"#.utf8)
    var expectedPartial2 = OCRPanelPreferences.default
    expectedPartial2.mergeParagraphs = false
    expectedPartial2.fixedRegion = true
    tb.expectEqual(OCRPanelPreferencesStore.preferences(fromSnapshot: partial2), expectedPartial2,
                   "部分快照 2：合段关 + 固定区域开")
    // 类型不对 → 整份回退默认
    tb.expectEqual(OCRPanelPreferencesStore.preferences(fromSnapshot: Data(#"{"version":1,"mergeParagraphs":"yes"}"#.utf8)),
                   OCRPanelPreferences.default, "字段类型不对 → 整份默认")
    // SnapshotValues 纯映射
    let values = OCRPanelPreferencesStore.SnapshotValues(mergeParagraphs: false, punctuationMode: "english",
                                                         alwaysOnTop: true, closeAfterCopy: nil,
                                                         continuousOCR: true, fixedRegion: true)
    let mapped = OCRPanelPreferencesStore.preferences(from: values)
    tb.expectEqual(mapped.mergeParagraphs, false, "SnapshotValues：mergeParagraphs = false")
    tb.expectEqual(mapped.punctuationMode, .english, "SnapshotValues：punctuationMode = english")
    tb.expectEqual(mapped.alwaysOnTop, true, "SnapshotValues：alwaysOnTop = true")
    tb.expectEqual(mapped.continuousOCR, true, "SnapshotValues：continuousOCR = true")
    tb.expectEqual(mapped.fixedRegion, true, "SnapshotValues：fixedRegion = true")
    var nilValues = OCRPanelPreferencesStore.SnapshotValues()
    nilValues.mergeParagraphs = nil
    tb.expectEqual(OCRPanelPreferencesStore.preferences(from: nilValues).mergeParagraphs, true,
                   "SnapshotValues：nil 合段回退默认开")

    // ============================================================
    // 3) 窗口层级策略
    // ============================================================

    tb.expectEqual(OCRPanelWindowPolicy.levelRaw(alwaysOnTop: false), 1001,
                   "默认：高于截图遮罩（screenSaver 1000 + 1）")
    tb.expectEqual(OCRPanelWindowPolicy.levelRaw(alwaysOnTop: true), 3,
                   "窗口置顶：NSWindow.Level.floating = 3")
    tb.expectEqual(OCRPanelWindowPolicy.aboveMaskLevelRaw, 1001, "aboveMaskLevelRaw = 1001")
    tb.expectEqual(OCRPanelWindowPolicy.floatingLevelRaw, 3, "floatingLevelRaw = 3")
    tb.expect(OCRPanelWindowPolicy.levelRaw(alwaysOnTop: true) != OCRPanelWindowPolicy.levelRaw(alwaysOnTop: false),
              "置顶开 / 关层级不同")

    // ============================================================
    // 4) 固定区域
    // ============================================================

    let mainScreen = OCRScreenGeometry(displayID: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
    let leftScreen = OCRScreenGeometry(displayID: 2, frame: CGRect(x: -1440, y: 0, width: 1440, height: 900))
    let screens = [mainScreen, leftScreen]
    let region = OCRFixedRegion(displayID: 1, rect: CGRect(x: 100, y: 200, width: 400, height: 120))
    tb.expectClose(region.rect.minX, 100, "固定区域 rect 还原 x")
    tb.expectClose(region.rect.width, 400, "固定区域 rect 还原宽")
    tb.expectEqual(OCRFixedRegionPolicy.validate(region, screens: screens), .valid, "屏上有区域 → valid")
    tb.expectEqual(OCRFixedRegionPolicy.validate(nil, screens: screens), .noRegion, "没存过 → noRegion")
    tb.expectEqual(OCRFixedRegionPolicy.validate(OCRFixedRegion(displayID: 9, rect: CGRect(x: 0, y: 0, width: 100, height: 100)),
                                                 screens: screens), .displayDisconnected, "屏已断开 → displayDisconnected")
    tb.expectEqual(OCRFixedRegionPolicy.validate(OCRFixedRegion(displayID: 1, rect: CGRect(x: 1800, y: 0, width: 300, height: 100)),
                                                 screens: screens), .outOfScreen, "一半在屏外 → outOfScreen")
    tb.expectEqual(OCRFixedRegionPolicy.validate(OCRFixedRegion(displayID: 1, rect: CGRect(x: 0, y: 0, width: 4, height: 100)),
                                                 screens: screens), .tooSmall, "宽 4 < 8 → tooSmall")
    tb.expectEqual(OCRFixedRegionPolicy.validate(OCRFixedRegion(displayID: 1, rect: CGRect(x: 0, y: 0, width: 100, height: 7)),
                                                 screens: screens), .tooSmall, "高 7 < 8 → tooSmall")
    tb.expectEqual(OCRFixedRegionPolicy.validate(OCRFixedRegion(displayID: 1, rect: CGRect(x: 0, y: 0, width: 8, height: 8)),
                                                 screens: screens), .valid, "正好 8×8 → valid")
    // 贴屏边（1pt 容差）
    tb.expectEqual(OCRFixedRegionPolicy.validate(OCRFixedRegion(displayID: 1, rect: CGRect(x: 0, y: 0, width: 1920, height: 1080)),
                                                 screens: screens), .valid, "整屏选区 → valid")
    tb.expectEqual(OCRFixedRegionPolicy.validate(OCRFixedRegion(displayID: 1, rect: CGRect(x: -0.5, y: 0, width: 100, height: 100)),
                                                 screens: screens), .valid, "1pt 以内越界容忍")
    tb.expectEqual(OCRFixedRegionPolicy.validate(OCRFixedRegion(displayID: 1, rect: CGRect(x: -3, y: 0, width: 100, height: 100)),
                                                 screens: screens), .outOfScreen, "超过 1pt 越界 → outOfScreen")
    // 副屏（负坐标）
    let leftRegion = OCRFixedRegion(displayID: 2, rect: CGRect(x: -1400, y: 100, width: 300, height: 200))
    tb.expectEqual(OCRFixedRegionPolicy.validate(leftRegion, screens: screens), .valid, "副屏负坐标区域 → valid")
    tb.expectEqual(OCRFixedRegionPolicy.validate(OCRFixedRegion(displayID: 2, rect: CGRect(x: 100, y: 100, width: 300, height: 200)),
                                                 screens: screens), .outOfScreen, "副屏区域的坐标不在副屏范围 → outOfScreen")
    // 非有限值
    tb.expectEqual(OCRFixedRegionPolicy.validate(OCRFixedRegion(displayID: 1, rect: CGRect(x: CGFloat.nan, y: 0, width: 100, height: 100)),
                                                 screens: screens), .outOfScreen, "NaN 坐标 → outOfScreen")
    tb.expectEqual(OCRFixedRegionPolicy.screen(matching: leftRegion, screens: screens), leftScreen,
                   "按 displayID 找到对应屏")

    // 固定区域持久化
    let regionSuite = "tShot.tests.ocrFixedRegion"
    guard let regionDefaults = UserDefaults(suiteName: regionSuite) else {
        tb.expect(false, "应能创建固定区域测试 UserDefaults suite")
        return tb.failures
    }
    regionDefaults.removePersistentDomain(forName: regionSuite)
    defer { regionDefaults.removePersistentDomain(forName: regionSuite) }

    tb.expect(OCRFixedRegionStore.load(defaults: regionDefaults) == nil, "没存过 → nil")
    OCRFixedRegionStore.save(leftRegion, defaults: regionDefaults)
    tb.expectEqual(OCRFixedRegionStore.load(defaults: regionDefaults), leftRegion, "固定区域往返一致")
    OCRFixedRegionStore.clearPersistence(defaults: regionDefaults)
    tb.expect(OCRFixedRegionStore.load(defaults: regionDefaults) == nil, "清除后 → nil")
    tb.expect(OCRFixedRegionStore.region(fromSnapshot: Data("bad".utf8)) == nil, "坏数据 → nil")
    tb.expect(OCRFixedRegionStore.region(fromSnapshot: Data(#"{"version":9,"displayID":1,"x":0,"y":0,"width":10,"height":10}"#.utf8)) == nil,
              "未知版本 → nil")
    tb.expectEqual(OCRFixedRegionStore.region(fromSnapshot: OCRFixedRegionStore.snapshotData(region)), region,
                   "snapshotData → 解码往返")

    // ============================================================
    // 5) 确认 / Esc 之后去哪儿
    // ============================================================

    var off = OCRPanelPreferences.default
    tb.expectEqual(OCRPanelFlowPolicy.afterConfirm(preferences: off, fixedRegionValid: false), .exit,
                   "连续识别关 → 确认后退出")
    off.closeAfterCopy = true
    tb.expectEqual(OCRPanelFlowPolicy.afterConfirm(preferences: off, fixedRegionValid: true), .exit,
                   "拷贝后关闭不改变去向（面板自行关窗）")
    var continuous = OCRPanelPreferences.default
    continuous.continuousOCR = true
    tb.expectEqual(OCRPanelFlowPolicy.afterConfirm(preferences: continuous, fixedRegionValid: false), .continueSelection,
                   "连续识别开 + 固定区域关 → 回选区继续")
    var continuousFixed = continuous
    continuousFixed.fixedRegion = true
    tb.expectEqual(OCRPanelFlowPolicy.afterConfirm(preferences: continuousFixed, fixedRegionValid: true),
                   .recaptureFixedRegion, "连续识别开 + 固定区域开 + 区域有效 → 重抓固定区域")
    tb.expectEqual(OCRPanelFlowPolicy.afterConfirm(preferences: continuousFixed, fixedRegionValid: false),
                   .fixedRegionLost, "连续识别开 + 固定区域开 + 区域失效 → 提示重选")
    var fixedOnly = OCRPanelPreferences.default
    fixedOnly.fixedRegion = true
    tb.expectEqual(OCRPanelFlowPolicy.afterConfirm(preferences: fixedOnly, fixedRegionValid: true), .exit,
                   "只开固定区域、没开连续识别 → 复制 / 关闭仍退出")
    tb.expectEqual(OCRPanelFlowPolicy.afterEscape(), .exit, "Esc 始终退出连续识别 / 关面板")

    // ============================================================
    // 6) 顶部开关网格 + 按钮条最小宽度
    // ============================================================

    tb.expectEqual(OCRPanelOptionsLayout.columns, 2, "开关网格 2 列")
    tb.expectEqual(OCRPanelOptionsLayout.rowCount(count: 0), 0, "0 个开关 = 0 行")
    tb.expectEqual(OCRPanelOptionsLayout.rowCount(count: 1), 1, "1 个开关 = 1 行")
    tb.expectEqual(OCRPanelOptionsLayout.rowCount(count: 2), 1, "2 个开关 = 1 行")
    tb.expectEqual(OCRPanelOptionsLayout.rowCount(count: 3), 2, "3 个开关 = 2 行")
    tb.expectEqual(OCRPanelOptionsLayout.rowCount(count: 6), 3, "6 个开关 = 3 行")
    tb.expectClose(OCRPanelOptionsLayout.height(count: 0), 0, "0 个开关高度 0")
    tb.expectClose(OCRPanelOptionsLayout.height(count: 6),
                   3 * OCRPanelOptionsLayout.checkboxHeight + 2 * OCRPanelOptionsLayout.rowGap,
                   "6 个开关高度 = 3 行高 + 2 个行间距")
    tb.expectClose(OCRPanelOptionsLayout.minimumWidth(),
                   12 * 2 + 2 * 112 + 8, "开关网格最小宽度 = 边距 + 两列最小宽 + 列间距")

    let panelWidth: CGFloat = 420
    let topY: CGFloat = 388
    let frames = OCRPanelOptionsLayout.frames(count: 6, panelWidth: panelWidth, topY: topY)
    tb.expectEqual(frames.count, 6, "6 个开关 6 个 frame")
    tb.expectClose(frames[0].minX, 12, "第 1 个开关贴左边距")
    tb.expectClose(frames[0].maxY, topY, "第 1 个开关顶部贴网格顶部")
    tb.expectClose(frames[0].height, 20, "开关高 20")
    tb.expectClose(frames[0].width, frames[1].width, "同一行两列等宽")
    tb.expectClose(frames[1].minX, frames[0].maxX + 8, "列间距 8")
    tb.expectClose(frames[1].maxX, panelWidth - 12, "右列贴右边距")
    tb.expectClose(frames[2].minX, frames[0].minX, "第 2 行第 1 列与第 1 行对齐")
    tb.expectClose(frames[2].maxY, frames[0].minY - 4, "行间距 4")
    tb.expectClose(frames[4].minY, topY - OCRPanelOptionsLayout.height(count: 6), "最后一行贴网格底部")
    // 互不重叠且都在面板内
    for i in 0..<frames.count {
        for j in (i + 1)..<frames.count {
            tb.expect(!frames[i].intersects(frames[j]), "开关 \(i) 与 \(j) 不重叠")
        }
        tb.expect(frames[i].minX >= 12 && frames[i].maxX <= panelWidth - 12, "开关 \(i) 在面板边距内")
    }
    tb.expectEqual(OCRPanelOptionsLayout.frames(count: 0, panelWidth: panelWidth, topY: topY).count, 0,
                   "0 个开关没有 frame")
    let oneRow = OCRPanelOptionsLayout.frames(count: 1, panelWidth: panelWidth, topY: topY)
    tb.expectClose(oneRow[0].maxY, topY, "1 个开关也贴顶部")

    // 按钮条：固定区域动作行不增加最小宽度（2 个动作按钮 = 最小 2 按钮宽），默认参数保持旧结果
    let baseTwo = OCRPanelButtonBar.mainPanelMinimumWidth(showsTranslateToggle: false, showsRefine: false, showsOpenLink: false)
    tb.expectClose(OCRPanelButtonBar.mainPanelMinimumWidth(showsTranslateToggle: false, showsRefine: false,
                                                           showsOpenLink: false, showsCancel: false,
                                                           showsFixedRegionActions: false),
                   baseTwo, "showsFixedRegionActions 默认 false → 结果不变")
    tb.expectClose(OCRPanelButtonBar.mainPanelMinimumWidth(showsTranslateToggle: false, showsRefine: false,
                                                           showsOpenLink: false, showsFixedRegionActions: true),
                   baseTwo, "固定区域动作行（2 按钮）不比基础按钮条宽")
    let fiveButtons = OCRPanelButtonBar.mainPanelMinimumWidth(showsTranslateToggle: true, showsRefine: true,
                                                              showsOpenLink: true, showsFixedRegionActions: true)
    tb.expectClose(fiveButtons,
                   OCRPanelButtonBar.minimumWidth(buttonCount: 5), "固定区域动作行不改变更宽按钮条的最小宽度")
    tb.expectEqual(OCRPanelButtonBar.fixedRegionActionCount, 2, "固定区域动作行 2 个按钮")

    // ============================================================
    // 7) UIHelper 新消息往返
    // ============================================================

    let continueMsg = UIHelperMessage(event: .ocrContinue, session: 4)
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(continueMsg)), continueMsg, "ocrContinue 事件往返")
    let reselectMsg = UIHelperMessage(event: .ocrReselect, session: 5)
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(reselectMsg)), reselectMsg, "ocrReselect 事件往返")
    let recaptureMsg = UIHelperMessage(event: .ocrRecapture, session: 6)
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(recaptureMsg)), recaptureMsg, "ocrRecapture 事件往返")
    let lost = UIHelperMessage(command: .ocrFixedRegionLost, session: 7, message: "固定区域已失效")
    tb.expectEqual(UIHelperWire.decode(line: UIHelperWire.encode(lost)), lost, "ocrFixedRegionLost 命令往返")
    tb.expectEqual(lost.command, .ocrFixedRegionLost, "ocrFixedRegionLost 命令解析")
    tb.expectEqual(continueMsg.event, .ocrContinue, "ocrContinue 事件解析")
    // 新事件不会和旧事件混淆
    tb.expect(UIHelperMessage(event: .ocrContinue, session: 1) != UIHelperMessage(event: .ocrContinue, session: 2),
              "连续识别事件按 session 配对")

    // ============================================================
    // 8) 连续识别（结果追加）文档状态机 OCRDocumentFlow
    // ============================================================

    func makeResult(_ texts: [String]) -> OCRResult {
        let lines = texts.enumerated().map { index, text in
            OCRTextLine(text: text, confidence: 1,
                        boundingBox: CGRect(x: 0.1, y: 0.9 - CGFloat(index) * 0.05,
                                            width: 0.8, height: 0.04))
        }
        return OCRResult(lines: lines, engine: "test")
    }

    var doc = OCRDocumentFlow()
    tb.expectEqual(doc.isEmpty, true, "空文档")
    tb.expectEqual(doc.combinedRawText, "", "空文档合并文本为空串")
    tb.expectEqual(doc.isAwaitingAccurate, false, "空文档不在等精确档")
    tb.expectEqual(doc.panelNotice, nil, "空文档无提示")

    // 8.1 两段追加：每次选区一个 segment，文本拼在一起
    let id1 = doc.beginSegment(result: makeResult(["第一块 快速"]), mergedText: "第一块 快速", pendingAccurate: true)
    tb.expectEqual(id1, 1, "第一段 id = 1")
    tb.expectEqual(doc.isAwaitingAccurate, true, "第一段等精确档")
    tb.expectEqual(doc.segments.count, 1, "追加一段后 1 段")
    let id2 = doc.beginSegment(result: makeResult(["第二块 快速"]), mergedText: "第二块 快速", pendingAccurate: true)
    tb.expectEqual(id2, 2, "第二段 id = 2")
    tb.expectEqual(doc.segments.count, 2, "追加两段 → 2 段")
    tb.expectEqual(doc.combinedRawText, "第一块 快速\n第二块 快速", "两段文本追加到同一份结果")
    tb.expectEqual(doc.combinedMergedText, "第一块 快速\n第二块 快速", "合段文本同样追加")
    tb.expectEqual(doc.activeSegmentID, 2, "只有最新一段是活跃 pending 段")

    // 8.2 精确档只替换它自己那一段，不动别的段
    let outcome2 = doc.accurateArrived(segmentID: id2, result: makeResult(["第二块 精确"]), mergedText: "第二块 精确")
    tb.expectEqual(outcome2, .applied(segmentID: 2), "第二段精确结果直接替换它自己")
    tb.expectEqual(doc.segment(1)?.rawText, "第一块 快速", "第一段文本不受第二段精确结果影响")
    tb.expectEqual(doc.segment(2)?.rawText, "第二块 精确", "第二段换成精确文本")
    tb.expectEqual(doc.combinedRawText, "第一块 快速\n第二块 精确", "合并文本只换第二段")
    tb.expectEqual(doc.segment(2)?.status, .final, "第二段终态")
    tb.expectEqual(doc.segment(1)?.status, .pendingAccurate, "第一段仍等精确档")
    tb.expectEqual(doc.accurateArrived(segmentID: 2, result: makeResult(["再来的"]), mergedText: "再来的"),
                   .ignored, "已终态的段再收精确结果 → ignored")
    tb.expectEqual(doc.accurateArrived(segmentID: 99, result: makeResult(["x"]), mergedText: "x"),
                   .ignored, "不存在的段 → ignored")

    // 8.3 第一段精确档（用户没动过）→ 只替换第一段
    let outcome1 = doc.accurateArrived(segmentID: id1, result: makeResult(["第一块 精确"]), mergedText: "第一块 精确")
    tb.expectEqual(outcome1, .applied(segmentID: 1), "第一段精确结果替换第一段")
    tb.expectEqual(doc.combinedRawText, "第一块 精确\n第二块 精确", "两段各自替换自己的部分")
    tb.expectEqual(doc.isAwaitingAccurate, false, "全部完成 → 不在等精确档")

    // 8.4 草稿保护按段：用户动了界面 → 只压着当前 pending 那一段
    doc.clear()
    let a = doc.beginSegment(result: makeResult(["AAA fast"]), mergedText: "AAA fast", pendingAccurate: true)
    let b = doc.beginSegment(result: makeResult(["BBB fast"]), mergedText: "BBB fast", pendingAccurate: true)
    doc.userDidEngage()   // 只影响当前活跃段 b
    let heldB = doc.accurateArrived(segmentID: b, result: makeResult(["BBB accurate"]), mergedText: "BBB accurate")
    tb.expectEqual(heldB, .held(segmentID: 2), "动过的段：精确结果先压着")
    tb.expectEqual(doc.segment(b)?.rawText, "BBB fast", "压着时不覆盖快速文本")
    tb.expectEqual(doc.segment(b)?.held != nil, true, "压着的精确结果已保存")
    tb.expectEqual(doc.hasHeldAccurate, true, "文档有压着的精确结果")
    tb.expectEqual(doc.panelNotice, "精确识别已完成，点「精确识别」替换当前文本", "面板提示点精确识别替换")
    // 没动过的段 a 精确结果照常替换
    let appliedA = doc.accurateArrived(segmentID: a, result: makeResult(["AAA accurate"]), mergedText: "AAA accurate")
    tb.expectEqual(appliedA, .applied(segmentID: 1), "没动过的段照常替换")
    tb.expectEqual(doc.combinedRawText, "AAA accurate\nBBB fast", "一段替换、一段保持快速文本")
    tb.expectEqual(doc.applyHeldAccurate(), 1, "点精确识别：换上一段压着的结果")
    tb.expectEqual(doc.combinedRawText, "AAA accurate\nBBB accurate", "换完后两段都是精确文本")
    tb.expectEqual(doc.hasHeldAccurate, false, "压着的结果已清空")
    tb.expectEqual(doc.segment(b)?.status, .final, "换完后该段终态")

    // 8.5 失败 / 取消按段 + 重试
    doc.clear()
    let f1 = doc.beginSegment(result: makeResult(["F1 fast"]), mergedText: "F1 fast", pendingAccurate: true)
    tb.expectEqual(doc.accurateFailed(segmentID: f1, message: "超时"), true, "失败按段记录")
    tb.expectEqual(doc.segment(f1)?.status, .failed, "失败段状态 failed")
    tb.expectEqual(doc.segment(f1)?.rawText, "F1 fast", "失败保留快速文本")
    tb.expectEqual(doc.panelNotice, "超时", "失败提示展示")
    tb.expectEqual(doc.accurateArrived(segmentID: f1, result: makeResult(["late"]), mergedText: "late"), .ignored,
                   "失败后迟到的精确结果 ignored")
    tb.expectEqual(doc.markRetry(segmentID: f1), true, "失败段可重试")
    tb.expectEqual(doc.segment(f1)?.status, .pendingAccurate, "重试后回到等精确档")
    tb.expectEqual(doc.isAwaitingAccurate, true, "重试中等精确档")
    tb.expectEqual(doc.userCancelled(segmentID: f1), true, "重试中可取消")
    tb.expectEqual(doc.segment(f1)?.status, .failed, "取消后 failed")
    tb.expectEqual(doc.panelNotice, "已取消精确识别，显示快速结果", "取消提示")
    tb.expectEqual(doc.userCancelled(segmentID: f1), false, "已取消再点取消无动作")
    tb.expectEqual(doc.failedSegmentIDs, [f1], "失败段列表")

    // 8.6 空精确结果 → 失败提示
    doc.clear()
    let e1 = doc.beginSegment(result: makeResult(["Empty fast"]), mergedText: "Empty fast", pendingAccurate: true)
    let emptyOutcome = doc.accurateArrived(segmentID: e1, result: makeResult([]), mergedText: "")
    tb.expectEqual(emptyOutcome, .failed(segmentID: 1, message: "精确识别没有识别到文字，仍显示快速结果"),
                   "精确档没识别到文字 → 保留快速结果")
    tb.expectEqual(doc.segment(e1)?.rawText, "Empty fast", "空精确结果不覆盖快速文本")

    // 8.7 不等待精确档的段 / promote / clear
    doc.clear()
    let s1 = doc.beginSegment(result: makeResult(["单段"]), mergedText: "单段", pendingAccurate: false)
    tb.expectEqual(doc.segment(s1)?.status, .final, "pendingAccurate=false → 直接终态")
    tb.expectEqual(doc.isAwaitingAccurate, false, "一次性段不在等精确档")
    doc.clear()
    doc.promote(result: makeResult(["已显示"]), rawText: "已显示", mergedText: "已显示")
    tb.expectEqual(doc.segments.count, 1, "promote：单次结果提升为第 0 段")
    tb.expectEqual(doc.segments.first?.id, 1, "promote 段 id = 1")
    tb.expectEqual(doc.combinedMergedText, "已显示", "promote 保留合段文本")
    doc.promote(result: makeResult(["重复"]), rawText: "重复", mergedText: "重复")
    tb.expectEqual(doc.segments.count, 1, "已有段时 promote 不重复添加")
    doc.clear()
    tb.expectEqual(doc.isEmpty, true, "clear 清空")

    // 8.8 条码 / 链接取最新有值的段
    doc.clear()
    doc.beginSegment(result: OCRResult(lines: [OCRTextLine(text: "text", confidence: 1,
                                                           boundingBox: CGRect(x: 0, y: 0, width: 1, height: 0.1))],
                                       engine: "test"), mergedText: "text", pendingAccurate: false)
    let qr = OCRBarcode(payload: "https://example.com/a", symbology: "VNBarcodeSymbologyQR",
                        boundingBox: CGRect(x: 0, y: 0, width: 0.2, height: 0.2))
    doc.beginSegment(result: OCRResult(lines: [], engine: "test", barcodes: [qr]),
                     mergedText: "https://example.com/a", pendingAccurate: false)
    tb.expectEqual(doc.latestLinkURL?.absoluteString, "https://example.com/a", "最新链接取有条码的段")
    tb.expectEqual(doc.latestIsBarcode, true, "最新段含条码")

    // 8.9 派生视图：每段只存 raw / 合段源文，显示文本每次从源文 + 合段开关 + 标点态重新派生
    doc.clear()
    let d1 = doc.beginSegment(result: makeResult(["你好, 世界."]), mergedText: "你好, 世界.",
                              pendingAccurate: true)
    tb.expectEqual(doc.derivedText(mergeParagraphs: false, punctuation: .none), "你好, 世界.",
                   "派生：原样")
    tb.expectEqual(doc.derivedText(mergeParagraphs: false, punctuation: .chinese), "你好，世界。",
                   "派生：中文标点")
    tb.expectEqual(doc.derivedText(mergeParagraphs: false, punctuation: .none), "你好, 世界.",
                   "派生：切回原样无损")
    tb.expectEqual(doc.derivedText(mergeParagraphs: false, punctuation: .english), "你好, 世界.",
                   "派生：英文标点不动中文行")
    // 精确结果替换这一段后，各态都按新源文重新派生
    let newResult = makeResult(["Hello，world。"])
    tb.expectEqual(doc.accurateArrived(segmentID: d1, result: newResult, mergedText: "Hello，world。"),
                   .applied(segmentID: d1), "精确结果应用到这一段")
    tb.expectEqual(doc.derivedText(mergeParagraphs: false, punctuation: .none), "Hello，world。",
                   "精确替换后原样态用新源文")
    tb.expectEqual(doc.derivedText(mergeParagraphs: false, punctuation: .english), "Hello, world.",
                   "精确替换后英文标点态用新源文重算")
    tb.expectEqual(doc.derivedText(mergeParagraphs: false, punctuation: .chinese), "Hello，world。",
                   "精确替换后中文标点态用新源文重算")
    // 合段源文与原始逐行源文不同时，合段开关往返切换
    doc.clear()
    doc.beginSegment(result: makeResult(["长行一", "长行二"]), mergedText: "长行一长行二", pendingAccurate: false)
    tb.expectEqual(doc.derivedText(mergeParagraphs: true, punctuation: .none), "长行一长行二",
                   "派生：合段开")
    tb.expectEqual(doc.derivedText(mergeParagraphs: false, punctuation: .none), "长行一\n长行二",
                   "派生：合段关回原始逐行")
    tb.expectEqual(doc.derivedText(mergeParagraphs: true, punctuation: .none), "长行一长行二",
                   "派生：再打开合段仍无损")
    // 精确结果压着（用户动过）时，派生文本仍读快速源文，直到用户点精确识别
    doc.clear()
    let heldSeg = doc.beginSegment(result: makeResult(["Fast，text。"]), mergedText: "Fast，text。",
                                   pendingAccurate: true)
    doc.userDidEngage()
    tb.expectEqual(doc.accurateArrived(segmentID: heldSeg, result: makeResult(["Accurate，text。"]),
                                       mergedText: "Accurate，text。"),
                   .held(segmentID: heldSeg), "动过的段精确结果压着")
    tb.expectEqual(doc.derivedText(mergeParagraphs: false, punctuation: .english), "Fast, text.",
                   "压着时派生仍用快速源文（各态照算）")
    tb.expectEqual(doc.applyHeldAccurate(), 1, "点精确识别换上压着的精确结果")
    tb.expectEqual(doc.derivedText(mergeParagraphs: false, punctuation: .english), "Accurate, text.",
                   "换上后派生按精确源文重算")

    if tb.failures == 0 {
        print("✅ OCRPanelOptions \(tb.checks) 项断言全部通过")
    } else {
        print("❌ OCRPanelOptions \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
