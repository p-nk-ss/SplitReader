import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

/// A port of `ReadingProgressManagerAppearanceTest.kt`: `appearance` / `updateAppearance` over
/// Android's global keys, on the in-memory store (the `UserDefaults` round-trip:
/// `KeyValueStoreTests`). The plausible defects are key names (a field written under a sibling's
/// key), dropped sanitization, writes of unchanged keys and lost or doubled publications.
///
/// Not ported (iOS has no vertical split ratio, orientation lock or portrait hint):
/// "the two split ratios are independent", "the horizontal ratio leaves the vertical one alone",
/// "the two ratios hold independent values simultaneously", "an unrelated updateAppearance leaves
/// orientation unset" (its rule, only changed keys are written, is "an update writes only the keys
/// of the fields it changed" here) and "the portrait hint flag round-trips".
struct ReadingProgressManagerAppearanceTests {
    /// Every appearance key, with a stored value away from its default.
    private static var everyKeySeeded: [String: Any] { [
        "reader_theme": "NIGHT",
        "reading_font": "MONO",
        "text_size": Float(20),
        "line_height_multiplier": Float(1.8),
        "letter_spacing": Float(0.5),
        "text_indent": Float(10),
        "paragraph_spacing": Float(20),
        "horizontal_margin": Float(12),
        "justify_text": false,
        "show_illustrations": false,
        "hyphenate": false,
        "show_translation": false,
        "split_ratio": Float(0.6),
    ] }

    private static func seeded(_ values: [String: Any]) -> InMemoryKeyValueStore {
        let store = InMemoryKeyValueStore()
        for (key, value) in values { store.set(value, forKey: key) }
        return store
    }

    @Test("values stored under the existing keys are read back")
    func storedValuesAreRead() {
        let store = Self.seeded([
            "reader_theme": "NIGHT",
            "reading_font": "MONO",
            "text_size": Float(20),
            "horizontal_margin": Float(12),
            "show_illustrations": false,
        ])

        let appearance = ReadingProgressManager(store: store).appearance

        #expect(appearance.theme == .NIGHT)
        #expect(appearance.font == .MONO)
        #expect(appearance.textSize == 20)
        #expect(appearance.horizontalMargin == 12)
        #expect(appearance.showIllustrations == false)
    }

