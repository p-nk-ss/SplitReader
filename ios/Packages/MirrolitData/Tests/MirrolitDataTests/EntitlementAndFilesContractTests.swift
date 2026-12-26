import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import MirrolitData

/// `EntitlementRepository`'s rules, run against `FakeEntitlement` and `EntitlementRepositoryImpl` over
/// `InMemoryKeyValueStore`. Not run: a change made through another instance over the same store (the
/// fake has no store; the real one's own tests cover it).
struct EntitlementContractTests {
    private func entitlement(_ adapter: PortAdapter) -> any EntitlementRepository {
        switch adapter {
        case .inMemory: FakeEntitlement()
        case .real: EntitlementRepositoryImpl(store: InMemoryKeyValueStore())
        }
    }

    @Test("free by default; a set value is read back", arguments: PortAdapter.allCases)
    func readBack(_ adapter: PortAdapter) async {
        let e = entitlement(adapter)
        #expect(await e.isPremium() == false)
        e.setPremium(true)
        #expect(await e.isPremium() == true)
        e.setPremium(false)
        #expect(await e.isPremium() == false)
    }

    @Test("a stream gives the current value first, then only changes", arguments: PortAdapter.allCases)
    func onlyChanges(_ adapter: PortAdapter) async {
        let e = entitlement(adapter)
        e.setPremium(true)
        let updates = StreamCollector(e.premiumUpdates())
        defer { updates.stop() }
        await updates.waitFor(count: 1)

        e.setPremium(true)
        e.setPremium(false)
        await updates.waitFor(count: 2)
        e.setPremium(false)
        e.setPremium(true)
        await updates.waitFor(count: 3)

        #expect(updates.values == [true, false, true])
    }

    @Test("under concurrent sets a consumer ends on the stored value and never gets a value twice in a row", arguments: PortAdapter.allCases)
    func concurrentSets(_ adapter: PortAdapter) async {
        let e = entitlement(adapter)
        let updates = StreamCollector(e.premiumUpdates())
        defer { updates.stop() }
        await updates.waitFor(count: 1)

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<400 { group.addTask { e.setPremium(i % 3 == 0) } }
        }
        // Catches a consumer left on a stale value only when the poll does not land at the moment
        // it passes through the stored one (a Bool): probabilistic in catching, never failing a
        // correct adapter.
        let stored = await e.isPremium()
        await waitUntil { updates.values.last == stored }
        let values = updates.values
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 != $1 }, "an equal value delivered again")
    }
}

/// `BookContentKeys`' rules, run against `FakeBookContentKeys` and `FileBookContentKeys`. Not run:
/// the fake's `unreadable` and `gate` switches (test seams, no real counterpart).
struct BookContentKeysContractTests {
    private func keys(_ adapter: PortAdapter) -> any BookContentKeys {
        switch adapter {
        case .inMemory: FakeBookContentKeys()
        case .real: FileBookContentKeys()
        }
    }

    @Test("the key is the SHA-256 of the content, 64 lower-case hex characters; the same content has the same key", arguments: PortAdapter.allCases)
    func sha256(_ adapter: PortAdapter) async throws {
        try await withTempDir { root in
            let a = root.appendingPathComponent("a.epub"), b = root.appendingPathComponent("b.fb2")
            let empty = root.appendingPathComponent("empty")
            try Data("abc".utf8).write(to: a)
            try Data("abc".utf8).write(to: b)
            try Data().write(to: empty)
            let k = keys(adapter)
            #expect(await k.keyOf(a) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
            #expect(await k.keyOf(b) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
            #expect(await k.keyOf(empty) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        }
    }

    @Test("a file that cannot be read has no key", arguments: PortAdapter.allCases)
    func unreadable(_ adapter: PortAdapter) async throws {
        try await withTempDir { root in
            #expect(await keys(adapter).keyOf(root.appendingPathComponent("missing")) == nil)
            #expect(await keys(adapter).keyOf(root) == nil, "a folder")
        }
    }

    @Test("a read in a cancelled task has no key", arguments: PortAdapter.allCases)
    func cancelled(_ adapter: PortAdapter) async throws {
        try await withTempDir { root in
            let file = root.appendingPathComponent("a")
            try Data("abc".utf8).write(to: file)
            let k = keys(adapter)
            let key = await Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return await k.keyOf(file)
            }.value
            #expect(key == nil)
        }
    }
}

/// `BookFiles`' rules a test can see through the port, run against `FakeBookFiles` (under `root`) and
/// `AppPrivateBookFiles` (under `root/files`). Keys are real content keys (the real one refuses any
/// other). Not run (the fake does not model them, see its note): covers and pictures, the sweep of
/// stale import temps, a key that is not a content key, a folder given to `copyIncoming`, a
/// cancelled copy.
struct BookFilesContractTests {
    private func files(_ adapter: PortAdapter, _ root: URL) -> any BookFiles {
        switch adapter {
        case .inMemory: FakeBookFiles(root: root)
        case .real: AppPrivateBookFiles(filesDir: root.appendingPathComponent("files", isDirectory: true))
        }
    }

