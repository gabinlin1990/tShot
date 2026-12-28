import Foundation

// tShot 纯逻辑层随机 fuzz 的命令行入口。
//
// 顶层语句只能写在 main.swift 里，所以这个目录自带一个 main.swift
// （与 `Tests/Support/main.swift` 二选一：正式单测编译前者，fuzz 编译这个）。
// 平时不用直接调它，走 `bash scripts/fuzz.sh`（它会按案例分进程跑，崩溃可隔离）。

let options = FuzzOptions.parse(Array(CommandLine.arguments.dropFirst()))

if options.showHelp {
    print(FuzzOptions.helpText)
    exit(0)
}

let allCases: [FuzzCase] = FuzzGeometryCases.all + FuzzSnapshotCases.all
    + FuzzLayoutCases.all + FuzzNumericCases.all + FuzzL10nCases.all

if options.listOnly {
    for fuzzCase in allCases {
        print("\(fuzzCase.name)\t\(fuzzCase.summary)")
    }
    exit(0)
}

let selected: [FuzzCase]
if let name = options.caseName {
    guard let match = allCases.first(where: { $0.name == name }) else {
        FileHandle.standardError.write(Data("错误：没有名为「\(name)」的案例（--list 看全部）\n".utf8))
        exit(2)
    }
    selected = [match]
} else {
    selected = allCases
}

var failedCases = 0

for fuzzCase in selected {
    // 崩溃会丢掉还没刷出去的 stdout 缓冲，所以每个案例开头强制 flush
    print("▶ \(fuzzCase.name) — \(fuzzCase.summary)")
    fflush(stdout)

    let report = FuzzReporter(seed: options.seed, caseName: fuzzCase.name, failFast: options.failFast)
    var completed = 0
    for iteration in 0..<options.iterations {
        if options.trace {
            print("  · 第 \(iteration) 次迭代")
            fflush(stdout)
        }
        var rng = FuzzRandom.stream(seed: options.seed, case: fuzzCase.name, iteration: iteration)
        report.begin(iteration: iteration)
        fuzzCase.run(&rng, report)
        completed = iteration + 1
        if report.stopRequested { break }
    }

    if report.failures == 0 {
        print("✅ \(fuzzCase.name)  \(completed) 次迭代 / \(report.checks) 项断言通过")
    } else {
        print("❌ \(fuzzCase.name)  \(report.failures) 项断言失败（共 \(report.checks) 项断言，已完成 \(completed) 次迭代）")
        failedCases += 1
    }
    fflush(stdout)
}

if failedCases == 0 {
    print("🎲 fuzz 全部通过：\(selected.count) 个案例，seed=\(options.seed)，每案例最多 \(options.iterations) 次迭代")
    exit(0)
}
print("❌ fuzz 有 \(failedCases)/\(selected.count) 个案例失败；整体复现：bash scripts/fuzz.sh --seed \(options.seed)")
exit(1)
