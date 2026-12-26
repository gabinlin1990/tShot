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

    /// 是否要走交互流程互斥：所有自动化动作都要求流程空闲。
    /// 贴图与历史窗口在录屏 / 选区遮罩 / 取色占用时也会共享或干扰屏幕内容，
    /// 因此不再例外放行，避免共享屏幕期间弹出历史窗口或贴图泄露画面。
    var requiresIdleFlows: Bool { true }

    /// 确认弹窗 / 轻提示里展示的动作名（复用现有菜单 / 本地化文案，不另造动作名）
    var localizedName: String {
        switch self {
        case .capture:
            return L10n.t("截图", "Capture")
        case .captureFullScreen:
            return L10n.t("全屏截图", "Capture Full Screen")
        case .captureWindow:
            return L10n.t("窗口截图", "Capture Window")
        case .ocr:
            return L10n.t("文字识别", "OCR")
        case .colorPicker:
            return L10n.t("取色", "Color Picker")
        case .pinLatest:
            return L10n.t("贴图最近一张", "Pin Latest Screenshot")
        case .history:
            return L10n.t("历史截图", "Screenshot History")
        case .repeatLast:
            return L10n.t("重复上次选区", "Repeat Last Selection")
        }
    }
}

/// 自动化命令的原始入口来源：待发命令补发时保留，用于按来源决定错误回传方式。
enum AutomationSource: String, Equatable {
    case url
    case shortcut
}

/// `tshot://` URL 来源动作的用户确认策略（纯逻辑，可单测）。
/// URL 可能被任意本机进程 / 网页触发，默认必须由用户确认；快捷指令是用户在快捷指令里主动触发，不弹确认。
/// 只有用户在确认框里选过「总是允许」才持久化，之后 URL 来源不再弹确认。
enum AutomationURLPolicy {
    /// 决策：直接允许 / 需要弹确认 / 已拒绝
    enum Decision: Equatable {
        case allowed
        case needConfirm
        case denied
    }

    /// 确认弹窗的用户选择
    enum PromptChoice: Equatable {
        case allowOnce
        case alwaysAllow
        case deny
    }

    /// 「总是允许」持久化开关（UserDefaults 简单布尔，默认 false；不引入设置页 UI）
    static let allowAlwaysDefaultsKey = "tShot.automation.urlAllowAlways"

    static var allowAlwaysEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: allowAlwaysDefaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: allowAlwaysDefaultsKey) }
    }

    /// 纯判定：给命令 / 来源 / 是否已总是允许 /（可选）用户刚在确认框里的选择，得到是否放行。
    /// - 非 URL 来源（快捷指令）：永远直接允许，不受 allowAlways / choice 影响
    /// - URL 来源且已「总是允许」：直接允许
    /// - URL 来源未总是允许：未询问 → needConfirm；允许一次 / 总是允许 → allowed；拒绝 → denied
    static func decision(for command: AutomationCommand,
                         source: AutomationSource,
                         allowAlways: Bool,
                         choice: PromptChoice? = nil) -> Decision {
        guard source == .url else { return .allowed }
        if allowAlways { return .allowed }
        switch choice {
        case .none:
            return .needConfirm
        case .some(.allowOnce), .some(.alwaysAllow):
            return .allowed
        case .some(.deny):
            return .denied
        }
    }

    /// 仅「总是允许」需要写持久化；「允许一次」只放行当次，「拒绝」不写。
    static func persistsAlwaysAllow(_ choice: PromptChoice) -> Bool {
        choice == .alwaysAllow
    }
}

/// 一条待发的自动化命令（命令 + 原始来源）。
struct PendingAutomationCommand: Equatable {
    let command: AutomationCommand
    let source: AutomationSource
}

/// 启动完成前缓存的待发自动化命令队列：有上限，满了丢最旧并返回被丢弃项（调用方记日志）。
struct PendingAutomationQueue: Equatable {
    /// 待发命令上限：冷启动被短时间大量唤起时防止无界堆积。
    static let defaultCapacity = 8

    let capacity: Int
    private(set) var entries: [PendingAutomationCommand] = []

    init(capacity: Int = PendingAutomationQueue.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    /// 入队一条命令；超出上限时丢弃最旧的一条并返回它（未超限返回 nil）。
    @discardableResult
    mutating func enqueue(_ command: AutomationCommand, source: AutomationSource) -> PendingAutomationCommand? {
        entries.append(PendingAutomationCommand(command: command, source: source))
        guard entries.count > capacity else { return nil }
        return entries.removeFirst()
    }

    /// 取出全部待发命令并清空队列（保持入队顺序与原始来源）。
    mutating func drain() -> [PendingAutomationCommand] {
        defer { entries.removeAll() }
        return entries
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
            return L10n.t("不支持的自动化协议：%@", "Unsupported automation scheme: %@", scheme)
        case .unknownAction(let action):
            return L10n.t("未知的自动化动作：%@", "Unknown automation action: %@", action)
        case .unsupportedParameter(let name):
            return L10n.t("自动化动作不支持参数：%@", "Automation action does not support parameter: %@", name)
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
