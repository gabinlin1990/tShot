import Foundation

/// 语义化版本号（major.minor.patch）：解析与比较。纯逻辑，可单测。
/// 支持 "1.2.3" / "v1.2.3" / "1.2"（缺段补 0）/ "1.2.3-beta.1"（忽略 - / + 后缀）；
/// 非数字段 / 超过 3 段 / 空串一律解析失败（nil），调用方遇到 nil 时保守处理（不提示更新）。
struct SemVer: Equatable, Comparable {
    let major: Int
    let minor: Int
    let patch: Int

    init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        if let cut = text.firstIndex(where: { $0 == "-" || $0 == "+" }) {
            text = String(text[..<cut])
        }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard (1...3).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty,
                  part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(part), value >= 0 else { return nil }
            numbers.append(value)
        }
        while numbers.count < 3 { numbers.append(0) }
        self.init(major: numbers[0], minor: numbers[1], patch: numbers[2])
    }

    /// 规范串（补全三段）
    var string: String { "\(major).\(minor).\(patch)" }

    static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    /// latest 是否确实比 current 新；任一边解析失败 → false（宁可不动）
    static func isNewer(current: String, latest: String) -> Bool {
        guard let currentVersion = SemVer(current), let latestVersion = SemVer(latest) else { return false }
        return latestVersion > currentVersion
    }
}
