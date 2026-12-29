import Foundation

private let tb = TestBed("MicrophoneDevicePickerTests.swift")

private func mic(_ id: String, _ name: String) -> MicrophoneDevice {
    MicrophoneDevice(id: id, name: name)
}

/// 设置 → 录屏 → 「麦克风设备」下拉的异步加载状态机：
/// 首屏占位 → 后台结果回填 → 过期代次丢弃 → 加载期间改选保持 → 空列表 / 已断开行为。
func runMicrophoneDevicePickerTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    typealias State = MicrophoneDevicePickerState
    typealias Entry = MicrophoneDevicePickerState.Entry
    let defaultTitle = L10n.t("系统默认", "System Default")
    let disconnectedTitle = L10n.t("已断开的麦克风", "Disconnected microphone")
    let loadingTitle = L10n.t("正在读取麦克风…", "Reading microphones…")

    // ============================================================
    // MARK: - 1) 首屏立即渲染：系统默认 + 已选（占位 / 上次已知列表 / 已断开）
    // ============================================================

    // 没选过设备、也没枚举过：只有「系统默认」，选中 0
    var s = State(selectedID: nil, devices: nil)
    tb.expectEqual(s.entries.count, 1, "未选设备 + 列表未知 → 只有系统默认")
    tb.expectEqual(s.entries[0], Entry(id: nil, title: defaultTitle, isPlaceholder: false), "首项 = 系统默认（非占位）")
    tb.expectEqual(s.selectedIndex, 0, "默认选中系统默认")
    tb.expectEqual(State().entries, s.entries, "默认构造与 (nil, nil) 一致")

    // 选过设备、列表还没枚举过：系统默认 + 已选占位项（不跳回系统默认）
    s = State(selectedID: "mic-a", devices: nil)
    tb.expectEqual(s.entries.count, 2, "已选 + 列表未知 → 系统默认 + 占位")
    tb.expectEqual(s.entries[1], Entry(id: "mic-a", title: loadingTitle, isPlaceholder: true), "占位项用「正在读取麦克风…」")
    tb.expectEqual(s.selectedIndex, 1, "占位期间选中仍是已选设备")
    tb.expectEqual(s.entries.firstIndex(where: { $0.isPlaceholder }), 1, "只有已选占位项标 isPlaceholder")

    // 进程内已有上次已知列表（缓存命中）：立即完整呈现，无占位
    s = State(selectedID: "mic-a", devices: [mic("mic-a", "内置麦克风"), mic("mic-b", "USB 麦克风")])
    tb.expectEqual(s.entries.map(\.id), [nil, "mic-a", "mic-b"], "缓存命中：系统默认 + 系统顺序设备")
    tb.expectEqual(s.entries.map(\.title), [defaultTitle, "内置麦克风", "USB 麦克风"], "缓存命中：设备名原样")
    tb.expectEqual(s.entries.contains(where: { $0.isPlaceholder }), false, "缓存命中：没有占位项")
    tb.expectEqual(s.selectedIndex, 1, "缓存命中：选中已选设备")

    // 设备顺序按传入顺序（系统顺序）保留
    s = State(selectedID: "mic-b", devices: [mic("mic-b", "B"), mic("mic-a", "A")])
    tb.expectEqual(s.entries.map(\.id), [nil, "mic-b", "mic-a"], "设备顺序不重排")
    tb.expectEqual(s.selectedIndex, 1, "选中跟着 id 走，不按名字排")

    // 已选设备不在已知列表里：保留一条「已断开的麦克风」（与旧同步逻辑一致）
    s = State(selectedID: "gone", devices: [mic("mic-a", "A")])
    tb.expectEqual(s.entries.count, 3, "已选不在列表 → 追加已断开项")
    tb.expectEqual(s.entries[2], Entry(id: "gone", title: disconnectedTitle, isPlaceholder: false), "已断开项文案与 id")
    tb.expectEqual(s.selectedIndex, 2, "选中已断开项，不跳回默认")
    tb.expectEqual(s.entries.contains(where: { $0.isPlaceholder }), false, "已断开项不是占位（是最终结论）")

    // 没选设备 + 有列表：不追加
    s = State(selectedID: nil, devices: [mic("mic-a", "A")])
    tb.expectEqual(s.entries.map(\.id), [nil, "mic-a"], "未选设备不追加已断开项")
    tb.expectEqual(s.selectedIndex, 0, "选中系统默认")

    // ============================================================
    // MARK: - 2) 后台结果回填（apply）
    // ============================================================

    s = State(selectedID: "mic-a", devices: nil)
    let token1 = s.beginLoad()
    tb.expect(token1 > 0, "beginLoad 返回正 token")
    let result1 = s.apply(devices: [mic("mic-a", "内置麦克风"), mic("mic-b", "USB 麦克风")], token: token1)
    tb.expectEqual(result1, .applied(changed: true), "首轮回填：占位换真实设备 → changed")
    tb.expectEqual(s.entries.map(\.title), [defaultTitle, "内置麦克风", "USB 麦克风"], "回填后显示真实设备名")
    tb.expectEqual(s.entries.contains(where: { $0.isPlaceholder }), false, "回填后没有占位项")
    tb.expectEqual(s.selectedIndex, 1, "回填后仍选中已选设备")

    // 同一份列表再回填一轮（每次切页都会后台刷新一次）：条目不变 → changed = false（UI 不必重填下拉）
    let token2 = s.beginLoad()
    let result2 = s.apply(devices: [mic("mic-a", "内置麦克风"), mic("mic-b", "USB 麦克风")], token: token2)
    tb.expectEqual(result2, .applied(changed: false), "同列表刷新 → changed=false")
    tb.expectEqual(s.entries.map(\.id), [nil, "mic-a", "mic-b"], "刷新后条目不变")

    // 列表变了（拔掉一个）：changed = true
    let token3 = s.beginLoad()
    tb.expectEqual(s.apply(devices: [mic("mic-a", "内置麦克风")], token: token3), .applied(changed: true),
                   "设备拔掉 → changed=true")
    tb.expectEqual(s.entries.map(\.id), [nil, "mic-a"], "列表跟着缩减")

    // 空列表（没有声卡 / 拿不到权限）：只剩系统默认；已选设备按「已断开」保留（与旧行为一致）
    var empty = State(selectedID: nil, devices: nil)
    let emptyTokenNil = empty.beginLoad()
    tb.expectEqual(empty.apply(devices: [], token: emptyTokenNil), .applied(changed: false),
                   "未选设备：空列表与首屏一致 → changed=false")
    tb.expectEqual(empty.entries.map(\.id), [nil], "空列表 + 未选：只有系统默认")

    var emptySelected = State(selectedID: "mic-a", devices: nil)
    let emptyTokenSelected = emptySelected.beginLoad()
    tb.expectEqual(emptySelected.apply(devices: [], token: emptyTokenSelected), .applied(changed: true),
                   "已选设备：占位 → 已断开 → changed=true")
    tb.expectEqual(emptySelected.entries.count, 2, "空列表 + 已选：系统默认 + 已断开")
    tb.expectEqual(emptySelected.entries[1], Entry(id: "mic-a", title: disconnectedTitle, isPlaceholder: false),
                   "空列表 + 已选：占位换成「已断开的麦克风」")
    tb.expectEqual(emptySelected.selectedIndex, 1, "空列表 + 已选：仍选中已断开项")

    // 回填时已选设备存在：真实设备名替换已断开项，不重复
    let reToken = emptySelected.beginLoad()
    tb.expectEqual(emptySelected.apply(devices: [mic("mic-a", "内置麦克风")], token: reToken), .applied(changed: true),
                   "设备回来：已断开 → 真实设备 → changed=true")
    tb.expectEqual(emptySelected.entries.map(\.id), [nil, "mic-a"], "设备回来：不重复追加")
    tb.expectEqual(emptySelected.entries[1].title, "内置麦克风", "设备回来：显示真实名字")
    tb.expectEqual(emptySelected.selectedIndex, 1, "设备回来：选中不变")

    // ============================================================
    // MARK: - 3) 过期结果丢弃（代次 token）
    // ============================================================

    // 切走 / 关窗：invalidate 之后的在途结果作废，状态不动
    var stale = State(selectedID: "mic-a", devices: nil)
    let staleToken = stale.beginLoad()
    stale.invalidate()
    let beforeStale = stale.entries
    tb.expectEqual(stale.apply(devices: [mic("mic-a", "内置麦克风")], token: staleToken), .stale,
                   "invalidate 后的旧结果 → stale")
    tb.expectEqual(stale.entries, beforeStale, "stale 结果不改条目（仍是占位）")
    tb.expect(stale.devices == nil, "stale 结果不写 devices")

    // 页面重建（reset）：旧 token 作废，新结果才采纳
    var rebuilt = State(selectedID: "mic-a", devices: nil)
    let oldToken = rebuilt.beginLoad()
    rebuilt.reset(selectedID: "mic-b", devices: [mic("mic-a", "A"), mic("mic-b", "B")])
    tb.expectEqual(rebuilt.entries.map(\.id), [nil, "mic-a", "mic-b"], "reset 带入已知列表立即渲染")
    tb.expectEqual(rebuilt.selectedIndex, 2, "reset 带入新已选")
    tb.expectEqual(rebuilt.apply(devices: [mic("mic-a", "A")], token: oldToken), .stale,
                   "reset 前的旧结果 → stale")
    tb.expectEqual(rebuilt.entries.map(\.id), [nil, "mic-a", "mic-b"], "stale 结果不覆盖 reset 的已知列表")
    let newToken = rebuilt.beginLoad()
    tb.expectEqual(rebuilt.apply(devices: [mic("mic-a", "A")], token: newToken), .applied(changed: true),
                   "reset 后的新结果 → 采纳")
    tb.expectEqual(rebuilt.devices?.map(\.id), ["mic-a"], "新结果写进已知列表（mic-b 已拔掉）")
    tb.expectEqual(rebuilt.entries.map(\.id), [nil, "mic-a", "mic-b"], "新列表里没有 mic-b → 追加已断开项")
    tb.expectEqual(rebuilt.entries.last?.title, disconnectedTitle, "已选 mic-b 按「已断开的麦克风」保留")
    tb.expectEqual(rebuilt.selectedIndex, 2, "仍选中已断开的 mic-b")

    // 两轮重叠：先发的先回（乱序到达）也不采纳
    var overlap = State(selectedID: nil, devices: nil)
    let firstToken = overlap.beginLoad()
    let secondToken = overlap.beginLoad()
    tb.expect(secondToken > firstToken, "重复 beginLoad 代次递增")
    tb.expectEqual(overlap.apply(devices: [mic("old", "旧")], token: firstToken), .stale, "先发的旧轮 → stale")
    tb.expectEqual(overlap.apply(devices: [mic("new", "新")], token: secondToken), .applied(changed: true),
                   "最新一轮 → 采纳")
    tb.expectEqual(overlap.entries.map(\.id), [nil, "new"], "只采纳最新一轮的列表")
    tb.expectEqual(overlap.apply(devices: [mic("bad", "Bad")], token: secondToken + 1), .stale,
                   "未来代次（伪造 token）也丢弃")

    // invalidate 幂等：多次 invalidate 之后旧结果照样 stale
    var multi = State(selectedID: nil, devices: nil)
    let multiToken = multi.beginLoad()
    multi.invalidate()
    multi.invalidate()
    tb.expectEqual(multi.apply(devices: [mic("a", "A")], token: multiToken), .stale, "多次 invalidate 后旧结果仍 stale")
    tb.expectEqual(multi.entries.map(\.id), [nil], "状态不动")

    // ============================================================
    // MARK: - 4) 加载期间改选保持（不覆盖用户选择）
    // ============================================================

    // 用户在枚举回来之前改选另一台设备：回填后按新选择选中
    var picked = State(selectedID: "mic-a", devices: nil)
    let pickedToken = picked.beginLoad()
    picked.select(id: "mic-b")
    tb.expectEqual(picked.selectedID, "mic-b", "改选立刻记到状态机")
    tb.expectEqual(picked.apply(devices: [mic("mic-a", "内置麦克风"), mic("mic-b", "USB 麦克风")], token: pickedToken),
                   .applied(changed: true), "回填采纳")
    tb.expectEqual(picked.selectedIndex, 2, "回填后选中用户改选的 mic-b")
    tb.expectEqual(picked.entries[picked.selectedIndex].id, "mic-b", "选中项 id = 用户新选择")
    tb.expectEqual(picked.selectedID, "mic-b", "selectedID 不被旧值覆盖")

    // 用户在枚举回来之前改回「系统默认」
    var pickedDefault = State(selectedID: "mic-a", devices: nil)
    let defaultToken = pickedDefault.beginLoad()
    pickedDefault.select(id: nil)
    pickedDefault.apply(devices: [mic("mic-a", "A"), mic("mic-b", "B")], token: defaultToken)
    tb.expectEqual(pickedDefault.selectedID, nil, "改回系统默认：selectedID = nil")
    tb.expectEqual(pickedDefault.selectedIndex, 0, "改回系统默认：选中下标 0")
    tb.expectEqual(pickedDefault.entries.map(\.id), [nil, "mic-a", "mic-b"], "系统默认不会被当成「已断开」追加")

    // 用户在下拉里选了一个设备列表里没有的 id（比如枚举回来发现设备刚拔掉）
    var pickedGhost = State(selectedID: "mic-a", devices: nil)
    let ghostToken = pickedGhost.beginLoad()
    pickedGhost.select(id: "mic-ghost")
    pickedGhost.apply(devices: [mic("mic-a", "A"), mic("mic-b", "B")], token: ghostToken)
    tb.expectEqual(pickedGhost.entries.map(\.id), [nil, "mic-a", "mic-b", "mic-ghost"], "改选的未知设备按已断开追加")
    tb.expectEqual(pickedGhost.selectedIndex, 3, "选中这个已断开的新选择")

    // 加载期间用户选了本来就在列表里的同一台设备（点开下拉又选了原值）：选中不变
    var same = State(selectedID: "mic-a", devices: nil)
    let sameToken = same.beginLoad()
    same.select(id: "mic-a")
    tb.expectEqual(same.apply(devices: [mic("mic-a", "内置麦克风")], token: sameToken), .applied(changed: true),
                   "回填采纳（占位 → 真名）")
    tb.expectEqual(same.selectedIndex, 1, "选中仍是 mic-a")

    // 用户改选后页面重建：reset 带入的是当时的最新选择（下一次 buildPage 读 store 的口径）
    var rebuiltPicked = State(selectedID: "mic-a", devices: nil)
    _ = rebuiltPicked.beginLoad()
    rebuiltPicked.select(id: "mic-b")
    rebuiltPicked.reset(selectedID: rebuiltPicked.selectedID, devices: [mic("mic-a", "A"), mic("mic-b", "B")])
    tb.expectEqual(rebuiltPicked.selectedIndex, 2, "重建沿用最新的 selectedID")

    // select 不影响条目的内容（只影响选中下标）
    var onlySelect = State(selectedID: "mic-a", devices: [mic("mic-a", "A"), mic("mic-b", "B")])
    let entriesBeforeSelect = onlySelect.entries
    onlySelect.select(id: "mic-b")
    tb.expectEqual(onlySelect.entries, entriesBeforeSelect, "select 只改选中，不改条目")
    tb.expectEqual(onlySelect.selectedIndex, 2, "select 后选中下标跟着变")

    // ============================================================
    // MARK: - 5) 新文案「正在读取麦克风…」9 种语言译文齐全
    // ============================================================

    let loadingKey = "正在读取麦克风…\u{1F}Reading microphones…"
    var allTranslated = true
    for lang in L10nCatalog.languages {
        guard let value = L10nCatalog.translation(for: loadingKey, language: lang),
              !value.isEmpty, value != "Reading microphones…" else {
            allTranslated = false
            continue
        }
    }
    tb.expect(allTranslated, "「正在读取麦克风…」9 种语言均有译文（不回退英文）")

    if tb.failures == 0 {
        print("✅ 设置页麦克风设备异步加载 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 设置页麦克风设备异步加载 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
