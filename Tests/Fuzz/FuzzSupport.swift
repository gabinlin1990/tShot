import Foundation
import CoreGraphics

// tShot 纯逻辑层的随机 fuzz / 属性测试 —— 公共底座（随机源、脏值生成、失败汇报、案例定义）。
//
// 设计要点：
// 1. **固定 seed 可复现**：随机源是 SplitMix64，每个案例的第 i 次迭代用
//    `(seed, 案例名, i)` 派生独立子流 —— 加新案例 / 改案例顺序都不会挪动既有案例的随机序列，
//    失败永远可以按 seed 精确重跑。
// 2. **一跑就能复现**：每处失败都打印「断言位置 + 迭代号 + 输入值 + 复现命令」。
// 3. **崩溃可隔离**：进程被 trap（数组越界 / 强制解包 / 整数溢出等）时，
//    `scripts/fuzz.sh` 按案例分进程跑，崩掉只丢那一个案例，并且告诉你 seed 与案例名。
//    （打印完案例标题会 `fflush(stdout)`，所以崩溃前最后一行就是死掉的那个案例。）

// MARK: - 可复现伪随机源

struct FuzzRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    /// 由「全局 seed + 案例名 + 迭代号」派生独立子流
    static func stream(seed: UInt64, case name: String, iteration: Int) -> FuzzRandom {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325            // FNV-1a 64bit
        for byte in name.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01B3
        }
        return FuzzRandom(seed: mix(mix(seed, hash), UInt64(bitPattern: Int64(iteration))))
    }

    static func mix(_ a: UInt64, _ b: UInt64) -> UInt64 {
        var z = a ^ (b &+ 0x9E37_79B9_7F4A_7C15)
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// [0, 1) —— 取高 53 位，保证均匀且不产生 1.0
    mutating func unit() -> Double {
        Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0)
    }

    mutating func bool() -> Bool { next() & 1 == 0 }

    /// 以概率 p 命中（p <= 0 / NaN 永假，p >= 1 永真）
    mutating func chance(_ probability: Double) -> Bool {
        guard probability > 0 else { return false }
        return probability >= 1 || unit() < probability
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound) + 1
        return range.lowerBound + Int(next() % span)
    }

    mutating func double(_ range: ClosedRange<Double>) -> Double {
        range.lowerBound + unit() * (range.upperBound - range.lowerBound)
    }

    mutating func pick<T>(_ values: [T]) -> T {
        values[int(0...(values.count - 1))]
    }

    mutating func bytes(_ count: Int) -> Data {
        let n = max(count, 0)
        var data = Data(count: n)
        for index in 0..<n {
            data[index] = UInt8(truncatingIfNeeded: next() >> 8)
        }
        return data
    }

    /// 随机可打印字符串（长度 0…n）
    mutating func string(_ maxLength: Int = 24) -> String {
        String((0..<int(0...max(maxLength, 0))).map { _ in
            Character(UnicodeScalar(UInt8(int(32...126))))
        })
    }
}

// MARK: - 脏值生成（坐标 / 尺寸 / 比例）

extension FuzzRandom {
    /// 坐标：正常值、极端值、0、±inf、NaN 都按固定比例出现
    mutating func coordinate() -> CGFloat {
        switch int(0...19) {
        case 0...11: return CGFloat(double(-4000...4000))
        case 12...15: return CGFloat(double(-1_000_000_000...1_000_000_000))
        case 16: return 0
        case 17: return CGFloat(double(-1...1))
        case 18: return bool() ? CGFloat.infinity : -CGFloat.infinity
        default: return CGFloat.nan
        }
    }

    /// 尺寸：正常值、0、负数、极端值、±inf、NaN
    mutating func side() -> CGFloat {
        switch int(0...19) {
        case 0...12: return CGFloat(double(0...2560))
        case 13...16: return CGFloat(double(0...1_000_000))
        case 17: return 0
        case 18: return CGFloat(double(-2000...0))
        default: return pick([CGFloat.infinity, CGFloat.nan, 1e-9, 0.5, 12_000_000])
        }
    }

