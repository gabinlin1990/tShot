import Foundation
import NaturalLanguage

/// 识别文本的主要语种（本机 NaturalLanguage，不联网），用于挑默认翻译方向。
enum TranslationLanguageDetector {
    static func detect(_ text: String) -> TranslationLanguage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        guard let dominant = recognizer.dominantLanguage else { return nil }
        return TranslationLanguage(identifier: dominant.rawValue)
    }
}
