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
) throws -> ExactNameMap<Data> {
    try readZipEntries(file, memoryBudget: maxTotal, totalBudget: maxTotal, spillDir: nil, spill: { _ in false },
                       accept: accept).inMemory
}

/// What `readZipEntries` read: entries held in memory, and entries streamed to files.
///
/// Kotlin's maps are `LinkedHashMap`s, and the parsers take "the first match in zip order"
/// (EPUB: the case-insensitive `container.xml` / OPF fallbacks, `resolveImage`). A Swift
/// `Dictionary` iterates in an order that changes per launch, so the order is carried separately:
/// `inMemoryOrder` / `onDiskOrder` list each name once, at the position of its FIRST occurrence in
/// the zip, while the maps hold the value of its LAST -- exactly what a `LinkedHashMap`
/// does when a key is put again. **A caller that needs "the first match" must walk the ordered
/// names and never iterate the maps**; the maps are for lookup by name only.
///
/// Keys are exact, as Kotlin's (`ExactNameMap`): two names that differ only by Unicode
/// normalization (NFC / NFD "café") are two entries, each with its own value and position.
public struct ZipContents {
    public let inMemory: ExactNameMap<Data>
    public let onDisk: ExactNameMap<URL>
    /// The keys of `inMemory`, in `LinkedHashMap` order (first occurrence in the zip).
    public let inMemoryOrder: [String]
    /// The keys of `onDisk`, in `LinkedHashMap` order (first occurrence in the zip).
    public let onDiskOrder: [String]
}

/// A malformed zip, where `java.util.zip.ZipInputStream` throws `ZipException` (a wrong size or
/// checksum, an entry it cannot read). A name that is not UTF-8 -- Java's
/// `IllegalArgumentException("malformed input")` from the name decoder -- is thrown as this type too,
/// with Java's message; only the message reaches the user. Messages follow Java's.
struct ZipException: Error, LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