    private func source(_ root: URL, _ text: String) throws -> (URL, String) {
        let url = root.appendingPathComponent("picked-\(UUID().uuidString).epub")
        try Data(text.utf8).write(to: url)
        return (url, contentKey(Data(text.utf8)))
    }

    private func same(_ a: URL?, _ b: URL?) -> Bool {
        a?.resolvingSymlinksInPath().path == b?.resolvingSymlinksInPath().path
    }

    private func setModified(_ file: URL, hoursAgo: Double) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-hoursAgo * 3600)], ofItemAtPath: file.path)
    }

    @Test("a copied-in file is adopted as the book's owned copy; the temp goes, the source stays", arguments: PortAdapter.allCases)
    func copyAndAdopt(_ adapter: PortAdapter) async throws {
        try await withTempDir { root in
            let f = files(adapter, root)
            let (picked, key) = try source(root, "book one")
            let temp = try await f.copyIncoming(picked)
            #expect(try Data(contentsOf: temp) == Data("book one".utf8))
            #expect(await f.bookFile(for: key) == nil)

            let owned = try await f.adopt(temp, key: key, ext: "epub")
            #expect(try Data(contentsOf: owned) == Data("book one".utf8))
            #expect(owned.lastPathComponent == "\(key).epub")
            #expect(same(await f.bookFile(for: key), owned))
            #expect(!FileManager.default.fileExists(atPath: temp.path), "the temp is moved")
            #expect(FileManager.default.fileExists(atPath: picked.path), "the source stays")
        }
    }

    @Test("adopting a key that has an owned copy keeps that copy and deletes the temp", arguments: PortAdapter.allCases)
    func adoptKeepsExisting(_ adapter: PortAdapter) async throws {
        try await withTempDir { root in
            let f = files(adapter, root)
            let (picked, key) = try source(root, "first")
            let owned = try await f.adopt(try await f.copyIncoming(picked), key: key, ext: "epub")

            let other = root.appendingPathComponent("other.epub")
            try Data("second".utf8).write(to: other)
            let temp = try await f.copyIncoming(other)
            let again = try await f.adopt(temp, key: key, ext: "fb2")
            #expect(same(again, owned))
            #expect(try Data(contentsOf: again) == Data("first".utf8))
            #expect(!FileManager.default.fileExists(atPath: temp.path))
        }
    }

    @Test("newTemp is a fresh path each time; discard deletes a temp", arguments: PortAdapter.allCases)
    func tempsAndDiscard(_ adapter: PortAdapter) async throws {
        try await withTempDir { root in
            let f = files(adapter, root)
            let t1 = f.newTemp(), t2 = f.newTemp()
            #expect(t1 != t2)
            #expect(!FileManager.default.fileExists(atPath: t1.path))

            let (picked, _) = try source(root, "x")
            let temp = try await f.copyIncoming(picked)
            await f.discard(temp)
            #expect(!FileManager.default.fileExists(atPath: temp.path))
        }
    }

    @Test("deleteFor removes the book's owned copy and no other", arguments: PortAdapter.allCases)
    func deleteFor(_ adapter: PortAdapter) async throws {
        try await withTempDir { root in
            let f = files(adapter, root)
            let (a, keyA) = try source(root, "a")
            let (b, keyB) = try source(root, "b")
            _ = try await f.adopt(try await f.copyIncoming(a), key: keyA, ext: "epub")
            _ = try await f.adopt(try await f.copyIncoming(b), key: keyB, ext: "epub")

            await f.deleteFor(keyA)
            await f.deleteFor(contentKey(Data("never adopted".utf8)))
            #expect(await f.bookFile(for: keyA) == nil)
            #expect(await f.bookFile(for: keyB) != nil)
        }
    }

    @Test("the sweep deletes an owned copy of a book not in the library only when it is over an hour old", arguments: PortAdapter.allCases)
    func sweep(_ adapter: PortAdapter) async throws {
        try await withTempDir { root in
            let f = files(adapter, root)
            var keys: [String] = []
            for text in ["kept", "old orphan", "fresh orphan", "re-adopted"] {
                let (picked, key) = try source(root, text)
                let owned = try await f.adopt(try await f.copyIncoming(picked), key: key, ext: "epub")
                if text != "fresh orphan" { try setModified(owned, hoursAgo: 2) }
                keys.append(key)
            }
            // Adopting an old copy again dates it now: an import in flight is no orphan.
            let (again, _) = try source(root, "re-adopted")
            _ = try await f.adopt(try await f.copyIncoming(again), key: keys[3], ext: "epub")

            await f.sweepOrphans([keys[0]])

            #expect(await f.bookFile(for: keys[0]) != nil, "in the library")
            #expect(await f.bookFile(for: keys[1]) == nil, "an old orphan")
            #expect(await f.bookFile(for: keys[2]) != nil, "a fresh orphan")
            #expect(await f.bookFile(for: keys[3]) != nil, "re-dated by the adopt")
        }
    }
}