    /// 「干净」尺寸：一定有限、一定为正
    mutating func cleanSide(_ lower: Int = 1, _ upper: Int = 4000) -> CGFloat {
        CGFloat(int(lower...max(lower, upper)))
    }

    /// 「干净」坐标：一定有限
    mutating func cleanCoordinate(_ lower: Int = -4000, _ upper: Int = 4000) -> CGFloat {
        CGFloat(int(lower...upper))
    }

    mutating func point() -> CGPoint {
        let x = coordinate()
        let y = coordinate()
        return CGPoint(x: x, y: y)
    }

    mutating func cleanPoint() -> CGPoint {
        let x = cleanCoordinate()
        let y = cleanCoordinate()
        return CGPoint(x: x, y: y)
    }

    mutating func size() -> CGSize {
        let width = side()
        let height = side()
        return CGSize(width: width, height: height)
    }

    mutating func cleanSize(_ lower: Int = 1, _ upper: Int = 4000) -> CGSize {
        let width = cleanSide(lower, upper)
        let height = cleanSide(lower, upper)
        return CGSize(width: width, height: height)
    }

    mutating func rect() -> CGRect {
        let origin = point()
        let extent = size()
        return CGRect(origin: origin, size: extent)
    }

    /// 屏幕 / 视图 bounds 用：有限、正尺寸、原点在合理范围
    mutating func cleanBounds(_ lower: Int = 200, _ upper: Int = 4000) -> CGRect {
        let origin = cleanPoint()
        let extent = cleanSize(lower, upper)
        return CGRect(origin: origin, size: extent)
    }

    /// 屏幕的像素比：干净的 1x / 2x / 1.5x / 2.5x
    mutating func cleanScale() -> CGFloat {
        pick([CGFloat(1), CGFloat(2), CGFloat(1.5), CGFloat(2.5), CGFloat(3)])
    }

    /// 脏像素比：含 0、负数、±inf、NaN、极大值
    mutating func dirtyScale() -> CGFloat {
        switch int(0...9) {
        case 0...4: return cleanScale()
        case 5: return 0
        case 6: return -2
        case 7: return CGFloat.infinity
        case 8: return CGFloat.nan
        default: return 1e9
        }
    }
}

// MARK: - 有限性判定（fuzz 断言用）

func isFinite(_ value: CGFloat) -> Bool { value.isFinite }

func isFinite(_ size: CGSize) -> Bool { size.width.isFinite && size.height.isFinite }

func isFinite(_ point: CGPoint) -> Bool { point.x.isFinite && point.y.isFinite }

func isFinite(_ rect: CGRect) -> Bool {
    rect.origin.x.isFinite && rect.origin.y.isFinite
        && rect.size.width.isFinite && rect.size.height.isFinite
}

// MARK: - 失败汇报

/// 一个 fuzz 案例
struct FuzzCase {
    /// 唯一名（也是 `--case` 的参数，同时参与子流派生 —— 改名会换掉随机序列）
    let name: String
    /// 一行说明（打印在标题里）
    let summary: String
    /// 跑一次迭代：`rng` 已按 (seed, name, iteration) 派生；内部用 `report.expect` 断言不变量
    let run: (_ rng: inout FuzzRandom, _ report: FuzzReporter) -> Void
}

final class FuzzReporter {
    let seed: UInt64
    let caseName: String
    let failFast: Bool
    /// 单个案例最多打印多少条失败（避免随机输入把屏幕刷满；总数照常统计）
    let printLimit = 8

    private(set) var iteration = 0
    private(set) var checks = 0
    private(set) var failures = 0
    private var printed = 0

    init(seed: UInt64, caseName: String, failFast: Bool) {
        self.seed = seed
        self.caseName = caseName
        self.failFast = failFast
    }

    /// 断言失败就立刻停止本案例（配合 `--fail-fast` 得到「一次只报一处」的精确复现）
    var stopRequested: Bool { failFast && failures > 0 }

