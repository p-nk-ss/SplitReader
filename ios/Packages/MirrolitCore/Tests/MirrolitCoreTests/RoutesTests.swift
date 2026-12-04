import Foundation
import Testing
@testable import MirrolitCore

/// A port of `data/bergamot/BergamotRoutesTest.kt` — Mozilla models all touch English, so every
/// non-English pair must pivot, and nothing else may — plus `ModelPair`'s own rule.
@Suite struct RoutesTests {

    private func pair(_ s: Language, _ t: Language) -> ModelPair {
        ModelPair(source: s, target: t)!
    }

    @Test("same language needs no model")
    func sameLanguage() {
        #expect(routeFor(.russian, .russian) == [])
        #expect(routeFor(.english, .english) == [])
    }

    @Test("pairs touching English are direct, all others pivot through English")
    func directOrPivot() {
        for s in Language.allCases {
            for t in Language.allCases where s != t {
                let expected = s == .english || t == .english
                    ? [pair(s, t)]
                    : [pair(s, .english), pair(.english, t)]
                #expect(routeFor(s, t) == expected, "\(s.code)→\(t.code)")
            }
        }
    }

    @Test("a model pair has English on one side and two different languages")
    func modelPairNeedsEnglish() {
        #expect(ModelPair(source: .russian, target: .german) == nil)
        #expect(ModelPair(source: .english, target: .english) == nil)
        #expect(ModelPair(source: .english, target: .russian)?.id == "en-ru")
        #expect(ModelPair(source: .ukrainian, target: .english)?.id == "uk-en")
    }
}
