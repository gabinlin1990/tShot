import Foundation

/// 系统级自动化入口（URL Scheme / 快捷指令）共用的动作表与 URL 解析。
/// 纯逻辑：不碰 AppKit / 流程状态；两个入口只负责把请求解析成 `AutomationCommand`，
/// 再交给 `AppDelegate+Automation` 的统一路由复用现有流程入口。
enum AutomationCommand: String, CaseIterable, Equatable {
    case capture = "capture"
    case captureFullScreen = "capture-fullscreen"
    case captureWindow = "capture-window"
    case ocr
    case colorPicker = "color-picker"
    case pinLatest = "pin-latest"
    case history
    case repeatLast = "repeat-last"

    /// Info.plist `CFBundleURLTypes` 注册的 scheme（唯一事实源）
    static let urlScheme = "tshot"

    /// 是否要走交互流程互斥：截图 / OCR / 取色 / 重复上次截图同一时刻只能跑一个。
    /// 贴图与历史窗口不占用交互流程，任何流程进行中都可以执行。
    var requiresIdleFlows: Bool {
        switch self {
        case .pinLatest, .history: return false
        case .capture, .captureFullScreen, .captureWindow, .ocr, .colorPicker, .repeatLast: return true
        }
    }
}

/// 自动化入口的错误（URL 解析 / 路由互斥 / App 未就绪）。
enum AutomationError: Error, Equatable, LocalizedError {
    case malformedURL
    case unknownScheme(String)
    case unknownAction(String)
    case unsupportedParameter(String)
    case busy
    case appNotReady

    var errorDescription: String? {
        switch self {
        case .malformedURL:
            return L10n.t("自动化链接格式无效", "Invalid automation URL")
        case .unknownScheme(let scheme):
            return L10n.t("不支持的自动化协议：\(scheme)", "Unsupported automation scheme: \(scheme)")
        case .unknownAction(let action):
            return L10n.t("未知的自动化动作：\(action)", "Unknown automation action: \(action)")
        case .unsupportedParameter(let name):
            return L10n.t("自动化动作不支持参数：\(name)", "Automation action does not support parameter: \(name)")
        case .busy:
            return L10n.t("tShot 正有其它操作在进行，请稍后再试", "tShot is busy with another action. Try again when it finishes.")
        case .appNotReady:
            return L10n.t("tShot 尚未准备好", "tShot is not ready yet")
        }
    }
}

/// 交互流程占用快照（由 AppDelegate 从现有 flow 的 `isBusy` 取值，不另立一套状态）。
struct AutomationBusyState: Equatable {
    var capture = false
    var recording = false
    var colorPicker = false

    var isAnyBusy: Bool { capture || recording || colorPicker }
}

/// 自动化互斥策略：与热键 / 菜单共用同一批流程状态，忙碌时拒绝而不是并行开第二个遮罩。
enum AutomationPolicy {
    static func rejection(for command: AutomationCommand, busy: AutomationBusyState) -> AutomationError? {
        guard command.requiresIdleFlows, busy.isAnyBusy else { return nil }
        return .busy
    }
}

/// `tshot://<action>` URL 解析（无任何动作参数；带 query / fragment / 额外路径一律显式拒绝）。
enum AutomationURLParser {
    static func command(from url: URL) -> Result<AutomationCommand, AutomationError> {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawScheme = components.scheme,
              !rawScheme.isEmpty else {
            return .failure(.malformedURL)
        }
        let scheme = rawScheme.lowercased()
        guard scheme == AutomationCommand.urlScheme else {
            return .failure(.unknownScheme(scheme))
        }
        if components.user != nil || components.password != nil || components.port != nil {
            return .failure(.malformedURL)
        }
        if let fragment = components.fragment, !fragment.isEmpty {
            return .failure(.unsupportedParameter("fragment"))
        }
        if let rawQuery = components.percentEncodedQuery, !rawQuery.isEmpty {
            let name = components.queryItems?.first?.name ?? rawQuery
            return .failure(.unsupportedParameter(name))
        }

        let rawAction: String
        if let host = components.host, !host.isEmpty {
            // 标准写法 tshot://capture；path 只允许空或单个 "/"
            if !components.path.isEmpty && components.path != "/" {
                return .failure(.unsupportedParameter("path"))
            }
            rawAction = host
        } else {
            // 容忍 tshot:capture / tshot:///capture 这类省略 host 的写法
            let trimmed = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !trimmed.isEmpty, !trimmed.contains("/") else {
                return .failure(trimmed.isEmpty ? .unknownAction("") : .unsupportedParameter("path"))
            }
            rawAction = trimmed
        }

        let normalized = rawAction.lowercased()
        guard let command = AutomationCommand(rawValue: normalized) else {
            return .failure(.unknownAction(normalized))
        }
        return .success(command)
    }
}
