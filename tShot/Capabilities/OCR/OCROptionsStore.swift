import Foundation

/// OCR 选项持久化：设置窗口 / OCR 按钮右键菜单读写，识别时读取精度档位。
/// 存 UserDefaults，下次启动仍生效；键名与热键 / 工具样式 / 录屏选项互不干扰。
enum OCROptionsStore {
    private static let levelKey = "tShot.ocr.level"

    /// 设置窗口下拉 / OCR 按钮菜单里可选的精度档位（精确在前，默认档）
    static let selectableLevels: [OCRRecognitionLevel] = [.accurate, .fast]

    /// 长名（设置窗口下拉用）
    static func title(for level: OCRRecognitionLevel) -> String {
        switch level {
        case .accurate: return L10n.t("精确（稍慢，推荐）", "Accurate (slower, recommended)")
        case .fast: return L10n.t("快速（低精度）", "Fast (less accurate)")
        }
    }

    /// 短名（OCR 按钮菜单用）
    static func shortTitle(for level: OCRRecognitionLevel) -> String {
        switch level {
        case .accurate: return L10n.t("精确", "Accurate")
        case .fast: return L10n.t("快速", "Fast")
        }
    }

    /// 稳定字符串键（存 UserDefaults / 菜单 representedObject 用）
    static func string(from level: OCRRecognitionLevel) -> String {
        switch level {
        case .accurate: return "accurate"
        case .fast: return "fast"
        }
    }

    static func level(from raw: String) -> OCRRecognitionLevel? {
        switch raw {
        case "accurate": return .accurate
        case "fast": return .fast
        default: return nil
        }
    }

    /// 读出保存的精度档位；缺失 / 未知值 → 回退默认（精确）
    static func load(defaults: UserDefaults = .standard) -> OCRRecognitionLevel {
        guard let raw = defaults.string(forKey: levelKey), let level = level(from: raw) else {
            return OCROptions.default.level
        }
        return level
    }

    static func save(_ level: OCRRecognitionLevel, defaults: UserDefaults = .standard) {
        defaults.set(string(from: level), forKey: levelKey)
    }

    /// 当前生效的整套 OCR 选项：精度换成保存的档位，其余沿用默认
    static func options(defaults: UserDefaults = .standard) -> OCROptions {
        var options = OCROptions.default
        options.level = load(defaults: defaults)
        return options
    }
}
