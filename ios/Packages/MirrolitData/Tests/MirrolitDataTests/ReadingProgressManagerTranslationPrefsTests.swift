import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

/// The translation fields of `ReadingProgressManager` (`ReadingProgressManager.kt`: keys
/// `show_translation`, `split_ratio`, `target_language`, `source_language_<uri>`).
struct ReadingProgressManagerTranslationPrefsTests {

    @Test("nothing stored: translation on, ratio 0.5, English target, no source choice")
    func defaults() {
        let manager = ReadingProgressManager(store: InMemoryKeyValueStore())
        #expect(manager.appearance.showTranslation == true)
        #expect(manager.appearance.splitRatio == 0.5)
        #expect(manager.getTargetLanguage() == .english)
        #expect(manager.getSourceLanguage("book") == nil)
    }

    @Test("show_translation and split_ratio are stored under Android's keys and read back")
    func appearanceRoundTrip() {
        let store = InMemoryKeyValueStore()
        ReadingProgressManager(store: store).updateAppearance {
            var a = $0
            a.showTranslation = false
            a.splitRatio = 0.65
            return a
        }
        #expect(store.object(forKey: "show_translation") as? Bool == false)
        #expect(store.object(forKey: "split_ratio") as? Float == 0.65)
        let again = ReadingProgressManager(store: store).appearance
        #expect(again.showTranslation == false)
        #expect(again.splitRatio == 0.65)
    }

    @Test("a stored split ratio outside the range reads clamped")
    func storedRatioClamped() {
        let store = InMemoryKeyValueStore()
        store.set(Float(0.1), forKey: "split_ratio")
        #expect(ReadingProgressManager(store: store).appearance.splitRatio == 0.3)
        store.set(Float(0.9), forKey: "split_ratio")
        #expect(ReadingProgressManager(store: store).appearance.splitRatio == 0.7)
    }

    @Test("an update writes only the translation key it changed")
    func onlyChangedKeysWritten() {
        let store = InMemoryKeyValueStore()
        let manager = ReadingProgressManager(store: store)
        manager.updateAppearance { var a = $0; a.splitRatio = 0.4; return a }
        #expect(store.storedKeys == ["split_ratio"])
        manager.updateAppearance { var a = $0; a.showTranslation = false; return a }
        #expect(Set(store.storedKeys) == ["split_ratio", "show_translation"])
    }

    @Test("the target language is stored as its code and read back")
    func targetRoundTrip() {
        let store = InMemoryKeyValueStore()
        let manager = ReadingProgressManager(store: store)
        manager.setTargetLanguage(.russian)
        #expect(store.object(forKey: "target_language") as? String == "ru")
        #expect(ReadingProgressManager(store: store).getTargetLanguage() == .russian)
    }

    @Test("an unknown stored target code reads as English")
    func unknownTarget() {
        let store = InMemoryKeyValueStore()
        store.set("xx", forKey: "target_language")
        #expect(ReadingProgressManager(store: store).getTargetLanguage() == .english)
    }

    @Test("a source language is per book, stored as its code, and nil clears it")
    func sourceRoundTrip() {
        let store = InMemoryKeyValueStore()
        let manager = ReadingProgressManager(store: store)
        manager.setSourceLanguage("a", .german)
        manager.setSourceLanguage("b", .french)
        #expect(store.object(forKey: "source_language_a") as? String == "de")
        #expect(manager.getSourceLanguage("a") == .german)
        #expect(manager.getSourceLanguage("b") == .french)
        manager.setSourceLanguage("a", nil)
        #expect(manager.getSourceLanguage("a") == nil)
        #expect(manager.getSourceLanguage("b") == .french)
        #expect(store.object(forKey: "source_language_a") == nil)
    }

    @Test("an unknown stored source code reads as no choice")
    func unknownSource() {
        let store = InMemoryKeyValueStore()
        store.set("xx", forKey: "source_language_a")
        #expect(ReadingProgressManager(store: store).getSourceLanguage("a") == nil)
    }

    @Test("forgetBook removes the book's source language and leaves another book's")
    func forgetBookRemovesSource() {
        let store = InMemoryKeyValueStore()
        let manager = ReadingProgressManager(store: store)
        manager.setSourceLanguage("a", .german)
        manager.setSourceLanguage("b", .french)
        manager.forgetBook("a")
        #expect(manager.getSourceLanguage("a") == nil)
        #expect(manager.getSourceLanguage("b") == .french)
    }
}
