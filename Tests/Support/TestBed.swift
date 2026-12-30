import Foundation

/// 复位测试之间共享的全局偏好（语言 / 快捷键表 / 取色格式 / 状态栏图标）：
/// 所有测试组共用同一份 `UserDefaults.standard`，上一组留下的值会让别组的文案 / 行为断言偶发失败
/// （老 flake：重跑才绿）。测试入口在每组开始前调用它。
func resetSharedTestDefaults() {
    let d = UserDefaults.standard
    d.removeObject(forKey: L10n.defaultsKey)
    d.removeObject(forKey: SelectionShortcuts.defaultPersistenceKey)
    d.removeObject(forKey: ColorCopyFormatStore.defaultPersistenceKey)
    d.removeObject(forKey: StatusBarVisibility.defaultsKey)
    d.removeObject(forKey: AppearancePreferencesStore.persistenceKey)
    // 快捷键方案 / 迁移标记 / 槽位存量值：避免别的测试组的 load 迁移状态串到下一组
    d.removeObject(forKey: HotKeySchemeStore.activeKey)
    d.removeObject(forKey: HotKeySchemeStore.userSchemesKey)
    d.removeObject(forKey: HotKeySchemeStore.migrationKey)
    for slot in HotKeySlot.allCases { HotKeyConfig.clear(slot: slot) }
    SelectionShortcuts.reloadFromDefaults()
}

/// 测试断言 / 计数（所有测试文件共用一份实现）：
/// 每个测试文件只需 `private let tb = TestBed()`，写 `tb.expect(...)` / `tb.expectEqual(...)` / `tb.expectClose(...)`，
/// 失败统一打印「  ✗ 文件名:行号 消息」，不再每个文件复制三四个私有断言函数和计数器。
final class TestBed {
    let file: String
    var failures = 0
    var checks = 0

    init(_ file: String = #fileID) {
        self.file = file
    }

    func expect(_ condition: Bool, _ message: String = "", line: Int = #line) {
        checks += 1
        if !condition {
            failures += 1
            print("  ✗ \(file):\(line)  \(message)")
        }
    }