    func begin(iteration: Int) {
        self.iteration = iteration
    }

    func expect(_ condition: Bool, _ message: @autoclosure () -> String,
                file: StaticString = #fileID, line: UInt = #line) {
        checks += 1
        guard !condition else { return }
        failures += 1
        guard printed < printLimit else { return }
        printed += 1
        print("  ✗ \(file):\(line)  （第 \(iteration) 次迭代）\(message())")
        print("      复现：bash scripts/fuzz.sh --seed \(seed) --case \(caseName) --fail-fast")
    }

    /// 可选矩形相等（nil 视为失败）
    func expectRect(_ actual: CGRect?, _ expected: CGRect, _ message: @autoclosure () -> String,
                    file: StaticString = #fileID, line: UInt = #line) {
        guard let actual else {
            expect(false, "\(message())（nil）", file: file, line: line)
            return
        }
        expect(actual == expected, "\(message())（期望 \(expected)，实际 \(actual)）", file: file, line: line)
    }
}

// MARK: - 命令行参数

struct FuzzOptions {
    var seed: UInt64 = 0xF022_2024
    var iterations: Int = 200
    var caseName: String?
    var listOnly = false
    var failFast = false
    var trace = false
    var showHelp = false

    static let helpText = """
    tShot 纯逻辑层随机 fuzz（固定 seed 可复现）

    用法：bash scripts/fuzz.sh [选项]

      --seed <N>        随机种子（默认 0xF0222024 = 251806756；也可用环境变量 TSHOT_FUZZ_SEED）
      --iterations <N>  每个案例跑多少次迭代（默认 200；也可用 TSHOT_FUZZ_ITERATIONS）
      --case <名称>     只跑一个案例（名称见 --list）
      --list            列出全部案例名后退出
      --fail-fast       第一次断言失败就停止该案例（复现单点时用）
      --trace           每次迭代前打印「第 N 次迭代」（配合崩溃定位用）
      -h, --help        显示本帮助

    退出码：0 全部通过；1 有断言失败；被信号杀掉（崩溃）时由 scripts/fuzz.sh 汇报成 128+signal。
    """

    static func parse(_ arguments: [String], environment: [String: String] = ProcessInfo.processInfo.environment) -> FuzzOptions {
        var options = FuzzOptions()
        if let raw = environment["TSHOT_FUZZ_SEED"], let value = UInt64(raw) { options.seed = value }
        if let raw = environment["TSHOT_FUZZ_ITERATIONS"], let value = Int(raw), value > 0 { options.iterations = value }

        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            func nextValue(_ name: String) -> String? {
                guard index + 1 < arguments.count else {
                    FileHandle.standardError.write(Data("错误：\(name) 需要一个参数\n".utf8))
                    return nil
                }
                index += 1
                return arguments[index]
            }
            switch argument {
            case "--seed":
                if let raw = nextValue("--seed") {
                    guard let value = UInt64(raw) else {
                        FileHandle.standardError.write(Data("错误：--seed 必须是非负整数，收到「\(raw)」\n".utf8))
                        exit(2)
                    }
                    options.seed = value
                }
            case "--iterations":
                if let raw = nextValue("--iterations") {
                    guard let value = Int(raw), value > 0 else {
                        FileHandle.standardError.write(Data("错误：--iterations 必须是正整数，收到「\(raw)」\n".utf8))
                        exit(2)
                    }
                    options.iterations = value
                }
            case "--case":
                if let raw = nextValue("--case") { options.caseName = raw }
            case "--list":
                options.listOnly = true
            case "--fail-fast":
                options.failFast = true
            case "--trace":
                options.trace = true
            case "-h", "--help":
                options.showHelp = true
            default:
                FileHandle.standardError.write(Data("错误：未知参数「\(argument)」（--help 看用法）\n".utf8))
                exit(2)
            }
            index += 1
        }
        return options
    }
}
