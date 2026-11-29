import Foundation
import Testing
@testable import MirrolitCore

/// `sweepStaleSpillDirs` clears `cacheDir/epub-*` scratch folders a parse that died mid-import never
/// got to delete. A fake clock keeps the one-hour boundary exact.
@Suite struct SpillDirsTests {
    private let hour: TimeInterval = 60 * 60
    private let now = Date(timeIntervalSince1970: 10_000)
    private let fm = FileManager.default

    private func dirAged(_ name: String, age: TimeInterval, in root: URL) throws -> URL {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: dir.appendingPathComponent("e0"))
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: dir.path)
        return dir
    }

    private func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    @Test("staleDirOlderThanMaxAge_isDeleted") func staleDirOlderThanMaxAgeIsDeleted() throws {
        let tmp = try makeTempDir()
        let stale = try dirAged("epub-abandoned", age: hour + 0.001, in: tmp.url)
        sweepStaleSpillDirs(cacheDir: tmp.url, prefix: "epub-", maxAge: hour, keep: nil, now: now)
        #expect(!exists(stale))
    }

    @Test("freshDirUnderMaxAge_isKept") func freshDirUnderMaxAgeIsKept() throws {
        let tmp = try makeTempDir()
        let fresh = try dirAged("epub-running", age: hour - 0.001, in: tmp.url)
        sweepStaleSpillDirs(cacheDir: tmp.url, prefix: "epub-", maxAge: hour, keep: nil, now: now)
        #expect(exists(fresh))
    }

    @Test("currentParsesOwnDirIsNeverSwept_evenIfItLooksOld") func currentParsesOwnDirIsNeverSwept() throws {
        let tmp = try makeTempDir()
        let current = try dirAged("epub-current", age: hour + 0.001, in: tmp.url)
        sweepStaleSpillDirs(cacheDir: tmp.url, prefix: "epub-", maxAge: hour, keep: current, now: now)
        #expect(exists(current))
    }

    @Test("nonMatchingPrefixIsNeverSwept") func nonMatchingPrefixIsNeverSwept() throws {
        let tmp = try makeTempDir()
        let other = try dirAged("fb2-abandoned", age: hour + 0.001, in: tmp.url)
        sweepStaleSpillDirs(cacheDir: tmp.url, prefix: "epub-", maxAge: hour, keep: nil, now: now)
        #expect(exists(other))
    }

    @Test("aPlainFileSharingThePrefixIsNeverSwept") func aPlainFileSharingThePrefixIsNeverSwept() throws {
        let tmp = try makeTempDir()
        let file = tmp.url.appendingPathComponent("epub-not-a-dir")
        try Data("x".utf8).write(to: file)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-hour - 0.001)], ofItemAtPath: file.path)
        sweepStaleSpillDirs(cacheDir: tmp.url, prefix: "epub-", maxAge: hour, keep: nil, now: now)
        #expect(exists(file))
    }

    @Test("aSymlinkSharingThePrefixIsNeverFollowedOrDeleted") func aSymlinkSharingThePrefixIsNeverFollowedOrDeleted() throws {
        // isDirectory follows a symlink, so a stale-looking "epub-*" symlink into an unrelated
        // directory would pass the directory + prefix check and the recursive delete would walk into
        // whatever it points at.
        let tmp = try makeTempDir()
        let target = tmp.url.appendingPathComponent("real-target", isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let important = target.appendingPathComponent("important")
        try Data("do not delete".utf8).write(to: important)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-hour - 0.001)], ofItemAtPath: target.path)
        let link = tmp.url.appendingPathComponent("epub-link")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)

        sweepStaleSpillDirs(cacheDir: tmp.url, prefix: "epub-", maxAge: hour, keep: nil, now: now)

        #expect((try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil, "the symlink itself must survive")
        #expect(exists(important), "the real target's contents must survive")
    }
}
