import AppKit
import Foundation
import SwiftUI
import Translation

/// 系统翻译引擎（macOS 15+）：用 Translation 框架的设备端模型（语言包与系统「翻译」App 共享）。
/// - macOS 15…25 上 TranslationSession 只能从 SwiftUI `.translationTask` 拿到，
///   所以每次翻译在 `hostView` 里临时挂一个透明 SwiftUI 宿主，翻译完就移除。
/// - 首次使用未下载的语言包时，系统会自己弹出下载授权与进度（这一步需要网络，App 本身不发网络请求）。
@available(macOS 15.0, *)
@MainActor
final class SystemTextTranslator: TextTranslating {
    let hostView: NSView = TranslationHostContainerView()
    var isSupported: Bool { true }

    func availability(of direction: TranslationDirection, text: String) async -> TranslationAvailability {
        let availability = LanguageAvailability()
        if let source = direction.source {
            let status = await availability.status(
                from: Locale.Language(identifier: source.rawValue),
                to: Locale.Language(identifier: direction.target.rawValue)
            )
            return Self.map(status)
        }
        guard let status = try? await availability.status(
            for: text,
            to: Locale.Language(identifier: direction.target.rawValue)
        ) else {
            return .unsupported
        }
        return Self.map(status)
    }

    func translate(_ text: String, direction: TranslationDirection) async throws -> String {
        let plan = TranslationBatchPlanner.plan(for: text)
        guard !plan.requests.isEmpty else { return text }
        let requests = plan.requests.map {
            TranslationSession.Request(sourceText: $0.text, clientIdentifier: $0.id)
        }
        let configuration = TranslationSession.Configuration(
            source: direction.source.map { Locale.Language(identifier: $0.rawValue) },
            target: Locale.Language(identifier: direction.target.rawValue)
        )
        let run = TranslationHostRun()
        let translations: [String: String] = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[String: String], Error>) in
                run.start(in: hostView, configuration: configuration, requests: requests,
                          continuation: continuation)
            }
        } onCancel: {
            Task { @MainActor in
                run.cancel()
            }
        }
        return TranslationBatchPlanner.assemble(plan: plan, translations: translations)
    }

    private static func map(_ status: LanguageAvailability.Status) -> TranslationAvailability {
        switch status {
        case .installed: return .installed
        case .supported: return .supported
        case .unsupported: return .unsupported
        @unknown default: return .unsupported
        }
    }
}

/// 一次翻译会话的宿主：把 `.translationTask` 挂进透明 SwiftUI 视图，拿到会话后批量翻译；
/// 结束（成功 / 失败 / 取消）时移除宿主并恢复 continuation（只恢复一次）。
@available(macOS 15.0, *)
@MainActor
private final class TranslationHostRun {
    private var continuation: CheckedContinuation<[String: String], Error>?
    private var hostingView: NSView?

    func start(in container: NSView, configuration: TranslationSession.Configuration,
               requests: [TranslationSession.Request],
               continuation: CheckedContinuation<[String: String], Error>) {
        self.continuation = continuation
        let host = NSHostingView(rootView: TranslationTaskHostView(
            configuration: configuration,
            requests: requests,
            onFinish: { [weak self] outcome in
                Task { @MainActor in
                    self?.finish(outcome)
                }
            }
        ))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        hostingView = host
    }

    /// 任务被取消（例如浮窗关了）：移除宿主并按取消结束，保证 continuation 一定被恢复
    func cancel() {
        finish(.failure(.cancelled))
    }

    private func finish(_ outcome: Result<[String: String], TranslationFailure>) {
        guard let continuation else { return }
        self.continuation = nil
        hostingView?.removeFromSuperview()
        hostingView = nil
        switch outcome {
        case .success(let map):
            continuation.resume(returning: map)
        case .failure(let failure):
            continuation.resume(throwing: failure)
        }
    }
}

/// SwiftUI 宿主内容：透明、不拦鼠标，只负责借 `.translationTask` 拿到 TranslationSession
@available(macOS 15.0, *)
private struct TranslationTaskHostView: View {
    let configuration: TranslationSession.Configuration
    let requests: [TranslationSession.Request]
    let onFinish: (Result<[String: String], TranslationFailure>) -> Void

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
            .translationTask(configuration) { session in
                do {
                    let responses = try await session.translations(from: requests)
                    var map: [String: String] = [:]
                    for response in responses {
                        if let id = response.clientIdentifier {
                            map[id] = response.targetText
                        }
                    }
                    onFinish(.success(map))
                } catch {
                    onFinish(.failure(Self.failure(from: error)))
                }
            }
    }

    private static func failure(from error: Error) -> TranslationFailure {
        if error is CancellationError { return .cancelled }
        if #available(macOS 26.0, *), TranslationError.notInstalled ~= error {
            return .languagePackNotInstalled
        }
        if TranslationError.unsupportedLanguagePairing ~= error
            || TranslationError.unsupportedSourceLanguage ~= error
            || TranslationError.unsupportedTargetLanguage ~= error
            || TranslationError.unableToIdentifyLanguage ~= error {
            return .unsupportedDirection
        }
        if TranslationError.nothingToTranslate ~= error {
            return .failed(L10n.t("没有可翻译的文字。", "There is nothing to translate."))
        }
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return .failed(message)
    }
}

/// 宿主容器：不拦截鼠标事件（浮窗里的按钮 / 文本选择照常工作）
private final class TranslationHostContainerView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
