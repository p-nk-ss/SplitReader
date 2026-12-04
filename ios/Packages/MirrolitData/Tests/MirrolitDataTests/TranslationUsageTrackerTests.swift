import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

struct TranslationUsageTrackerTests {
    private static func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    @Test("the key is NAME_YYYY-MM of the injected date")
    func keyFromDate() {
        let store = InMemoryKeyValueStore()
        let instant = Self.date("2026-12-04T10:00:00Z")
        let tracker = TranslationUsageTracker(store: store, now: { instant })
        tracker.record(.deepl, characters: 7)
        #expect(store.storedKeys == ["DEEPL_2026-12"])
        #expect(tracker.usage(.deepl).charactersThisMonth == 7)
    }

    @Test("a month is the UTC month: 31 December 23:30 at UTC-5 counts in January")
    func utcMonthEdge() {
        let store = InMemoryKeyValueStore()
        let instant = Self.date("2026-12-31T23:30:00-05:00") // 2027-01-01 04:30 UTC
        TranslationUsageTracker(store: store, now: { instant }).record(.azure, characters: 3)
        #expect(store.storedKeys == ["AZURE_2027-01"])
    }

    @Test("zero and negative characters are ignored")
    func nonPositiveIgnored() {
        let store = InMemoryKeyValueStore()
        let tracker = TranslationUsageTracker(store: store)
        tracker.record(.deepl, characters: 0)
        tracker.record(.deepl, characters: -5)
        #expect(store.storedKeys.isEmpty)
        #expect(tracker.usage(.deepl).charactersThisMonth == 0)
    }

    @Test("limits per provider")
    func limits() {
        let tracker = TranslationUsageTracker(store: InMemoryKeyValueStore())
        #expect(tracker.usage(.googleCloud).monthlyLimit == 500_000)
        #expect(tracker.usage(.deepl).monthlyLimit == 500_000)
        #expect(tracker.usage(.azure).monthlyLimit == 2_000_000)
        #expect(tracker.usage(.bergamot).monthlyLimit == nil)
        #expect(tracker.usage(.quickTranslate).monthlyLimit == nil)
    }

    @Test("reset writes 0 for this month only")
    func resetThisMonthOnly() {
        let store = InMemoryKeyValueStore()
        store.set(Int64(99), forKey: "DEEPL_2026-11")
        let instant = Self.date("2026-12-04T10:00:00Z")
        let tracker = TranslationUsageTracker(store: store, now: { instant })
        tracker.record(.deepl, characters: 10)
        tracker.reset(.deepl)
        #expect(tracker.usage(.deepl).charactersThisMonth == 0)
        #expect(store.object(forKey: "DEEPL_2026-12") as? Int64 == 0)
        #expect(store.object(forKey: "DEEPL_2026-11") as? Int64 == 99)
    }

    @Test("1,000 concurrent record(1) count 1,000")
    func concurrentRecords() async {
        let tracker = TranslationUsageTracker(store: InMemoryKeyValueStore())
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<1_000 { group.addTask { tracker.record(.googleCloud, characters: 1) } }
        }
        #expect(tracker.usage(.googleCloud).charactersThisMonth == 1_000)
    }
}
