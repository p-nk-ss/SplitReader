import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

/// The chosen translator in `ReadingProgressManager` (`ReadingProgressManager.kt` L221–241, minus
/// the LibreTranslate retirement and the notice): key `translator_provider`, the provider's name.
struct ReadingProgressManagerTranslatorTests {

    @Test("nothing chosen reads as no choice")
    func nothingChosen() {
        #expect(ReadingProgressManager(store: InMemoryKeyValueStore()).getTranslatorProvider() == nil)
    }

    @Test("a choice is stored under Android's key and name, and read back")
    func roundTrip() {
        let store = InMemoryKeyValueStore()
        let manager = ReadingProgressManager(store: store)
        manager.setTranslatorProvider(.deepl)
        #expect(store.object(forKey: "translator_provider") as? String == "DEEPL")
        #expect(manager.getTranslatorProvider() == .deepl)
        manager.setTranslatorProvider(.bergamot)
        #expect(ReadingProgressManager(store: store).getTranslatorProvider() == .bergamot)
    }

    @Test("an unknown stored provider reads as no choice and stays on disk")
    func unknownStored() {
        let store = InMemoryKeyValueStore()
        store.set("MLKIT", forKey: "translator_provider")
        let manager = ReadingProgressManager(store: store)
        #expect(manager.getTranslatorProvider() == nil)
        #expect(store.object(forKey: "translator_provider") as? String == "MLKIT")
    }

    @Test("a cleared choice reads as no choice")
    func cleared() {
        let store = InMemoryKeyValueStore()
        let manager = ReadingProgressManager(store: store)
        manager.setTranslatorProvider(.azure)
        manager.clearTranslatorProvider()
        #expect(manager.getTranslatorProvider() == nil)
        #expect(store.storedKeys == [])
    }
}