    func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", line: Int = #line) {
        expect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
    }

    func expectClose(_ actual: Double, _ expected: Double, _ message: String = "",
                     tolerance: Double = 0.0001, line: Int = #line) {
        expect(abs(actual - expected) <= tolerance, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
    }

    func expectClose(_ actual: CGFloat, _ expected: CGFloat, _ message: String = "",
                     tolerance: CGFloat = 0.0001, line: Int = #line) {
        expect(abs(actual - expected) <= tolerance, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
    }

    func expectClose(_ actual: Float, _ expected: Float, _ message: String = "",
                     tolerance: Float = 0.0005, line: Int = #line) {
        expect(abs(actual - expected) <= tolerance, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
    }
}


/// 旧 `LongImageStitcher` / `StitchOutcome` 的测试替身（app 里只剩 `LongCaptureSession` 一条路；
/// 测试仍用像素帧写法 + 旧结果枚举，删掉 app 里已无调用者的包装）。
enum StitchOutcome: Equatable {
    case started
    case unchanged
    case limitReached
    case appended(newLines: Int)
    case failed(StitchFailure)
}

/// 像素帧版拼接入口（测试用）：内部走 `LongCaptureSession`（只支持向下）
struct TestStitcher {
    let direction: ScrollDirection
    private var session: LongCaptureSession

    init(direction: ScrollDirection, config: StitchConfig = .default) {
        self.direction = direction
        self.session = LongCaptureSession(config: config, candidateDirections: [.down])
    }

    @discardableResult
    mutating func add(_ frame: PixelBuffer) -> StitchOutcome {
        switch session.add(frame) {
        case .started: return .started
        case .appended(_, let newLines): return .appended(newLines: newLines)
        case .ignored: return .unchanged
        case .limitReached: return .limitReached
        case .failed(let failure): return .failed(failure)
        }
    }

    var image: PixelBuffer? { session.canvas?.toPixelBuffer() }
}

extension ScrollStitch {
    /// 像素帧版配准（测试用）：安全借用两块像素数组的指针再走 `CanvasView` 入口
    static func align(frame: PixelBuffer, canvas: PixelBuffer,
                      direction: ScrollDirection, config: StitchConfig = .default,
                      scratch: RegistrationScratch? = nil, hintNewLines: Int? = nil)
        -> Result<StitchAlignment, StitchFailure> {
        guard !frame.pixels.isEmpty, !canvas.pixels.isEmpty else {
            return align(frame: CanvasView(base: CanvasView.emptyPointer, width: frame.width, height: frame.height),
                         canvas: CanvasView(base: CanvasView.emptyPointer, width: canvas.width, height: canvas.height),
                         direction: direction, config: config, scratch: scratch, hintNewLines: hintNewLines)
        }
        return frame.pixels.withUnsafeBufferPointer { fb in
            canvas.pixels.withUnsafeBufferPointer { cb in
                align(frame: CanvasView(base: fb.baseAddress!, width: frame.width, height: frame.height),
                      canvas: CanvasView(base: cb.baseAddress!, width: canvas.width, height: canvas.height),
                      direction: direction, config: config, scratch: scratch, hintNewLines: hintNewLines)
            }
        }
    }
}


extension TestBed {
    /// 像素缓冲逐字节相等（`nil` 视为失败）
    func expectBufferEqual(_ actual: PixelBuffer?, _ expected: PixelBuffer, _ message: String, line: Int = #line) {
        guard let actual else {
            expect(false, "\(message)：实际为 nil", line: line)
            return
        }
        expect(actual == expected, message, line: line)
    }

    /// 画布（CanvasBuffer?）与期望像素逐字节相等
    func expectBufferEqual(_ actual: CanvasBuffer?, _ expected: PixelBuffer, _ message: String, line: Int = #line) {
        guard let actual else {
            expect(false, "\(message)：实际为 nil", line: line)
            return
        }
        expect(actual.equals(expected), message, line: line)
    }

    /// 可选矩形相等（nil 视为失败）
    func expectRectEqual(_ actual: CGRect?, _ expected: CGRect, _ message: String, line: Int = #line) {
        guard let actual else {
            expect(false, "\(message)：实际为 nil", line: line)
            return
        }
        expect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
    }

    /// 字符串包含
    func expectContains(_ haystack: String, _ needle: String, _ message: String, line: Int = #line) {
        expect(haystack.contains(needle), "\(message)（未找到「\(needle)」）", line: line)
    }
}

// MARK: - 旧像素帧接口的测试便利入口（app 只保留 CanvasView 单向实现）

extension FrameChangeProbe {
    /// 像素帧版（测试用）：安全借用指针走 `CanvasView` 入口
    static func estimateShift(previous: PixelBuffer, current: PixelBuffer) -> Int? {
        previous.pixels.withUnsafeBufferPointer { pb in
            current.pixels.withUnsafeBufferPointer { cb in
                estimateShift(previous: CanvasView(base: pb.baseAddress ?? CanvasView.emptyPointer,
                                                   width: previous.width, height: previous.height),
                              current: CanvasView(base: cb.baseAddress ?? CanvasView.emptyPointer,
                                                  width: current.width, height: current.height))
            }
        }
    }
}

extension FixedBandDetector {
    /// 整帧像素版（测试用）：转成行指纹再测（app 只用指纹版）
    static func leadingBand(frames: [PixelBuffer], maxLines: Int) -> Int {
        let signatures = frames.compactMap { FrameLineSignature(frame: $0) }
        guard signatures.count == frames.count else { return 0 }
        return leadingBand(signatures: signatures, maxLines: maxLines)
    }

    static func trailingBand(frames: [PixelBuffer], maxLines: Int) -> Int {
        let signatures = frames.compactMap { FrameLineSignature(frame: $0) }
        guard signatures.count == frames.count else { return 0 }
        return trailingBand(signatures: signatures, maxLines: maxLines)
    }
}