/// `a + b > limit`, without the trapping `+`: a hostile zip64 size can be near `Int64.max`, and a
/// sum that overflows is over any budget.
private func exceeds(_ a: Int64, plus b: Int64, _ limit: Int64) -> Bool {
    let (sum, overflow) = a.addingReportingOverflow(b)
    return overflow || sum > limit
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
///
/// ZIPFoundation's entry sequence simply ends at an entry it cannot read (an encrypted one, a
/// central-directory record or local header out of range). `ZipInputStream` throws there
/// (`ZipException`), so the reader sees a failure instead of a book with chapters or pictures
/// silently missing: the entries read are counted against the number the end-of-central-directory
/// record declares, and a shortfall throws `ZipException`.
public func readZipEntries(
    _ file: URL,
    memoryBudget: Int64,
    totalBudget: Int64,
    spillDir: URL?,
    spill: (String) -> Bool,
    beforeChunk: () throws -> Void = {},
    accept: (String) -> Bool
) throws -> ZipContents {
    var inMemory = ExactNameMap<Data>()
    var onDisk = ExactNameMap<URL>()
    var inMemoryOrder: [String] = []
    var onDiskOrder: [String] = []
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
        return ZipContents(inMemory: [:], onDisk: [:], inMemoryOrder: [], onDiskOrder: []) // ZipInputStream finds no entry in a non-zip
    }
    let declaredEntries = try declaredEntryCount(file)
    var entriesRead: UInt64 = 0
    for entry in archive {
        entriesRead += 1
        try beforeChunk()
        let name = try entryName(entry)
        if !name.unicodeScalars.reversed().starts(with: ["/"]) && accept(name) {
            let toDisk = spillDir != nil && spill(name)
            // Cheap pre-check: an entry whose own declared size already busts the remaining
            // budget is rejected before allocating anything for it. The size field can still
            // under-report (that's how some zip bombs work), so this is an optimization, not
            // the authoritative check — the streamed running totals below are.
            let declaredSize = Int64(clamping: entry.uncompressedSize)
            if exceeds(total, plus: declaredSize, totalBudget) { throw tooLarge() }
            if !toDisk && exceeds(inMemoryTotal, plus: declaredSize, memoryBudget) { throw tooLarge() }
            var entryBytes: Int64 = 0
            func copy(_ out: (Data) throws -> Void) throws {
                let checksum = try archive.extract(entry, bufferSize: chunkSize, skipCRC32: false) { data in
                    try beforeChunk()
                    let r = Int64(data.count)
                    // Checked before adding, so no sum can overflow: each total stays within its budget.
                    if exceeds(total, plus: r, totalBudget) { throw tooLarge() }
                    total += r
                    entryBytes += r // <= total
                    if !toDisk {
                        if exceeds(inMemoryTotal, plus: r, memoryBudget) { throw tooLarge() }
                        inMemoryTotal += r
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
                errno = 0 // so a stale errno from an earlier call is never reported as this failure's
                guard FileManager.default.createFile(atPath: target.path, contents: nil) else {
                    // `createFile` returns only false: keep the `open(2)` errno (ENOSPC is what the use
                    // case shows as "Not enough free space") as the underlying error.
                    let err = errno
                    var info: [String: Any] = [NSFilePathErrorKey: target.path]
                    if err != 0 { info[NSUnderlyingErrorKey] = POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO) }
                    throw CocoaError(.fileWriteUnknown, userInfo: info)
                }
                let handle = try FileHandle(forWritingTo: target)
                defer { try? handle.close() }
                try copy { try handle.write(contentsOf: $0) }
                if onDisk.updateValue(target, forKey: name) == nil { onDiskOrder.append(name) }
            } else {
                var out = Data()
                try copy { out.append($0) }
                if inMemory.updateValue(out, forKey: name) == nil { inMemoryOrder.append(name) }
            }
        }
    }
    if entriesRead != declaredEntries {
        throw ZipException(message: "invalid zip: \(entriesRead) of \(declaredEntries) entries could be read")
    }
    return ZipContents(inMemory: inMemory, onDisk: onDisk, inMemoryOrder: inMemoryOrder, onDiskOrder: onDiskOrder)
}

/// The number of entries the archive's end-of-central-directory record declares -- the record
/// ZIPFoundation itself uses (its count is not public): the last EOCD signature starting at or
/// before `length - 22`, and the zip64 record when a zip64 locator sits right before it and a zip64
/// record right before that (ZIPFoundation's `scanForEndOfCentralDirectoryRecord` /
/// `scanForZIP64EndOfCentralDirectory`, 0.9.21).
private func declaredEntryCount(_ file: URL) throws -> UInt64 {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    let length = try handle.seekToEnd()
    func read(_ offset: UInt64, _ count: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        return try handle.read(upToCount: count) ?? Data()
    }
    func u32(_ d: Data, _ at: Int) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(d[d.startIndex + at + $1]) << (8 * UInt32($1)) }
    }
    func u64(_ d: Data, _ at: Int) -> UInt64 {
        (0..<8).reduce(0) { $0 | UInt64(d[d.startIndex + at + $1]) << (8 * UInt64($1)) }
    }
    let notFound = ZipException(message: "invalid zip: no end of central directory record")
    guard length >= 22 else { throw notFound }
    // Backwards, in overlapping chunks, for the last signature that starts at or before length - 22.
    let signature = Data([0x50, 0x4B, 0x05, 0x06])
    var end = length - 22 + 4 // exclusive end of the bytes a signature at length - 22 occupies
    var eocd: UInt64?
    while eocd == nil {
        let start = end > 64 * 1024 ? end - 64 * 1024 : 0
        let chunk = try read(start, Int(end - start))
        guard chunk.count == Int(end - start) else { throw notFound }
        if let range = chunk.range(of: signature, options: .backwards) {
            eocd = start + UInt64(range.lowerBound - chunk.startIndex)
        } else if start == 0 {
            throw notFound
        } else {
            end = start + 3
        }
    }
    let p = eocd!
    let record = try read(p, 22)
    guard record.count == 22 else { throw notFound }
    let count = UInt64(record[record.startIndex + 10]) | UInt64(record[record.startIndex + 11]) << 8
    // zip64: locator (20 bytes) right before the EOCD, its record (56 bytes) right before that.
    if p > 20, p - 20 > 56 {
        let locator = try read(p - 20, 20)
        let zip64 = try read(p - 20 - 56, 56)
        if locator.count == 20, zip64.count == 56, u32(locator, 0) == 0x0706_4b50, u32(zip64, 0) == 0x0606_4b50 {
            return u64(zip64, 32)
        }
    }
    return count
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
