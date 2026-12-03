import Foundation
import ZIPFoundation

/// Unwraps a `.fb2.zip` (the usual way FB2 books are shared) into `destination`: the archive's one
/// entry whose name ends with `.fb2`, ignoring case. iOS only -- Android does not open `.fb2.zip`.
///
/// Throws `IllegalArgumentException("This archive doesn't contain a single FB2 book.")` when there
/// is no such entry, more than one, or the file is not a zip at all; `BookTooLargeException` when
/// the entry holds more than `maxBytes` (the FB2 parser's whole-file budget, so a zip bomb never
/// fills the disk); `CancellationError` when the task is cancelled. Nothing is left at
/// `destination` after a failure.
public func unwrapFb2Zip(_ zip: URL, to destination: URL, maxBytes: Int64) throws {
    let notSingle = IllegalArgumentException(message: "This archive doesn't contain a single FB2 book.")
    let archive: Archive
    do {
        archive = try Archive(url: zip, accessMode: .read)
    } catch Archive.ArchiveError.missingEndOfCentralDirectoryRecord {
        throw notSingle
    }
    // `path` decodes a name without the UTF-8 flag as CP437, which accepts any bytes and keeps the
    // ASCII ".fb2": a Cyrillic name from a Windows archiver (CP866, CP1251) is not UTF-8.
    var found: Entry?
    for candidate in archive where candidate.type == .file && candidate.path.kotlinHasSuffixIgnoringCase(".fb2") {
        if found != nil { throw notSingle } // a second book: no need to look further
        found = candidate
    }
    guard let entry = found else { throw notSingle }
    let tooLarge = BookTooLargeException(message: "Book is too large to open safely.")
    // The declared size can lie (that is how some zip bombs work): the streamed count below is the
    // authoritative check, this one only spares the copy of an honest oversized entry.
    if Int64(clamping: entry.uncompressedSize) > maxBytes { throw tooLarge }

    guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
        throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: destination.path])
    }
    do {
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        var written: Int64 = 0
        let checksum = try archive.extract(entry, bufferSize: 64 * 1024, skipCRC32: false) { data in
            try Task.checkCancellation()
            written += Int64(data.count)
            if written > maxBytes { throw tooLarge }
            try handle.write(contentsOf: data)
        }
        if checksum != entry.checksum {
            throw ZipException(message: "invalid entry CRC (expected 0x\(String(entry.checksum, radix: 16)) but got 0x\(String(checksum, radix: 16)))")
        }
    } catch {
        try? FileManager.default.removeItem(at: destination)
        throw error
    }
}
