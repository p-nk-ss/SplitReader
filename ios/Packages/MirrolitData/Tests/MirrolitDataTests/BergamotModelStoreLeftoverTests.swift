import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

/// `BergamotModelStore.removeLeftovers`, the clean-up at the app's start: another manifest version's
/// folder goes at once, an unfinished one of this version (stamp "1") after 7 days without a change;
/// an installed pack, a folder in use and anything the store did not name stay. Ages are the files'
/// own dates or the `now` handed in; nothing waits.
@Suite(.timeLimit(.minutes(1)))
struct BergamotModelStoreLeftoverTests {
    typealias Base = BergamotModelStoreTests

    static let enDe = ModelPair(source: .english, target: .german)!
    static let day: TimeInterval = 24 * 3600
    static let part = BergamotModelStore.model + ".gz.part"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let fm = FileManager.default

    /// A folder `name` under `root` holding `files`, it and every file last changed `days` before `now`.
    @discardableResult
    private func plant(_ root: URL, _ name: String, _ files: [String: String], days: Double) throws -> URL {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for (file, text) in files { try Data(text.utf8).write(to: dir.appendingPathComponent(file)) }
        for file in files.keys { try setAge(dir.appendingPathComponent(file), days: days) }
        try setAge(dir, days: days)
        return dir
    }

