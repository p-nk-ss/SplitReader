import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

/// A port of the non-legacy cases of `ReadingProgressManagerReadingPositionTest.kt`, on a real
/// `UserDefaults` suite: the plausible defects are key names (written to one key, read from
/// another; forgetting one book deleting another book's keys), which a fake cannot observe.
///
/// Not ported (iOS has no legacy keys, no migration and no `copyBook`): "the chapter shares the
/// legacy last_chapter key…", "legacyProgress reads…", "completing a migration…", "migrating a book
/// leaves a book whose uri extends it untouched", "a migration with no legacy progress…", and both
/// "copying a book…" cases.
struct ReadingProgressManagerTests {
    @Test("an unread book is at START")
    func unreadIsAtStart() async throws {
        try await withDefaults { defaults, _ in
            #expect(ReadingProgressManager(defaults: defaults).getReadingPosition("/b/x") == .START)
        }
    }

    @Test("a Reading position round-trips per book")
    func positionRoundTrips() async throws {
        try await withDefaults { defaults, _ in
            let manager = ReadingProgressManager(defaults: defaults)
            manager.saveReadingPosition("/b/x", ReadingPosition(chapter: 3, paragraph: 7, offset: 42))
            manager.saveReadingPosition("/b/y", ReadingPosition(chapter: 1, paragraph: 2, offset: 0))
            #expect(manager.getReadingPosition("/b/x") == ReadingPosition(chapter: 3, paragraph: 7, offset: 42))
            #expect(manager.getReadingPosition("/b/y") == ReadingPosition(chapter: 1, paragraph: 2, offset: 0))
        }
    }

    @Test("the keys are Android's")
    func keysAreAndroids() async throws {
        try await withDefaults { defaults, name in
            let manager = ReadingProgressManager(defaults: defaults)
            manager.saveReadingPosition("/b/x", ReadingPosition(chapter: 3, paragraph: 7, offset: 42))
            manager.saveProgress("/b/x", 0.25)
            manager.saveExcerpt("/b/x", "excerpt")
            manager.markFinished("/b/x")
            #expect(storedKeys(name) == [
                "finished_/b/x", "last_chapter_/b/x", "last_excerpt_/b/x", "last_paragraph_/b/x",
                "last_paragraph_offset_/b/x", "progress_/b/x",
            ])
        }
    }

    @Test("forgetting a book removes every key stored for it")
    func forgetRemovesEveryKey() async throws {
        try await withDefaults { defaults, name in
            let manager = ReadingProgressManager(defaults: defaults)
            manager.saveReadingPosition("/b/x", ReadingPosition(chapter: 3, paragraph: 7, offset: 42))
            manager.saveProgress("/b/x", 0.25)
            manager.saveExcerpt("/b/x", "excerpt")
            manager.markFinished("/b/x")
            defaults.set("de", forKey: "source_language_/b/x") // Phase 2 writes it

            manager.forgetBook("/b/x")

            #expect(storedKeys(name).filter { $0.contains("/b/x") } == [])
            #expect(manager.getReadingPosition("/b/x") == .START)
            #expect(manager.getProgress("/b/x") == nil)
            #expect(manager.getExcerpt("/b/x") == nil)
            #expect(manager.isFinished("/b/x") == false)
        }
    }

    @Test("forgetting a book leaves a book whose uri extends it untouched")
    func forgetLeavesExtendingUri() async throws {
        try await withDefaults { defaults, _ in
            let manager = ReadingProgressManager(defaults: defaults)
            for uri in ["/b/a", "/b/a_1"] {
                manager.saveReadingPosition(uri, ReadingPosition(chapter: 1, paragraph: 6, offset: 8))
                manager.saveProgress(uri, 0.5)
                manager.saveExcerpt(uri, "e")
                manager.markFinished(uri)
            }

            manager.forgetBook("/b/a")

            #expect(manager.getReadingPosition("/b/a_1") == ReadingPosition(chapter: 1, paragraph: 6, offset: 8))
            #expect(manager.getProgress("/b/a_1") == 0.5)
            #expect(manager.getExcerpt("/b/a_1") == "e")
            #expect(manager.isFinished("/b/a_1"))
        }
    }

    @Test("progress is null until saved and round-trips")
    func progressRoundTrips() async throws {
        try await withDefaults { defaults, _ in
            let manager = ReadingProgressManager(defaults: defaults)
            #expect(manager.getProgress("/b/x") == nil)
            manager.saveProgress("/b/x", 0.25)
            #expect(manager.getProgress("/b/x") == 0.25)
        }
    }

    @Test("an excerpt and the finished mark round-trip, absent until saved")
    func excerptAndFinishedRoundTrip() async throws {
        try await withDefaults { defaults, _ in
            let manager = ReadingProgressManager(defaults: defaults)
            #expect(manager.getExcerpt("/b/x") == nil)
            #expect(manager.isFinished("/b/x") == false)
            manager.saveExcerpt("/b/x", "Call me Ishmael")
            manager.markFinished("/b/x")
            #expect(manager.getExcerpt("/b/x") == "Call me Ishmael")
            #expect(manager.isFinished("/b/x"))
            #expect(manager.isFinished("/b/y") == false)
        }
    }

    @Test("a second instance over the same suite reads what the first wrote")
    func persistsAcrossInstances() async throws {
        try await withDefaults { defaults, name in
            ReadingProgressManager(defaults: defaults).saveReadingPosition("/b/x", ReadingPosition(chapter: 2, paragraph: 1))
            let other = try #require(UserDefaults(suiteName: name))
            #expect(ReadingProgressManager(defaults: other).getReadingPosition("/b/x") == ReadingPosition(chapter: 2, paragraph: 1))
        }
    }
}
