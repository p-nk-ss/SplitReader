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

    @Test("two fetches of one file at once compress it once and serve the same bytes")
    func compressesOnce() async throws {
        try await withTempRoot { root in
            let (folder, _) = try TestPacks.write(in: root)
            let compressions = EventLog()
            let fetcher = DebugPackFetcher(folder: folder, compress: { data in
                compressions.add("compress")
                usleep(100_000)   // a second fetch arrives while the first compresses
                return try DebugPackFetcher.gzip(data)
            })
            let model = url("model.ende.intgemm.alphas.bin.gz")
            async let first = fetch(fetcher, model)
            async let second = fetch(fetcher, model)
            let (a, b) = try await (first, second)
            #expect(a.body == b.body)
            #expect(compressions.all.count == 1)
            #expect(try gunzip(a.body, in: root) == TestPacks.model)
        }
    }

    @Test("a missing or relative -debugPacks folder, or none given, is a problem logged at launch")
    func packsProblems() async throws {
        try await withTempRoot { root in
            let launch = { (arguments: [String]) in DebugLaunch(arguments: ["/path/Mirrolit"] + arguments) }
            #expect(launch([]).packsProblem == nil)
            #expect(launch(["-debugPacks", root.path]).packsProblem == nil)
            #expect(launch(["-debugPacks", root.path]).packs?.path == root.path)

            let none = launch(["-debugPacks"])
            #expect(none.packs == nil)
            #expect(none.packsProblem == "-debugPacks needs a folder; packs come from the network")
            let relative = launch(["-debugPacks", "tools/packs"])
            #expect(relative.packs == nil)
            #expect(relative.packsProblem == "-debugPacks needs an absolute folder, not \"tools/packs\"; packs come from the network")
            let absent = root.appendingPathComponent("absent").path
            let missing = launch(["-debugPacks", absent])
            #expect(missing.packs?.path == absent)
            #expect(missing.packsProblem == "-debugPacks folder \(absent) does not exist; every pack download fails")
        }
    }

    @Test("a pair without a local folder, or a name it cannot map, fails as the network does")
    func missing() async throws {
        try await withTempRoot { root in
            let (folder, _) = try TestPacks.write(in: root)
            let fetcher = DebugPackFetcher(folder: folder)
            await #expect(throws: URLError.self) { _ = try await fetch(fetcher, url("model.enit.bin.gz", pair: "en-it")) }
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

    @Test("-debugPackDelay takes seconds for the local fetcher; absent, empty, not a number or negative is no delay")
    func packDelayArgument() throws {
        let launch = { (arguments: [String]) in
            DebugLaunch(arguments: ["/path/Mirrolit", "-debugPacks", "/host/packs"] + arguments)
        }
        #expect(launch(["-debugPackDelay", "4"]).packDelay == .seconds(4))
        let fetcher = try #require(launch(["-debugPackDelay", "4"]).packFetcher() as? DebugPackFetcher)
        #expect(fetcher.delay == .seconds(4))
        #expect(launch(["-debugPackDelay", "2.5"]).packDelay == .milliseconds(2500))
        #expect(launch(["-debugPackDelay", "0"]).packDelay == .zero)

        let none = launch([])
        #expect(none.packDelay == nil)
        #expect((none.packFetcher() as? DebugPackFetcher)?.delay == .zero)
        for bad in [["-debugPackDelay"], ["-debugPackDelay", ""], ["-debugPackDelay", "soon"], ["-debugPackDelay", "-1"],
                    ["-debugPackDelay", "inf"]] {
            #expect(launch(bad).packDelay == nil, "\(bad)")
        }
    }

    @Test("the delay is waited before a pack's model file only; without one nothing waits")
    func packDelayWaits() async throws {
        try await withTempRoot { root in
            let (folder, _) = try TestPacks.write(in: root)
            let waits = Mutex<[Duration]>([])
            let record: @Sendable (Duration) async throws -> Void = { duration in waits.withLock { $0.append(duration) } }
            let delayed = DebugPackFetcher(folder: folder, delay: .seconds(4), sleep: record)
            _ = try await fetch(delayed, url("model.ende.intgemm.alphas.bin.gz"))
            #expect(waits.withLock { $0 } == [.seconds(4)])
            _ = try await fetch(delayed, url("vocab.ende.spm.gz"))
            _ = try await fetch(delayed, url("lex.50.50.ende.s2t.bin.gz"))
            #expect(waits.withLock { $0 } == [.seconds(4)], "only the model file waits")

            let immediate = DebugPackFetcher(folder: folder, sleep: record)
            _ = try await fetch(immediate, url("model.ende.intgemm.alphas.bin.gz"))
            #expect(waits.withLock { $0 } == [.seconds(4)], "no delay, no wait")
        }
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
