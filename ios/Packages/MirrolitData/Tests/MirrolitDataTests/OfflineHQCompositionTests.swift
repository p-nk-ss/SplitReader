import Foundation
import MirrolitCore
import Synchronization
import Testing
@testable import MirrolitData

/// `OfflineHQ.make`, the one place the store, engine, prefixes and provider are wired together
/// (Plan 2B's `AppContainer` copies it): the engine verifies through the store, a damaged pack is
/// deleted only if it is still the install the provider saw, and the provider repairs it once.
/// Fake bridge and fetcher: runs on macOS too.
@Suite(.timeLimit(.minutes(1)))
struct OfflineHQCompositionTests {
    static let enRu = BergamotModelStoreTests.enRu

    static func make(_ root: URL, _ fetcher: FakePackFetcher, bridge: EchoBridge,
                     reporter: FakeCrashReporter = FakeCrashReporter()) -> OfflineHQ {
        OfflineHQ.make(rootDir: root.appendingPathComponent("bergamot", isDirectory: true),
                       manifest: BergamotModelStoreTests.manifest(), fetcher: fetcher,
                       prefixDirectory: root.appendingPathComponent("ssplit", isDirectory: true),
                       bridge: bridge, crashReporter: reporter)
    }

    static func writePrefixes(_ root: URL) throws {
        let dir = root.appendingPathComponent("ssplit", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("Mr\nMrs\n".utf8).write(to: dir.appendingPathComponent("nonbreaking_prefix.en"))
    }

    @Test("the provider downloads the pack and loads it from the store's folder with the source's prefixes")
    func wiring() async throws {
        try await withTempDir { root in
            try Self.writePrefixes(root)
            let fetcher = BergamotModelStoreTests.fetcher()
            let bridge = EchoBridge()
            let hq = Self.make(root, fetcher, bridge: bridge)

            #expect(try await hq.provider.translate("hello", .english, .russian) == "[en-ru]hello")
            #expect(hq.store.isInstalled(Self.enRu))
            #expect(fetcher.fetches(endingWith: "m.gz") == 1)
            try #require(bridge.configs.count == 1)
            #expect(bridge.configs[0].contains(hq.store.packDir(Self.enRu).appendingPathComponent("model.bin").path))
            #expect(bridge.configs[0].contains("ssplit-prefix-file: \"\(root.path)/ssplit/nonbreaking_prefix.en\""),
                    "\(bridge.configs[0])")
            #expect(hq.prefixes.forLanguage(.english).always == ["Mr", "Mrs"])
        }
    }

    /// An app restart over a pack damaged on disk: the hash check fails, the pack is deleted, the
    /// provider downloads it again and the same call translates.
    @Test("a pack found damaged is deleted, downloaded again, and the call translates")
    func damagedPack() async throws {
        try await withTempDir { root in
            let fetcher = BergamotModelStoreTests.fetcher()
            let first = Self.make(root, fetcher, bridge: EchoBridge())
            #expect(try await first.provider.translate("hello", .english, .russian) == "[en-ru]hello")
            let model = first.store.packDir(Self.enRu).appendingPathComponent("model.bin")
            try Data("damaged".utf8).write(to: model)

            let reporter = FakeCrashReporter()
            let restarted = Self.make(root, fetcher, bridge: EchoBridge(), reporter: reporter)
            #expect(try await restarted.provider.translate("hello", .english, .russian) == "[en-ru]hello")

            #expect(fetcher.fetches(endingWith: "m.gz") == 2)
            #expect(try Data(contentsOf: model) == BergamotModelStoreTests.modelBytes)
            #expect(restarted.store.isInstalled(Self.enRu))
            #expect(reporter.calls.map { ($0.error as? OfflinePackCorruptError)?.pair } == [Self.enRu])
        }
    }

    /// The engine condemns a key long after the provider read the pack's generation; the pack was
    /// meanwhile installed again (another caller's repair): that pack stays, even found damaged.
    @Test("a pack installed again after the provider read its generation is not deleted")
    func reinstalledPackKept() async throws {
        try await withTempDir { root in
            let fetcher = BergamotModelStoreTests.fetcher()
            let hq = Self.make(root, fetcher, bridge: EchoBridge(failTranslateOf: ["FAIL"]))
            #expect(try await hq.provider.translate("hello", .english, .russian) == "[en-ru]hello")

            await hq.store.delete(Self.enRu)
            for try await _ in hq.store.ensure(Self.enRu) {}
            #expect(fetcher.fetches(endingWith: "m.gz") == 2)
            await hq.engine.unloadAll()
            let dir = hq.store.packDir(Self.enRu)
            // Damaged on disk, so the engine's re-check after two fresh failures condemns it (ruling R6).
            try Data("damaged".utf8).write(to: dir.appendingPathComponent(BergamotModelStore.shortlist))
            await #expect(throws: OfflineEngineUnavailableError.self) {
                try await hq.engine.translate(packDir: dir, key: "en-ru", text: "FAIL")
            }
            await #expect(throws: OfflinePackCorruptError(pair: Self.enRu)) {
                try await hq.engine.translate(packDir: dir, key: "en-ru", text: "FAIL")
            }

            #expect(hq.store.isInstalled(Self.enRu), "the install the provider saw is gone; this one is fresh")
            #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("model.bin").path))
        }
    }
}