    private func setAge(_ url: URL, days: Double) throws {
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-days * Self.day)], ofItemAtPath: url.path)
    }

    private func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    /// The stamp and a cut download of this manifest version.
    private let unfinished = [BergamotModelStore.stamp: "1", part: "abc"]

    // MARK: What goes

    @Test("an unfinished download is removed once nothing in it has changed for 7 days",
          arguments: [(8.0, true), (7.0, true), (6.999, false), (6.0, false), (-30.0, false)])
    func abandoned(days: Double, removed: Bool) async throws {
        try await withTempDir { root in
            let s = Base.store(root, Base.fetcher())
            let dir = try plant(root, "en-ru", unfinished, days: days)
            await s.removeLeftovers(now: now)
            #expect(exists(dir) == !removed)
            #expect(exists(dir.appendingPathComponent(Self.part)) == !removed)
        }
    }

    @Test("one recent change keeps an unfinished download", arguments: [part, BergamotModelStore.stamp, ""])
    func recentChange(_ changed: String) async throws {
        try await withTempDir { root in
            let s = Base.store(root, Base.fetcher())
            let dir = try plant(root, "en-ru", unfinished, days: 30)
            try setAge(changed.isEmpty ? dir : dir.appendingPathComponent(changed), days: 1)
            await s.removeLeftovers(now: now)
            #expect(exists(dir.appendingPathComponent(Self.part)))
        }
    }

    @Test("another manifest version's folder is removed at once, whole or cut",
          arguments: [[BergamotModelStore.stamp: "0", part: "abc"],
                      [BergamotModelStore.stamp: "0", BergamotModelStore.marker: "0", BergamotModelStore.model: "m"],
                      [BergamotModelStore.stamp: "2", part: "abc"],
                      // No stamp: what a delete cut half-way leaves; the next download wipes it too.
                      [part: "abc"]])
    func otherVersion(_ files: [String: String]) async throws {
        try await withTempDir { root in
            let s = Base.store(root, Base.fetcher())
            let dir = try plant(root, "en-ru", files, days: 0)
            await s.removeLeftovers(now: now)
            #expect(!exists(dir))
            #expect(!s.isBusy(Base.enRu), "the pair's lock is given back")
            #expect(await Base.collect(s.ensure(Base.enRu)).error == nil)
            #expect(s.isInstalled(Base.enRu))
        }
    }

    // MARK: What stays

    @Test("an installed pack stays, however old, also without its stamp", arguments: [true, false])
    func installed(stamped: Bool) async throws {
        try await withTempDir { root in
            let s = Base.store(root, Base.fetcher())
            _ = await Base.collect(s.ensure(Base.enRu))
            if !stamped { try fm.removeItem(at: s.packDir(Base.enRu).appendingPathComponent(BergamotModelStore.stamp)) }
            await s.removeLeftovers(now: Date().addingTimeInterval(1000 * Self.day))
            #expect(s.isInstalled(Base.enRu))
            try s.verify(Base.enRu)
            #expect(await Base.firstInstalled(s) == [Base.enRu])
        }
    }

    /// Before the device's first unlock the app's files cannot be read: an installed pack then looks
    /// as if it had no marker or no stamp.
    @Test("a marker or stamp that is there but cannot be read keeps the folder",
          arguments: [BergamotModelStore.marker, BergamotModelStore.stamp])
    func unreadable(_ name: String) async throws {
        try await withTempDir { root in
            let s = Base.store(root, Base.fetcher())
            var files = [BergamotModelStore.stamp: "1", BergamotModelStore.model: "m"]
            if name == BergamotModelStore.marker { files[name] = "1" }
            let dir = try plant(root, "en-ru", files, days: 30)
            let locked = dir.appendingPathComponent(name)
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
            try #require(throws: (any Error).self) { try Data(contentsOf: locked) }
            await s.removeLeftovers(now: now)
            #expect(exists(dir.appendingPathComponent(BergamotModelStore.model)))
        }
    }

    /// The folder's own marker and stamp are readable; something inside it is not: a folder whose
    /// entries can be listed but not looked at (0o400), and one that cannot even be listed (0).
    @Test("a date that cannot be read keeps the folder", arguments: [0o400, 0])
    func unreadableDate(_ permissions: Int) async throws {
        try await withTempDir { root in
            let s = Base.store(root, Base.fetcher())
            let dir = try plant(root, "en-ru", unfinished, days: 30)
            let inner = try plant(dir, "inner", ["file": "x"], days: 30)
            try setAge(dir, days: 30)
            try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: inner.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: inner.path) }
            #expect(throws: (any Error).self) { try fm.attributesOfItem(atPath: inner.path + "/file") }
            await s.removeLeftovers(now: now)
            #expect(exists(dir.appendingPathComponent(Self.part)))
            #expect(exists(dir.appendingPathComponent(BergamotModelStore.stamp)))
        }
    }

    /// The stamp says whose files these are, so the 7-day rule applies: `ensure` would resume them.
    @Test("another version's marker beside a current stamp is an unfinished download of this version",
          arguments: [(6.0, false), (8.0, true)])
    func otherMarkerCurrentStamp(days: Double, removed: Bool) async throws {
        try await withTempDir { root in
            let s = Base.store(root, Base.fetcher())
            var files = unfinished
            files[BergamotModelStore.marker] = "0"
            let dir = try plant(root, "en-ru", files, days: days)
            await s.removeLeftovers(now: now)
            #expect(exists(dir.appendingPathComponent(Self.part)) == !removed)
        }
    }

    @Test("a link inside a pair's folder goes with it; its target stays, and its dates do not count")
    func linkInside() async throws {
        try await withTempDir { tmp in
            let root = tmp.appendingPathComponent("bergamot", isDirectory: true)
            let s = Base.store(root, Base.fetcher())
            let target = try plant(tmp, "elsewhere", ["fresh": "x"], days: 1)
            let dir = try plant(root, "en-ru", unfinished, days: 30)
            let link = dir.appendingPathComponent("link")
            try fm.createSymbolicLink(at: link, withDestinationURL: target)
            // The link's own date, not its target's.
            let old = timeval(tv_sec: Int(now.timeIntervalSince1970 - 30 * Self.day), tv_usec: 0)
            try #require(lutimes(link.path, [old, old]) == 0)
            try setAge(dir, days: 30)

            await s.removeLeftovers(now: now)

            #expect(!exists(dir), "the target's change yesterday is not the folder's")
            #expect(exists(target.appendingPathComponent("fresh")))
        }
    }

    @Test("a name the store did not make stays, and so does what a link points to")
    func foreignNames() async throws {
        try await withTempDir { tmp in
            let root = tmp.appendingPathComponent("bergamot", isDirectory: true)
            let s = Base.store(root, Base.fetcher())
            let old = [BergamotModelStore.stamp: "0", Self.part: "abc"]
            // Not a pair; more than a pair; the wrong case (of a pair not planted below: the Mac's disk
            // ignores case); no English side; one language; unknown codes.
            let names = ["notes", "en-ru.bak", "en-ru-2", "EN-fr", "de-fr", "en-en", "en-xx", "en-", "-"]
            let foreign = try names.map { try plant(root, $0, old, days: 30) }
            let file = root.appendingPathComponent("en-uk")
            try Data("0".utf8).write(to: file)
            try setAge(file, days: 30)
            let outside = try plant(tmp, "en-de", old, days: 30)
            let link = root.appendingPathComponent("en-de")
            try fm.createSymbolicLink(at: link, withDestinationURL: outside)
            let leftover = try plant(root, "en-ru", old, days: 30)

            await s.removeLeftovers(now: now)

            #expect(!exists(leftover), "the clean-up ran")
            for dir in foreign { #expect(exists(dir.appendingPathComponent(Self.part)), "\(dir.lastPathComponent)") }
            #expect(exists(file), "a file under a pair's name")
            #expect((try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil, "a link under a pair's name")
            #expect(exists(outside.appendingPathComponent(Self.part)))
            #expect(exists(outside.appendingPathComponent(BergamotModelStore.stamp)))
        }
    }

    @Test("with no packs folder yet nothing happens and none is made")
    func noRoot() async throws {
        try await withTempDir { tmp in
            let root = tmp.appendingPathComponent("bergamot", isDirectory: true)
            await Base.store(root, Base.fetcher()).removeLeftovers(now: now)
            #expect(!exists(root))
        }
    }

    // MARK: A download of the pair

    /// By the `now` handed in the running download's files are 8 days old: only the lock keeps them.
    /// The clean-up returns while the download is held at its gate, so it waits for nothing.
    @Test("a running download, alone or with another queued behind it, is not touched, nor waited for",
          arguments: [false, true])
    func runningDownload(withQueued: Bool) async throws {
        try await withTempDir { root in
            let fetcher = Base.fetcher()
            let gate = fetcher.pause("m.gz", atChunk: 2)
            let s = Base.store(root, fetcher)
            let running = Task { await Base.collect(s.ensure(Base.enRu)) }
            await gate.reached()
            let queued = withQueued ? Task { await Base.collect(s.ensure(Base.enRu)) } : nil
            await Base.until { s.queuedCount(Base.enRu) == (withQueued ? 1 : 0) }

            await s.removeLeftovers(now: Date().addingTimeInterval(8 * Self.day))

            #expect(s.isBusy(Base.enRu), "the download still runs")
            #expect(exists(s.packDir(Base.enRu).appendingPathComponent(Self.part)))
            gate.open()
            #expect(await Base.value(running).values.last == 1)
            if let queued { #expect(await Base.value(queued).values.last == 1) }
            #expect(fetcher.fetches(endingWith: "m.gz") == 1)
            #expect(Base.modelOnDisk(s) == Base.modelBytes)
        }
    }

    @Test("a download that asks for the pair while the clean-up judges it resumes its part")
    func downloadAsksMeanwhile() async throws {
        try await withTempDir { root in
            let fetcher = Base.fetcher(cutAfter: 5000)
            let s = Base.store(root, fetcher)
            #expect(await Base.collect(s.ensure(Base.enRu)).error is OfflinePackDownloadError)
            let asked = TaskBox()
            s.hooks.withLock {
                $0.beforeLeftoverRemoval = {
                    asked.set(Task { await Base.collect(s.ensure(Base.enRu)) })
                    await Base.until { s.queuedCount(Base.enRu) == 1 }
                }
            }

            await s.removeLeftovers(now: Date().addingTimeInterval(8 * Self.day))

            let download = try #require(asked.task, "the clean-up judged the folder")
            #expect(await Base.value(download).values.last == 1)
            #expect(fetcher.offsets.prefix(2) == [0, 4096], "resumed, not started over: \(fetcher.offsets)")
            #expect(Base.modelOnDisk(s) == Base.modelBytes)
        }
    }

    // MARK: A folder that cannot be removed

    @Test("a folder that cannot be removed does not stop the others and goes at the next start")
    func removalFails() async throws {
        try await withTempDir { root in
            let s = Base.store(root, Base.fetcher())
            // Judged in name order: the one that fails comes first.
            let stuck = try plant(root, Self.enDe.id, unfinished, days: 8)
            let other = try plant(root, Base.enRu.id, unfinished, days: 8)
            s.hooks.withLock {
                $0.removeDirectory = { url in
                    if url.lastPathComponent == Self.enDe.id {
                        try FileManager.default.removeItem(at: url.appendingPathComponent(Self.part))
                        throw CocoaError(.fileWriteNoPermission)
                    }
                    try FileManager.default.removeItem(at: url)
                }
            }
            await s.removeLeftovers(now: now)
            #expect(exists(stuck), "the removal failed")
            #expect(!exists(other))
            #expect(!s.isBusy(Self.enDe))

            s.hooks.withLock { $0.removeDirectory = { try FileManager.default.removeItem(at: $0) } }
            await s.removeLeftovers(now: Date())
            #expect(!exists(stuck), "not kept 7 more days for the change the failed removal made")
        }
    }
}

/// The download a hook started, for the test to wait for.
private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Task<BergamotModelStoreTests.Outcome, Never>?
    var task: Task<BergamotModelStoreTests.Outcome, Never>? { lock.withLock { stored } }
    func set(_ task: Task<BergamotModelStoreTests.Outcome, Never>) { lock.withLock { stored = task } }
}
