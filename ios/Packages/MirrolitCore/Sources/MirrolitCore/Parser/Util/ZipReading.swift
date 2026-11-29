import Foundation
import ZIPFoundation

/// Reads every non-directory zip entry whose name satisfies `accept` into a name -> bytes map,
/// accumulating the total decompressed size *across all entries* and throwing `BookTooLargeException`
/// the moment it exceeds `maxTotal`. This bounds a maliciously compressed (zip-bomb) EPUB, and also
/// many medium-sized entries that would otherwise add up to an OOM, before it exhausts memory.
///
/// Kotlin reads an `InputStream`; ZIPFoundation needs the archive as a file, so this takes its URL.
public func readZipEntries(
    _ file: URL,
    maxTotal: Int64,
    accept: (String) -> Bool
) throws -> [String: Data] {
    try readZipEntries(file, memoryBudget: maxTotal, totalBudget: maxTotal, spillDir: nil, spill: { _ in false },
                       accept: accept).inMemory
}

/// What `readZipEntries` read: entries held in memory, and entries streamed to files.
public struct ZipContents {
    public let inMemory: [String: Data]
    public let onDisk: [String: URL]
}

/// A malformed entry, where `java.util.zip.ZipInputStream` throws `ZipException` (a wrong size or
/// checksum) or `IllegalArgumentException` (a name that is not UTF-8). Messages follow Java's.
struct ZipException: Error, Equatable {
    let message: String
}

/// Like the in-memory `readZipEntries`, but entries matching `spill` (an EPUB's pictures) are
/// streamed to files in `spillDir` instead of being held: an illustrated book is mostly pictures
/// (Gutenberg's Count of Monte Cristo: 82.4 MiB of entries, none over 0.25 MiB), and holding them
/// all at once is what a heap-scaled budget would have to refuse. Two bounds, both running totals
/// checked as bytes stream in, before anything more is stored:
///  - `memoryBudget`: the entries held in memory (text), summed — a memory fraction, see
///    `effectiveMaxDecompressed`; it bounds each in-memory entry too;
///  - `totalBudget`: every accepted entry, held or spilled — the zip-bomb bound on disk use.
///
/// `beforeChunk` runs before every entry and every chunk read (8 KiB): the caller's cancellation
/// check. Whatever it throws ends the read; a big book is hundreds of MB of entries.
///
/// Kotlin reads the local headers in order (`ZipInputStream`); ZIPFoundation reads the central
/// directory in order and each entry's data from its local header. For a well-formed archive the
/// entries, names, data and order are the same. Kept as `ZipInputStream` has them: names decoded
/// as UTF-8 whatever the header flag says (a name that is not UTF-8 fails the read); a directory is
/// a name ending in "/"; a wrong checksum or a size other than the declared one fails the read; a
/// file with no end-of-central-directory record (not a zip at all) reads as no entries. Not
/// reproduced: an archive with local headers but no central directory reads as no entries here,
/// where `ZipInputStream` would read its entries.
public func readZipEntries(
    _ file: URL,
    memoryBudget: Int64,
    totalBudget: Int64,
    spillDir: URL?,
    spill: (String) -> Bool,
    beforeChunk: () throws -> Void = {},
    accept: (String) -> Bool
) throws -> ZipContents {
    var inMemory: [String: Data] = [:]
    var onDisk: [String: URL] = [:]
    var inMemoryTotal: Int64 = 0
    var total: Int64 = 0
    // A running count of entries spilled so far -- NOT onDisk.count, which is the number of
    // distinct *names* and can stall when a later entry repeats an earlier one's name (two
    // entries can legally share a name in a zip; the later one wins, as the in-memory map
    // already does). Naming files by onDisk.count would then reuse a path a still-live map
    // entry points to, and a third, differently-named entry would overwrite it on disk.
    var spilledCount = 0
    let chunkSize = 8 * 1024
    func tooLarge() -> BookTooLargeException { BookTooLargeException(message: "Book is too large to open safely.") }
    if let spillDir { try? FileManager.default.createDirectory(at: spillDir, withIntermediateDirectories: true) }
    let archive: Archive
    do {
        archive = try Archive(url: file, accessMode: .read)
    } catch Archive.ArchiveError.missingEndOfCentralDirectoryRecord {
        return ZipContents(inMemory: [:], onDisk: [:]) // ZipInputStream finds no entry in a non-zip
    }
    for entry in archive {
        try beforeChunk()
        let name = try entryName(entry)
        if !name.unicodeScalars.reversed().starts(with: ["/"]) && accept(name) {
            let toDisk = spillDir != nil && spill(name)
            // Cheap pre-check: an entry whose own declared size already busts the remaining
            // budget is rejected before allocating anything for it. The size field can still
            // under-report (that's how some zip bombs work), so this is an optimization, not
            // the authoritative check — the streamed running totals below are.
            let declaredSize = Int64(clamping: entry.uncompressedSize)
            if total + declaredSize > totalBudget { throw tooLarge() }
            if !toDisk && inMemoryTotal + declaredSize > memoryBudget { throw tooLarge() }
            var entryBytes: Int64 = 0
            func copy(_ out: (Data) throws -> Void) throws {
                let checksum = try archive.extract(entry, bufferSize: chunkSize, skipCRC32: false) { data in
                    try beforeChunk()
                    let r = Int64(data.count)
                    entryBytes += r
                    total += r
                    if total > totalBudget { throw tooLarge() }
                    if !toDisk {
                        inMemoryTotal += r
                        if inMemoryTotal > memoryBudget { throw tooLarge() }
                    }
                    try out(data)
                }
                // What ZipInputStream checks at the end of every entry.
                if entryBytes != Int64(clamping: entry.uncompressedSize) {
                    throw ZipException(message: "invalid entry size (expected \(entry.uncompressedSize) but got \(entryBytes) bytes)")
                }
                if checksum != entry.checksum {
                    throw ZipException(message: "invalid entry CRC (expected 0x\(String(entry.checksum, radix: 16)) but got 0x\(String(checksum, radix: 16)))")
                }
            }
            if let spillDir, toDisk {
                // Named by a running counter, never by the entry name (a zip name may hold
                // "../") nor by onDisk.count (see spilledCount above).
                let target = spillDir.appendingPathComponent("e\(spilledCount)")
                spilledCount += 1
                guard FileManager.default.createFile(atPath: target.path, contents: nil) else {
                    throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target.path])
                }
                let handle = try FileHandle(forWritingTo: target)
                defer { try? handle.close() }
                try copy { try handle.write(contentsOf: $0) }
                onDisk[name] = target
            } else {
                var out = Data()
                try copy { out.append($0) }
                inMemory[name] = out
            }
        }
    }
    return ZipContents(inMemory: inMemory, onDisk: onDisk)
}

/// `ZipInputStream`'s name: the header's bytes as UTF-8, whatever its UTF-8 flag says. ZIPFoundation
/// gives "" for bytes that are not UTF-8; Latin-1 decodes any bytes, so a non-empty Latin-1 name
/// beside an empty UTF-8 one is a name Java refuses ("malformed input").
private func entryName(_ entry: Entry) throws -> String {
    let name = entry.path(using: .utf8)
    if name.isEmpty && !entry.path(using: .isoLatin1).isEmpty {
        throw ZipException(message: "malformed input")
    }
    return name
}
