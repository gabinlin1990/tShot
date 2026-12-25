import Foundation
import UniformTypeIdentifiers

/// 截图 / 录屏「默认保存行为」共用的文案（截图确认动作与录屏保存行为复用同一口径）。
enum SaveBehaviorText {
    static var saveToDirectory: String { L10n.t("直接保存到目录", "Save to Folder") }
    static var copyToClipboard: String { L10n.t("复制到剪贴板", "Copy to Clipboard") }
    static var chooseSaveLocation: String { L10n.t("自行选择保存路径…", "Choose Save Location…") }
    static var pinToScreen: String { L10n.t("贴到屏幕上", "Pin to Screen") }

    static var saveToDirectoryShort: String { L10n.t("存目录", "Folder") }
    static var copyShort: String { L10n.t("复制", "Copy") }
    static var saveShort: String { L10n.t("保存", "Save") }
    static var pinShort: String { L10n.t("贴图", "Pin") }
    static var chooseLocationShort: String { L10n.t("选路径", "Ask") }
}

/// 图片默认保存格式：PNG / JPEG / HEIC / TIFF。
/// 每种格式自带扩展名、UTType 与国际化说明（设置窗口文件类型旁的 ? 悬停说明）。
enum ImageFormat: String, CaseIterable, Codable, Equatable, Sendable {
    case png
    case jpeg
    case heic
    case tiff

    /// 下拉 / 说明里的短名（格式名不随界面语言变化）
    var displayName: String {
        switch self {
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        }
    }

    var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .tiff: return "tiff"
        }
    }

    var contentType: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .heic: return .heic
        case .tiff: return .tiff
        }
    }

    /// 只有有损格式支持质量参数；PNG / TIFF 固定为无损
    var supportsQuality: Bool {
        switch self {
        case .jpeg, .heic: return true
        case .png, .tiff: return false
        }
    }

    /// 文件类型旁的国际化问号说明
    var helpText: String {
        switch self {
        case .png:
            return L10n.t(
                "PNG：无损压缩，支持透明背景，文件相对较大，适合保留原始画质。",
                "PNG: lossless compression with transparency support; larger files, best for preserving original quality."
            )
        case .jpeg:
            return L10n.t(
                "JPEG：有损压缩，文件小、兼容性最好，不支持透明；质量档位会影响画质与文件大小。",
                "JPEG: lossy compression with broad compatibility and no transparency; the quality level trades file size for detail."
            )
        case .heic:
            return L10n.t(
                "HEIC：高效有损压缩，体积比 JPEG 更小，适合 Apple 生态；旧软件可能无法识别。",
                "HEIC: efficient lossy compression, smaller than JPEG, best within Apple ecosystems; older software may not read it."
            )
        case .tiff:
            return L10n.t(
                "TIFF：无损未压缩，体积最大，适合打印或需要后期编辑的素材。",
                "TIFF: lossless and uncompressed; largest files, suited to printing or further editing."
            )
        }
    }
}

/// 有损图片格式通用的质量档位（低 / 中 / 高）；PNG / TIFF 不使用。
enum ImageQuality: String, CaseIterable, Codable, Equatable, Sendable {
    case low
    case medium
    case high

    var title: String {
        switch self {
        case .low: return L10n.t("低质量（体积优先）", "Low (smaller file)")
        case .medium: return L10n.t("中等质量", "Medium")
        case .high: return L10n.t("高质量（默认）", "High (default)")
        }
    }

    /// 传给 ImageIO 的压缩质量（0...1）
    var compressionQuality: Double {
        switch self {
        case .low: return 0.5
        case .medium: return 0.75
        case .high: return 0.9
        }
    }
}

/// 录屏输出格式：MP4（H.264 + AAC）/ MP4（HEVC + AAC）/ GIF（256 色动图）/ HEIC 动图（HEIF 图像序列）。
/// 每种格式自带扩展名、UTType 与国际化说明（设置窗口文件类型旁的 ? 悬停说明）。
enum VideoFormat: String, CaseIterable, Codable, Equatable, Sendable {
    case mp4
    case hevc
    case gif
    case heics

    var displayName: String {
        switch self {
        case .mp4: return "MP4 (H.264)"
        case .hevc: return "MP4 (HEVC)"
        case .gif: return "GIF"
        case .heics: return "HEIC"
        }
    }

    var fileExtension: String {
        switch self {
        case .mp4: return "mp4"
        case .hevc: return "mp4"
        case .gif: return "gif"
        case .heics: return "heics"
        }
    }

