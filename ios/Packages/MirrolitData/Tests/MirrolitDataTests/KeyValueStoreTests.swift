import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

/// The contract of the key-value seam under the preference classes, for the in-memory store the
/// tests use and the `UserDefaults` store the app uses. The `UserDefaults` cases share the one fixed
/// suite `suiteName` (emptied before and after each case; one file, reused, never one per run), so
/// the cases run one at a time.
@Suite(.serialized)
struct KeyValueStoreTests {
    static let suiteName = "io.mirrolit.tests.keyvalue"

    enum Kind: String, CustomTestStringConvertible, CaseIterable, Sendable {
        case inMemory, userDefaults
        var testDescription: String { rawValue }
    }

    @Test("Int, Float, Bool and String round-trip with the type they were stored with", arguments: Kind.allCases)
    func roundTrip(_ kind: Kind) async throws {
        try await withStore(kind) { store in
            store.set(42, forKey: "int")
            store.set(Float(0.1), forKey: "float")
            store.set(true, forKey: "bool")
            store.set("text", forKey: "string")

            #expect(store.object(forKey: "int") as? Int == 42)
            #expect(store.object(forKey: "float") as? Float == Float(0.1))
            #expect(store.object(forKey: "bool") as? Bool == true)
            #expect(store.object(forKey: "string") as? String == "text")
        }
    }

    @Test("a missing key is nil", arguments: Kind.allCases)
    func missingIsNil(_ kind: Kind) async throws {
        try await withStore(kind) { store in
            store.set(1, forKey: "other")
            #expect(store.object(forKey: "missing") == nil)
        }
    }

    @Test("setting nil removes the key", arguments: Kind.allCases)
    func setNilRemoves(_ kind: Kind) async throws {
        try await withStore(kind) { store in
            store.set("text", forKey: "key")
            store.set(nil, forKey: "key")
            #expect(store.object(forKey: "key") == nil)
        }
    }

    @Test("changes(of:) fires once per write of that key, not for another key", arguments: Kind.allCases)
    func changesPerWrite(_ kind: Kind) async throws {
        try await withStore(kind) { store in
            let watched = StreamCollector(store.changes(of: "watched"))
            let other = StreamCollector(store.changes(of: "other"))
            defer { watched.stop(); other.stop() }

            store.set("a", forKey: "watched")
            store.set("a", forKey: "watched") // the same value again is still a write
            store.set(1, forKey: "other")
            store.set(nil, forKey: "watched")

            await watched.waitFor(count: 3)
            await other.waitFor(count: 1)
            // No signal: the events carry no value, so a marker write cannot be told from an extra
            // event, and a stream reports nothing when its buffer is drained (seam: a typed event, so a
            // marker write could be told apart).
            await settle(.milliseconds(50))
            #expect(watched.values.count == 3)
            #expect(other.values.count == 1)
        }
    }

    @Test("a write through another instance over the same suite is seen")
    func anotherInstanceIsSeen() async throws {
        try await withStore(.userDefaults) { store in
            let changes = StreamCollector(store.changes(of: "key"))
            defer { changes.stop() }

            UserDefaultsStore(suiteName: Self.suiteName).set("written", forKey: "key")

            #expect(store.object(forKey: "key") as? String == "written")
            await changes.waitFor(count: 1)
            // No signal: as in `changesPerWrite`, an event carries no value to mark the last one (seam:
            // a typed event).
            await settle(.milliseconds(50))
            #expect(changes.values.count == 1)
        }
    }

    /// The manager's typed reads of what the plist hands back (NSNumber), which the in-memory
    /// store (the original Swift values) never exercises.
    @Test("ReadingProgressManager round-trips through UserDefaults")
    func readingProgressManagerRoundTrip() async throws {
        try await withStore(.userDefaults) { store in
            let manager = ReadingProgressManager(store: store)
            manager.saveReadingPosition("/b/x", ReadingPosition(chapter: 3, paragraph: 7, offset: 42))
            manager.saveProgress("/b/x", 0.25)
            manager.updateAppearance { appearance in
                var changed = appearance
                changed.textSize = 22
                changed.theme = .NIGHT
                changed.hyphenate = false
                return changed
            }

            let fresh = ReadingProgressManager(store: UserDefaultsStore(suiteName: Self.suiteName))
            #expect(fresh.getReadingPosition("/b/x") == ReadingPosition(chapter: 3, paragraph: 7, offset: 42))
            #expect(fresh.getProgress("/b/x") == 0.25)
            #expect(fresh.appearance.textSize == 22)
            #expect(fresh.appearance.theme == .NIGHT)
            #expect(fresh.appearance.hyphenate == false)
        }
    }

    /// A fresh store of `kind`: the `UserDefaults` suite is emptied before and after `body`.
    private func withStore(_ kind: Kind, _ body: (any KeyValueStore) async throws -> Void) async throws {
        switch kind {
        case .inMemory:
            try await body(InMemoryKeyValueStore())
        case .userDefaults:
            UserDefaultsStore.erase(suiteName: Self.suiteName)
            defer { UserDefaultsStore.erase(suiteName: Self.suiteName) }
            try await body(UserDefaultsStore(suiteName: Self.suiteName))
        }
    }
}