    @Test("every key is read from its own name")
    func everyKeyIsRead() {
        let appearance = ReadingProgressManager(store: Self.seeded(Self.everyKeySeeded)).appearance

        #expect(appearance == ReadingAppearance(
            theme: .NIGHT, font: .MONO, textSize: 20, lineHeight: 1.8, letterSpacing: 0.5,
            textIndent: 10, paragraphSpacing: 20, horizontalMargin: 12, justify: false,
            hyphenate: false, showIllustrations: false, showTranslation: false, splitRatio: 0.6))
    }

    @Test("a stored DEFAULT theme and junk numbers come back sanitized")
    func junkIsSanitized() {
        let store = Self.seeded(["reader_theme": "DEFAULT", "text_size": Float(999)])

        let appearance = ReadingProgressManager(store: store).appearance

        #expect(appearance.theme == .PAPER)
        #expect(appearance.textSize == ReadingDefaults.TEXT_SIZE_RANGE.upperBound)
    }

    @Test("updateAppearance saves and publishes")
    func updateSavesAndPublishes() async {
        let store = InMemoryKeyValueStore()
        let manager = ReadingProgressManager(store: store)
        let updates = StreamCollector(manager.appearanceUpdates())
        defer { updates.stop() }

        manager.updateAppearance { $0.with(\.textSize, 22) }

        #expect(manager.appearance.textSize == 22)
        await updates.waitFor(count: 2)
        #expect(updates.values.map(\.textSize) == [ReadingDefaults.TEXT_SIZE, 22])
        #expect(ReadingProgressManager(store: store).appearance.textSize == 22)
    }

    @Test("updating one field leaves the other keys alone")
    func oneFieldLeavesOthers() {
        let store = Self.seeded(Self.everyKeySeeded)
        let manager = ReadingProgressManager(store: store)

        manager.updateAppearance { $0.with(\.letterSpacing, 1.2) }

        #expect(store.object(forKey: "letter_spacing") as? Float == 1.2)
        for (key, value) in Self.everyKeySeeded where key != "letter_spacing" {
            #expect(store.object(forKey: key) as? NSObject == value as? NSObject, "\(key)")
        }
    }

    @Test("an update writes only the keys of the fields it changed")
    func onlyChangedKeysAreWritten() {
        let store = RecordingStore()
        let manager = ReadingProgressManager(store: store)

        manager.updateAppearance { $0.with(\.letterSpacing, 1.2).with(\.theme, .SEPIA) }

        #expect(store.writes.sorted() == ["letter_spacing", "reader_theme"])
    }

    @Test("updateAppearance clamps")
    func updateClamps() {
        let store = InMemoryKeyValueStore()
        let manager = ReadingProgressManager(store: store)

        manager.updateAppearance { $0.with(\.horizontalMargin, 999) }

        let max = ReadingDefaults.HORIZONTAL_MARGIN_RANGE.upperBound
        #expect(manager.appearance.horizontalMargin == max)
        #expect(store.object(forKey: "horizontal_margin") as? Float == max)
    }

    @Test("unset preferences fall back to the declared defaults")
    func unsetFallsBackToDefaults() {
        #expect(ReadingProgressManager(store: InMemoryKeyValueStore()).appearance == .defaults)
    }

    @Test("every field round-trips through a fresh manager")
    func everyFieldRoundTrips() {
        let store = InMemoryKeyValueStore()
        let expected = ReadingAppearance(
            theme: .NIGHT, font: .LORA, textSize: 22, lineHeight: 1.8, letterSpacing: 0.6,
            textIndent: 14, paragraphSpacing: 30, horizontalMargin: 10, justify: false,
            hyphenate: false, showIllustrations: false, showTranslation: false, splitRatio: 0.6)

        ReadingProgressManager(store: store).updateAppearance { _ in expected }

        #expect(ReadingProgressManager(store: store).appearance == expected)
    }

    // New on iOS.

    @Test("hyphenate defaults to on and round-trips")
    func hyphenateRoundTrips() {
        let store = InMemoryKeyValueStore()
        let manager = ReadingProgressManager(store: store)
        #expect(manager.appearance.hyphenate == ReadingDefaults.HYPHENATE)
        #expect(manager.appearance.hyphenate)

        manager.updateAppearance { $0.with(\.hyphenate, false) }

        #expect(store.object(forKey: "hyphenate") as? Bool == false)
        #expect(ReadingProgressManager(store: store).appearance.hyphenate == false)
    }

    @Test("an update that changes nothing writes nothing and publishes nothing")
    func noChangeNoWriteNoPublish() async throws {
        let store = RecordingStore()
        let manager = ReadingProgressManager(store: store)
        let updates = StreamCollector(manager.appearanceUpdates())
        defer { updates.stop() }
        manager.updateAppearance { $0.with(\.textSize, ReadingDefaults.TEXT_SIZE_RANGE.upperBound) }
        await updates.waitFor(count: 2)

        manager.updateAppearance { $0 }
        // Out of range, clamped back to the value it already has.
        manager.updateAppearance { $0.with(\.textSize, 999) }

        #expect(store.writes == ["text_size"])  // written in the update's own call
        // The marker: a real change through the same lock and streams. Anything the two updates
        // above published arrives before it.
        manager.updateAppearance { $0.with(\.textSize, ReadingDefaults.TEXT_SIZE) }
        await updates.waitFor(count: 3)
        #expect(updates.values.map(\.textSize)
            == [ReadingDefaults.TEXT_SIZE, ReadingDefaults.TEXT_SIZE_RANGE.upperBound, ReadingDefaults.TEXT_SIZE])
    }

    @Test("a second manager over the same store reads what the first wrote")
    func secondManagerReads() {
        let store = InMemoryKeyValueStore()
        ReadingProgressManager(store: store).updateAppearance { $0.with(\.theme, .AMOLED).with(\.font, .INTER) }

        let second = ReadingProgressManager(store: store).appearance

        #expect(second.theme == .AMOLED)
        #expect(second.font == .INTER)
    }

    @Test("two streams both get the current value first, then each change once")
    func twoStreams() async throws {
        let manager = ReadingProgressManager(store: InMemoryKeyValueStore())
        manager.updateAppearance { $0.with(\.textSize, 18) }
        let first = StreamCollector(manager.appearanceUpdates())
        let second = StreamCollector(manager.appearanceUpdates())
        defer { first.stop(); second.stop() }

        manager.updateAppearance { $0.with(\.textSize, 20) }
        manager.updateAppearance { $0.with(\.textSize, 24) }

        // The marker: one more change. A change published twice arrives before it.
        manager.updateAppearance { $0.with(\.textSize, 28) }
        await first.waitFor(count: 4)
        await second.waitFor(count: 4)
        #expect(first.values.map(\.textSize) == [18, 20, 24, 28])
        #expect(second.values.map(\.textSize) == [18, 20, 24, 28])
    }

    @Test("100 concurrent updates of different fields lose none")
    func concurrentUpdatesLoseNone() async {
        let store = InMemoryKeyValueStore()
        let manager = ReadingProgressManager(store: store)

        // Each task raises one of two fields by one step: a read-modify-write that is not
        // serialized loses steps.
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<100 {
                group.addTask {
                    if i.isMultiple(of: 2) {
                        manager.updateAppearance { $0.with(\.textIndent, $0.textIndent + 0.25) }
                    } else {
                        manager.updateAppearance { $0.with(\.paragraphSpacing, $0.paragraphSpacing + 0.25) }
                    }
                }
            }
        }

        #expect(manager.appearance.textIndent == ReadingDefaults.TEXT_INDENT + 12.5)
        #expect(manager.appearance.paragraphSpacing == ReadingDefaults.PARAGRAPH_SPACING + 12.5)
        let fresh = ReadingProgressManager(store: store).appearance
        #expect(fresh.textIndent == ReadingDefaults.TEXT_INDENT + 12.5)
        #expect(fresh.paragraphSpacing == ReadingDefaults.PARAGRAPH_SPACING + 12.5)
    }

    @Test("forgetting a book leaves the appearance")
    func forgetLeavesAppearance() {
        let store = Self.seeded(Self.everyKeySeeded)
        let manager = ReadingProgressManager(store: store)
        manager.saveReadingPosition("/b/x", ReadingPosition(chapter: 1, paragraph: 2, offset: 3))

        manager.forgetBook("/b/x")

        #expect(store.storedKeys == Self.everyKeySeeded.keys.sorted())
        #expect(ReadingProgressManager(store: store).appearance.theme == .NIGHT)
    }

    @Test("a transform that reads the manager's appearance returns")
    func transformReadingAppearanceReturns() {
        let manager = ReadingProgressManager(store: InMemoryKeyValueStore())
        let done = DispatchSemaphore(value: 0)
        // On a thread of its own: a deadlock there leaves the test able to fail after the wait.
        Thread {
            manager.updateAppearance { _ in manager.appearance.with(\.textSize, 22) }
            done.signal()
        }.start()

        let returned = done.wait(timeout: .now() + 5) == .success
        #expect(returned, "updateAppearance never returned")
        // Read only if it returned: a deadlocked update still holds the lock.
        if returned { #expect(manager.appearance.textSize == 22) }
    }
}

/// An in-memory store that records the key of every write, in order.
private final class RecordingStore: KeyValueStore, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    private let inner = InMemoryKeyValueStore()

    var writes: [String] { lock.withLock { recorded } }

    func object(forKey key: String) -> Any? { inner.object(forKey: key) }

    func set(_ value: Any?, forKey key: String) {
        lock.withLock { recorded.append(key) }
        inner.set(value, forKey: key)
    }

    func changes(of key: String) -> AsyncStream<Void> { inner.changes(of: key) }
}

extension ReadingAppearance {
    /// A copy with one field changed (Kotlin: `copy(field = value)`).
    fileprivate func with<Value>(_ field: WritableKeyPath<ReadingAppearance, Value>, _ value: Value) -> ReadingAppearance {
        var copy = self
        copy[keyPath: field] = value
        return copy
    }
}