    var contentType: UTType {
        switch self {
        case .mp4, .hevc: return .mpeg4Movie
        case .gif: return .gif
        case .heics: return UTType("public.heics") ?? .heic
        }
    }

    /// 是否支持音轨（GIF / HEIC 动图没有声音，开启声音 / 麦克风时也会被忽略）
    var supportsAudio: Bool {
        switch self {
        case .mp4, .hevc: return true
        case .gif, .heics: return false
        }
    }

    /// 是否有独立的「采样率」配置（GIF / HEIC 动图可选每秒采样帧数）
    var supportsSamplingRate: Bool {
        switch self {
        case .mp4, .hevc: return false
        case .gif, .heics: return true
        }
    }

    /// 采样率旁的国际化问号说明（没有该配置的格式返回 nil）
    var samplingRateHelpText: String? {
        switch self {
        case .mp4, .hevc:
            return nil
        case .gif:
            return L10n.t(
                "GIF 采样率：每秒从画面中采样多少帧写入 GIF（5–30 fps，默认 15 fps）；越高越流畅、文件越大。帧间隔按 1/100 秒精度写入；GIF 不包含声音。",
                "GIF sampling rate: how many frames per second are sampled into the GIF (5–30 fps, default 15 fps); higher is smoother and larger. Frame delays use 1/100-second precision, and GIF has no audio."
            )
        case .heics:
            return L10n.t(
                "HEIC 动图采样率：每秒从画面中采样多少帧写入 HEIC 图像序列（5–10 fps，默认 10 fps）；HEIF 序列每帧最短 0.1 秒，所以上限 10 fps；HEIC 动图不包含声音。",
                "Animated HEIC sampling rate: how many frames per second are sampled into the HEIC image sequence (5–10 fps, default 10 fps); each HEIF frame lasts at least 0.1 s, so the maximum is 10 fps; animated HEIC has no audio."
            )
        }
    }

    /// 文件类型旁的国际化问号说明
    var helpText: String {
        switch self {
        case .mp4:
            return L10n.t(
                "MP4 (H.264)：最通用的视频格式（H.264 视频 + AAC 音频），macOS、Windows 和主流播放器都能直接打开。",
                "MP4 (H.264): the most compatible video format (H.264 video + AAC audio) — opens on macOS, Windows and mainstream players."
            )
        case .hevc:
            return L10n.t(
                "MP4 (HEVC)：H.265 视频 + AAC 音频，同画质通常比 H.264 更省空间；较老的设备或软件可能无法播放，macOS / iOS 原生支持。",
                "MP4 (HEVC): H.265 video + AAC audio, usually smaller than H.264 at similar quality; older devices or apps may not play it, but macOS and iOS support it natively."
            )
        case .gif:
            return L10n.t(
                "GIF：256 色动图，可直接插入文档和聊天；不含声音，体积偏大，画质与流畅度取决于采样率。",
                "GIF: 256-color animated image that drops straight into documents and chats; no audio, on the large side, and smoothness depends on the sampling rate."
            )
        case .heics:
            return L10n.t(
                "HEIC 动图：HEIF 图像序列（.heics），通常比 GIF 体积更小、色彩更好，在 macOS / iOS 上可直接预览播放；不含声音，网页与聊天软件兼容性不如 GIF。",
                "Animated HEIC: a HEIF image sequence (.heics), usually smaller and more colorful than GIF and previews natively on macOS / iOS; no audio, and less compatible with web pages and chat apps than GIF."
            )
        }
    }
}

/// 录屏完成后的默认保存行为：直接存目录 / 复制到剪贴板 / 自行选择保存路径。
enum RecordingSaveBehavior: String, CaseIterable, Codable, Equatable, Sendable {
    case saveToDirectory
    case copyToClipboard
    case chooseSaveLocation

    /// 设置窗口下拉里的名字
    var title: String {
        switch self {
        case .saveToDirectory: return SaveBehaviorText.saveToDirectory
        case .copyToClipboard: return SaveBehaviorText.copyToClipboard
        case .chooseSaveLocation: return SaveBehaviorText.chooseSaveLocation
        }
    }

    /// 通知 / 诊断信息里用的短名
    var shortTitle: String {
        switch self {
        case .saveToDirectory: return SaveBehaviorText.saveToDirectoryShort
        case .copyToClipboard: return SaveBehaviorText.copyShort
        case .chooseSaveLocation: return SaveBehaviorText.chooseLocationShort
        }
    }
}
