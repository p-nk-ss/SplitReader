import Foundation
import MirrolitCore
import NaturalLanguage

/// `LanguageDetector` on Apple's `NLLanguageRecognizer` (Android: ML Kit language identification).
///
/// A fresh recognizer per call: one instance must not be used from two threads at once, and
/// `processString` calls accumulate. Tags are the recognizer's own ("zh-Hans", "nb");
/// `SourceDetection.normalizeTag` reduces them.
public struct NLLanguageDetector: LanguageDetector {
    /// The least probability of the top hypothesis for `identifyConfident` (ML Kit's
    /// `setConfidenceThreshold(0.8f)` on Android).
    private let confidence: Double

    public init(confidence: Double = 0.8) {
        self.confidence = confidence
    }

    /// The dominant language; nil when there is none (empty or numeric text) or it is undetermined.
    public func identify(_ text: String) async -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return nil }
        return language.rawValue
    }

    /// The top hypothesis when its probability is at least `confidence`, else nil.
    public func identifyConfident(_ text: String) async -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let top = recognizer.languageHypotheses(withMaximum: 1).first,
              top.key != .undetermined, top.value >= confidence else { return nil }
        return top.key.rawValue
    }
}
