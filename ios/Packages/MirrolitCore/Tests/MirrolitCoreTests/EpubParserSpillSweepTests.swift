import Foundation
import Testing
@testable import MirrolitCore

/// A parse that died mid-import (process death) never reaches its own cleanup and leaves
/// `cacheDir/epub-<uuid>` behind forever. The next EPUB parse must sweep stale ones away, but never
/// touch one young enough that a concurrent parse could still be using it.
@Suite struct EpubParserSpillSweepTests {

    private func minimalEpub(_ dir: URL) throws -> URL {
        let f = EpubFixtures.bookFile(in: dir)
        try writeZip(f, [
            EpubFixtures.container,
            ZipEntrySpec("OEBPS/c0.xhtml", #"<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body><h1>One</h1><p>Start.</p></body></html>"#),
            EpubFixtures.opf(manifest: #"<item id="c0" href="c0.xhtml" media-type="application/xhtml+xml"/>"#, spine: #"<itemref idref="c0"/>"#),
        ])
        return f
    }

    @Test("a stale epub- folder from a previous parse that never cleaned up is swept, a fresh one is kept")
    func staleSweptFreshKept() async throws {
        try await withTempDir { dir in
            let now = Date(timeIntervalSince1970: 10_000_000)
            let hour: TimeInterval = 60 * 60
            let env = try EpubFixtures.environment(dir, now: { now })
            let fm = FileManager.default

            let stale = env.cacheDir.appendingPathComponent("epub-abandoned", isDirectory: true)
            try fm.createDirectory(at: stale, withIntermediateDirectories: true)
            try Data("leftover".utf8).write(to: stale.appendingPathComponent("e0"))
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-hour - 0.001)], ofItemAtPath: stale.path)

            let fresh = env.cacheDir.appendingPathComponent("epub-concurrent", isDirectory: true)
            try fm.createDirectory(at: fresh, withIntermediateDirectories: true)
            try Data("still being written".utf8).write(to: fresh.appendingPathComponent("e0"))
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-hour + 0.001)], ofItemAtPath: fresh.path)

            _ = try await EpubParser().parse(EpubFixtures.source(try minimalEpub(dir)), in: env)

            #expect(!fm.fileExists(atPath: stale.path), "stale epub- folder should have been swept")
            #expect(fm.fileExists(atPath: fresh.path), "fresh epub- folder must survive (a concurrent parse could still own it)")
        }
    }
}
