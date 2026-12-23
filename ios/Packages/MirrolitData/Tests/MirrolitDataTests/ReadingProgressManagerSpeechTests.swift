import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

/// The read-aloud rate and pitch of `ReadingProgressManager.kt` (`saveTtsRate` … `getTtsPitch`):
/// global keys under Android's names, stored and read back unclamped (the clamps are
/// `SpeechTuning`'s), outside the appearance and the per-book data.
struct ReadingProgressManagerSpeechTests {
    @Test("a fresh store reads the default rate and pitch")
    func freshStoreReadsTheDefaults() {
        let manager = ReadingProgressManager(store: InMemoryKeyValueStore())
        #expect(manager.getTtsRate() == 1)
        #expect(manager.getTtsPitch() == 1)
    }

    @Test("the rate is stored under Android's key tts_rate")
    func rateUnderAndroidsKey() {
        let store = InMemoryKeyValueStore()
        let manager = ReadingProgressManager(store: store)
        manager.saveTtsRate(1.25)
        #expect((store.object(forKey: "tts_rate") as? NSNumber)?.floatValue == 1.25)
        #expect(manager.getTtsRate() == 1.25)
    }

    @Test("the pitch is stored under Android's key tts_pitch")
    func pitchUnderAndroidsKey() {
        let store = InMemoryKeyValueStore()
        let manager = ReadingProgressManager(store: store)
        manager.saveTtsPitch(1.25)
        #expect((store.object(forKey: "tts_pitch") as? NSNumber)?.floatValue == 1.25)
        #expect(manager.getTtsPitch() == 1.25)
    }

    @Test("a second manager over the same store reads the rate and pitch back")
    func rateAndPitchPersist() {
        let store = InMemoryKeyValueStore()
        let first = ReadingProgressManager(store: store)
        first.saveTtsRate(1.75)
        first.saveTtsPitch(0.75)
        let second = ReadingProgressManager(store: store)
        #expect(second.getTtsRate() == 1.75)
        #expect(second.getTtsPitch() == 0.75)
    }

    @Test("a stored value outside the range is read as it is: the manager does not clamp")
    func storedValueIsNotClamped() {
        let store = InMemoryKeyValueStore()
        store.set(Float(7), forKey: "tts_rate")
        store.set(Float(7), forKey: "tts_pitch")
        let manager = ReadingProgressManager(store: store)
        #expect(manager.getTtsRate() == 7)
        #expect(manager.getTtsPitch() == 7)
    }

    @Test("a stored value that is not a number reads as the default")
    func storedNonNumberIsTheDefault() {
        let store = InMemoryKeyValueStore()
        store.set("fast", forKey: "tts_rate")
        store.set("high", forKey: "tts_pitch")
        let manager = ReadingProgressManager(store: store)
        #expect(manager.getTtsRate() == 1.0)
        #expect(manager.getTtsPitch() == 1.0)
    }

    @Test("forgetting a book leaves the rate and pitch")
    func forgetBookLeavesThem() {
        let store = InMemoryKeyValueStore()
        let manager = ReadingProgressManager(store: store)
        manager.saveTtsRate(1.5)
        manager.saveTtsPitch(0.5)
        manager.forgetBook("b")
        #expect(store.storedKeys == ["tts_pitch", "tts_rate"])
    }

    @Test("an appearance update leaves the rate and pitch")
    func appearanceUpdateLeavesThem() {
        let store = InMemoryKeyValueStore()
        let manager = ReadingProgressManager(store: store)
        manager.saveTtsRate(1.5)
        manager.saveTtsPitch(0.5)
        manager.updateAppearance { var next = $0; next.textSize = ReadingDefaults.TEXT_SIZE_RANGE.upperBound; return next }
        #expect(store.storedKeys == ["text_size", "tts_pitch", "tts_rate"])
        #expect(manager.getTtsRate() == 1.5)
        #expect(manager.getTtsPitch() == 0.5)
    }

    @Test("saving the rate or pitch publishes nothing on the appearance stream")
    func savingPublishesNoAppearance() async {
        let manager = ReadingProgressManager(store: InMemoryKeyValueStore())
        let updates = StreamCollector(manager.appearanceUpdates())
        defer { updates.stop() }
        manager.saveTtsRate(1.5)
        manager.saveTtsPitch(0.5)
        // A marker change: publication is in order, so anything the saves published comes before it.
        manager.updateAppearance { var next = $0; next.textSize = ReadingDefaults.TEXT_SIZE_RANGE.upperBound; return next }
        await updates.waitFor(count: 2)
        #expect(updates.values.map(\.textSize) == [ReadingDefaults.TEXT_SIZE, ReadingDefaults.TEXT_SIZE_RANGE.upperBound])
    }
}
