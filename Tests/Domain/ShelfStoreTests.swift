import CoreGraphics
import Foundation

// 截图暂存（ShelfStore）单测：张数配置夹取 / 存取顺序 / 超上限淘汰 / 删文件 / 索引损坏回退
private var shelfFailures = 0
private var shelfChecks = 0

private func shExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    shelfChecks += 1
    if !condition {
        shelfFailures += 1
        print("  ✗ ShelfStoreTests.swift:\(line)  \(message)")
    }
}

private func shExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    shExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

/// 通知回调计数盒（类引用避免闭包捕获可变局部变量）
private final class ShelfChangeCounter {
    var count = 0
}

/// 生成一张确定性的纯色/条纹 CGImage（宽高像素）
private func shMakeImage(width: Int, height: Int, seed: Int = 0) -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            bytes[i] = UInt8((x * 7 + seed * 31) % 251)
            bytes[i + 1] = UInt8((y * 5 + seed * 17) % 251)
            bytes[i + 2] = UInt8((x + y + seed * 13) % 251)
            bytes[i + 3] = 255
        }
    }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
}

func runShelfStoreTests() -> Int {
    shelfFailures = 0
    shelfChecks = 0

    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("tShot-shelf-tests-\(UUID().uuidString)", isDirectory: true)
    let dir = root.appendingPathComponent("shelf", isDirectory: true)
    defer { try? fm.removeItem(at: root) }

    // ============================================================
    // MARK: - 最多保存张数配置（1–30，默认 10）
    // ============================================================

    shExpectEqual(ShelfStore.clampedMaxCount(0), 1, "0 → 夹到 1")
    shExpectEqual(ShelfStore.clampedMaxCount(-5), 1, "负数 → 夹到 1")
    shExpectEqual(ShelfStore.clampedMaxCount(1), 1, "1 → 1")
    shExpectEqual(ShelfStore.clampedMaxCount(15), 15, "15 → 15")
    shExpectEqual(ShelfStore.clampedMaxCount(30), 30, "30 → 30")
    shExpectEqual(ShelfStore.clampedMaxCount(31), 30, "31 → 夹到 30")

    let suiteName = "tShot.tests.shelfStore"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)

    shExpectEqual(ShelfStore.loadMaxCount(defaults: defaults), 10, "没配过 → 默认 10 张")
    ShelfStore.saveMaxCount(25, defaults: defaults)
    shExpectEqual(ShelfStore.loadMaxCount(defaults: defaults), 25, "存 25 → 读回 25")
    ShelfStore.saveMaxCount(99, defaults: defaults)
    shExpectEqual(ShelfStore.loadMaxCount(defaults: defaults), 30, "存 99 → 读回夹到 30")
    ShelfStore.saveMaxCount(0, defaults: defaults)
    shExpectEqual(ShelfStore.loadMaxCount(defaults: defaults), 1, "存 0 → 读回夹到 1")
    defaults.removePersistentDomain(forName: suiteName)

    // ============================================================
    // MARK: - 空目录 / 索引缺失 / 索引损坏
    // ============================================================

    let store = ShelfStore(directory: dir)
    shExpectEqual(store.entries().count, 0, "目录不存在 → 空列表")
    shExpect(store.image(id: "nope") == nil, "查不存在的 id → nil")
    shExpectEqual(store.remove(id: "nope"), false, "删不存在的 id → false")

    // ============================================================
    // MARK: - 存入 / 元数据 / 读回图片
    // ============================================================

    let imgA = shMakeImage(width: 40, height: 24, seed: 1)
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let entryA = store.add(image: imgA, pointSize: CGSize(width: 20, height: 12), createdAt: t0, maxCount: 10)
    shExpect(entryA != nil, "存入成功返回条目")
    guard let a = entryA else {
        print("❌ 截图暂存 \(shelfFailures)/\(shelfChecks) 项断言失败")
        return shelfFailures
    }
    shExpectEqual(a.pixelWidth, 40, "像素宽 40")
    shExpectEqual(a.pixelHeight, 24, "像素高 24")
    shExpectEqual(a.pointWidth, 20, "点宽 20")
    shExpectEqual(a.pointHeight, 12, "点高 12")
    shExpectEqual(a.pointSize, CGSize(width: 20, height: 12), "pointSize 换算")
    shExpectEqual(a.createdAt, t0, "创建时间原样保存")
    shExpect(fm.fileExists(atPath: dir.appendingPathComponent(a.fileName).path), "PNG 文件已写盘")
    shExpectEqual(store.entries().count, 1, "索引里 1 条")

    let loaded = store.image(for: a)
    shExpect(loaded != nil, "按条目读回图片")
    shExpectEqual(loaded?.width ?? -1, 40, "读回像素宽 40")
    shExpectEqual(loaded?.height ?? -1, 24, "读回像素高 24")
    shExpect(store.image(id: a.id) != nil, "按 id 读回图片")

    // pointSize 传 .zero → 按 1/2 像素尺寸兜底
    let imgB = shMakeImage(width: 60, height: 30, seed: 2)
    let entryB = store.add(image: imgB, pointSize: .zero, createdAt: t0.addingTimeInterval(60), maxCount: 10)
    shExpectEqual(entryB?.pointSize, CGSize(width: 30, height: 15), "pointSize 为 0 → 像素 / 2 兜底")
    shExpectEqual(store.entries().map(\.id), [entryB?.id ?? "", a.id], "最新在前")

    // ============================================================
    // MARK: - 超上限淘汰（最新在前，丢最旧 + 删文件）
    // ============================================================

    let cap = ShelfStore(directory: root.appendingPathComponent("cap", isDirectory: true))
    let capT = Date(timeIntervalSince1970: 1_700_100_000)
    let e1 = cap.add(image: shMakeImage(width: 10, height: 10, seed: 1), pointSize: CGSize(width: 5, height: 5), createdAt: capT, maxCount: 2)!
    let e2 = cap.add(image: shMakeImage(width: 10, height: 10, seed: 2), pointSize: CGSize(width: 5, height: 5), createdAt: capT.addingTimeInterval(1), maxCount: 2)!
    let e3 = cap.add(image: shMakeImage(width: 10, height: 10, seed: 3), pointSize: CGSize(width: 5, height: 5), createdAt: capT.addingTimeInterval(2), maxCount: 2)!
    shExpectEqual(cap.entries().map(\.id), [e3.id, e2.id], "上限 2：保留最新两张，顺序最新在前")
    shExpect(!fm.fileExists(atPath: cap.directory.appendingPathComponent(e1.fileName).path), "被淘汰的最旧文件已删")
    shExpect(fm.fileExists(atPath: cap.directory.appendingPathComponent(e3.fileName).path), "最新文件还在")

    // 上限 1：只留最新一张
    let one = cap.add(image: shMakeImage(width: 10, height: 10, seed: 4), pointSize: CGSize(width: 5, height: 5),
                      createdAt: capT.addingTimeInterval(3), maxCount: 1)!
    shExpectEqual(cap.entries().map(\.id), [one.id], "上限 1：只留最新一张")

    // ============================================================
    // MARK: - 删除单条 / 清空
    // ============================================================

    shExpectEqual(store.remove(id: a.id), true, "删掉第一条 → true")
    shExpect(!fm.fileExists(atPath: dir.appendingPathComponent(a.fileName).path), "删条同时删文件")
    shExpectEqual(store.entries().map(\.id), [entryB?.id ?? ""], "索引只剩第二条")
    shExpectEqual(store.remove(id: a.id), false, "重复删 → false")

    store.clear()
    shExpectEqual(store.entries().count, 0, "清空后 0 条")
    shExpect(!fm.fileExists(atPath: dir.appendingPathComponent(entryB?.fileName ?? "").path), "清空同时删文件")

    // ============================================================
    // MARK: - 索引损坏回退（不崩）
    // ============================================================

    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    try? Data("not json".utf8).write(to: dir.appendingPathComponent("index.json"))
    shExpectEqual(store.entries().count, 0, "索引损坏 → 当空列表")
    let afterCorrupt = store.add(image: imgA, pointSize: CGSize(width: 20, height: 12), createdAt: t0, maxCount: 5)
    shExpect(afterCorrupt != nil, "损坏后仍能继续存入")
    shExpectEqual(store.entries().count, 1, "损坏后新索引 1 条")

    // 默认目录路径以 tShot/shelf 结尾
    let defPath = ShelfStore.defaultDirectory.path
    shExpect(defPath.hasSuffix("/tShot/shelf"), "默认目录在 Application Support/tShot/shelf")

    // ============================================================
    // MARK: - 变更通知（历史截图窗口等视图据此实时刷新）
    // ============================================================

    let notifyDir = root.appendingPathComponent("notify", isDirectory: true)
    let notifyStore = ShelfStore(directory: notifyDir)
    let changeCounter = ShelfChangeCounter()
    let observer = NotificationCenter.default.addObserver(
        forName: ShelfStore.didChangeNotification, object: nil, queue: nil
    ) { _ in
        changeCounter.count += 1
    }
    defer { NotificationCenter.default.removeObserver(observer) }

    let added = notifyStore.add(image: imgA, pointSize: CGSize(width: 20, height: 12),
                                createdAt: t0, maxCount: 5)
    shExpect(added != nil, "通知测试：存入成功")
    shExpectEqual(changeCounter.count, 1, "存入新截图发一次变更通知")
    shExpectEqual(notifyStore.remove(id: "missing"), false, "通知测试：删不存在的 id 返回 false")
    shExpectEqual(changeCounter.count, 1, "删除不存在的条目不发通知")
    if let added {
        shExpectEqual(notifyStore.remove(id: added.id), true, "通知测试：删除成功")
        shExpectEqual(changeCounter.count, 2, "删除成功发一次变更通知")
    }
    notifyStore.clear()
    shExpectEqual(changeCounter.count, 3, "清空发一次变更通知")

    // ============================================================
    // MARK: - 复用已编码 PNG 入库（复制到剪贴板顺手复用，不再整幅重编码）
    // ============================================================

    let reuseStore = ShelfStore(directory: root.appendingPathComponent("reuse", isDirectory: true))
    let reuseImage = shMakeImage(width: 30, height: 16, seed: 5)
    if let png = ScreenshotOutput.pngData(reuseImage) {
        let reused = reuseStore.add(pngData: png, pixelWidth: 30, pixelHeight: 16,
                                    pointSize: CGSize(width: 15, height: 8),
                                    createdAt: t0, maxCount: 5)
        shExpect(reused != nil, "复用 PNG 数据入库成功")
        shExpectEqual(reused?.pointSize, CGSize(width: 15, height: 8), "复用 PNG 的点尺寸原样保存")
        let back = reuseStore.image(for: reused!)
        shExpect(back?.width == 30 && back?.height == 16, "复用 PNG 入库后读回尺寸正确")
        shExpect(reuseStore.add(pngData: png, pixelWidth: 0, pixelHeight: 16, pointSize: .zero) == nil,
                 "像素尺寸为 0 → 拒绝入库")
    } else {
        shExpect(false, "pngData 编码失败")
    }

    // ============================================================
    // MARK: - 缩略图（ImageIO 直接缩小，不解码整张原图）
    // ============================================================

    let thumbStore = ShelfStore(directory: root.appendingPathComponent("thumb", isDirectory: true))
    let thumbEntry = thumbStore.add(image: shMakeImage(width: 40, height: 24, seed: 7),
                                    pointSize: .zero, createdAt: t0, maxCount: 5)
    if let thumbEntry, let thumb = thumbStore.thumbnail(for: thumbEntry, maxPixel: 10) {
        shExpect(thumb.width > 0 && thumb.height > 0, "缩略图尺寸有效")
        shExpect(max(thumb.width, thumb.height) <= 10, "缩略图最长边 ≤ maxPixel")
    } else {
        shExpect(false, "ShelfStore.thumbnail 生成失败")
    }
    shExpect(thumbStore.thumbnail(id: thumbEntry?.id ?? "", maxPixel: 0) == nil, "maxPixel 0 → nil")

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if shelfFailures == 0 {
        print("✅ 截图暂存 \(shelfChecks) 项断言全部通过")
    } else {
        print("❌ 截图暂存 \(shelfFailures)/\(shelfChecks) 项断言失败")
    }
    return shelfFailures
}
