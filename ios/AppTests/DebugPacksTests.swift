#if DEBUG
import Foundation
import MirrolitCore
import MirrolitData
import Synchronization
import Testing
@testable import Mirrolit

/// `-debugPacks`: manifest URLs mapped to a local pack folder, served gzip-compressed with `Range`.
@Suite(.timeLimit(.minutes(1)))
struct DebugPacksTests {
    private let base = "https://packs.test/bucket/models/en-de/run_x/exported/"

    private func url(_ name: String, pair: String = "en-de") -> URL {
        URL(string: "https://packs.test/bucket/models/\(pair)/run_x/exported/\(name)")!
    }

    /// The bytes `fetch` delivers from `offset`, and what `onStart` was told.
    private func fetch(_ fetcher: DebugPackFetcher, _ url: URL, offset: Int64 = 0) async throws -> (body: Data, expected: Int64?) {
        let body = Mutex(Data())
        let expected = Mutex<Int64?>(nil)
        let count = try await fetcher.fetch(url, offset: offset, onStart: { value in expected.withLock { $0 = value } },
                                            onChunk: { chunk in body.withLock { $0.append(chunk) } })
        let data = body.withLock { $0 }
        #expect(count == Int64(data.count))
        return (data, expected.withLock { $0 })
    }

    /// `gzip` inflated by the store's own `Gunzip`.
    private func gunzip(_ gzip: Data, in root: URL) throws -> Data {
        let source = root.appendingPathComponent("body.gz")
        let target = root.appendingPathComponent("body")
        try gzip.write(to: source)
        try Gunzip.inflate(from: source, to: target, isCancelled: { false })
        return try Data(contentsOf: target)
    }

    @Test("each manifest file name maps to its file in <folder>/<src><tgt>/")
    func mapping() {
        let fetcher = DebugPackFetcher(folder: URL(fileURLWithPath: "/packs", isDirectory: true))
        #expect(fetcher.localFile(for: url("model.ende.intgemm.alphas.bin.gz"))?.path == "/packs/ende/model.bin")
        #expect(fetcher.localFile(for: url("vocab.ende.spm.gz"))?.path == "/packs/ende/vocab.spm")
        #expect(fetcher.localFile(for: url("srcvocab.enzh.spm.gz", pair: "en-zh"))?.path == "/packs/enzh/vocab.spm")
        #expect(fetcher.localFile(for: url("trgvocab.enzh.spm.gz", pair: "en-zh"))?.path == "/packs/enzh/vocab.trg.spm")
        #expect(fetcher.localFile(for: url("lex.50.50.ende.s2t.bin.gz"))?.path == "/packs/ende/lex.s2t.bin")
        #expect(fetcher.localFile(for: url("readme.txt")) == nil)
        #expect(fetcher.localFile(for: URL(string: "https://packs.test/model.ende.bin.gz")!) == nil)
    }

    @Test("a file is served gzip-compressed, whole or from an offset; past the end is a 416")
    func servesWithRange() async throws {
        try await withTempRoot { root in
            let (folder, _) = try TestPacks.write(in: root)
            let fetcher = DebugPackFetcher(folder: folder)
            let model = url("model.ende.intgemm.alphas.bin.gz")

            let whole = try await fetch(fetcher, model)
            #expect(try gunzip(whole.body, in: root) == TestPacks.model)
            #expect(whole.expected == Int64(whole.body.count))

            let rest = try await fetch(fetcher, model, offset: 10)
            #expect(rest.body == whole.body.dropFirst(10))
            #expect(rest.expected == Int64(whole.body.count - 10))

            await #expect(throws: PackHTTPError(status: 416, url: model)) {
                _ = try await fetch(fetcher, model, offset: Int64(whole.body.count))
            }
        }
    }

    @Test("a pair without a local folder, or a name it cannot map, fails as the network does")
    func missing() async throws {
        try await withTempRoot { root in
            let (folder, _) = try TestPacks.write(in: root)
            let fetcher = DebugPackFetcher(folder: folder)
            await #expect(throws: URLError.self) { _ = try await fetch(fetcher, url("model.enfr.bin.gz", pair: "en-fr")) }
            await #expect(throws: URLError.self) { _ = try await fetch(fetcher, url("readme.txt")) }
        }
    }

    @Test("-debugPacks names the folder; -debugTarget a known language; neither is set without a value")
    func launchArguments() {
        let launch = DebugLaunch(arguments: ["/path/Mirrolit", "-debugPacks", "/host/packs", "-debugTarget", "fr"])
        #expect(launch.packs == URL(fileURLWithPath: "/host/packs", isDirectory: true))
        #expect(launch.packFetcher() is DebugPackFetcher)
        #expect(launch.target == .french)

        let none = DebugLaunch(arguments: ["/path/Mirrolit"])
        #expect(none.packs == nil && none.packFetcher() == nil && none.target == nil)
        #expect(DebugLaunch(arguments: ["/path/Mirrolit", "-debugTarget", "xx"]).target == nil)
        #expect(DebugLaunch(arguments: ["/path/Mirrolit", "-debugTarget"]).target == nil)
        #expect(DebugLaunch(arguments: ["/path/Mirrolit", "-debugPacks", ""]).packs == nil)
    }

    @Test("-debugTarget is stored as the target language; an unknown code changes nothing")
    func appliesTarget() {
        let preferences = ReadingProgressManager(store: InMemoryKeyValueStore())
        let before = preferences.getTargetLanguage()
        DebugLaunch(arguments: ["/path/Mirrolit", "-debugTarget", "xx"]).applyTarget(to: preferences)
        #expect(preferences.getTargetLanguage() == before)
        let other: Language = before == .french ? .italian : .french
        DebugLaunch(arguments: ["/path/Mirrolit", "-debugTarget", other.code]).applyTarget(to: preferences)
        #expect(preferences.getTargetLanguage() == other)
    }
}
#endif
