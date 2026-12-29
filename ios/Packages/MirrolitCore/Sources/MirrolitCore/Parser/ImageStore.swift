import Foundation

/// The picture file names given out in ONE parse. A name depends only on the book's bytes and the order
/// its pictures are first met in, never on what is on disk: books are parsed again on every open, and an
/// owned book's pictures are found by these names.
final class PictureNames {
    /// File name -> the picture that has it: its full path in the archive, or its FB2 binary id.
    private var owners: [ExactKey: ExactKey] = [:]

    private static let MAX_BASE = 100

    /// `<sanitized baseName>.<ext>`, as long as no other `source` of this parse has that name (two
    /// folders with a `fig1.png`, names in a script `baseName` cannot keep, names equal in the first 100
    /// characters). Then a short hash of `source` goes in, and only this later picture's name changes.
    func name(for baseName: String, extension ext: String, source: String) -> String {
        let safe = Self.safeName(baseName)
        var name = "\(safe).\(ext)"
        var attempt = 0
        while !take(name, for: ExactKey(source)) {
            let hash = stableId(attempt == 0 ? source : "\(source)#\(attempt)")
            name = "\(safe.takeUTF16(Self.MAX_BASE - 1 - hash.utf16Length))_\(hash).\(ext)"
            attempt += 1
        }
        return name
    }

    /// Whether `name` is `source`'s: it was, or nobody had it.
    private func take(_ name: String, for source: ExactKey) -> Bool {
        if let owner = owners[ExactKey(name)] { return owner == source }
        owners[ExactKey(name)] = source
        return true
    }

    /// Kotlin `baseName.replace(Regex("[^A-Za-z0-9._-]"), "_").take(100).ifBlank { "img" }`. Java's
    /// regex matches code points, so one "_" per scalar (a surrogate pair is one "_"; checked in jshell).
    private static func safeName(_ baseName: String) -> String {
        var scalars = String.UnicodeScalarView()
        for s in baseName.unicodeScalars {
            let legal = ("A"..."Z").contains(s) || ("a"..."z").contains(s) || ("0"..."9").contains(s) ||
                s == "." || s == "_" || s == "-"
            scalars.append(legal ? s : "_")
        }
        let safe = String(scalars).takeUTF16(MAX_BASE)
        return safe.kotlinIsBlank ? "img" : safe
    }
}

/// Names the files extracted inline-illustration bytes go to in `filesDir/images`, so the reader
/// can display them by path (same scheme covers use). Format is sniffed from magic bytes; failures
/// are swallowed so a bad image can never break a parse.
///
/// Kotlin's `save` is not ported: no parser calls it (they stage through `StagedFiles`).
enum ImageStore {

    /// Sniffs an image extension from magic bytes (jpg/png/gif/webp); defaults to jpg.
    static func sniffExtension(_ bytes: Data) -> String {
        let b = Array(bytes.prefix(12))
        let n = bytes.count
        if n >= 3 && b[0] == 0xFF && b[1] == 0xD8 { return "jpg" }
        if n >= 4 && b[0] == 0x89 && b[1] == UInt8(ascii: "P") { return "png" }
        if n >= 3 && b[0] == UInt8(ascii: "G") && b[1] == UInt8(ascii: "I") { return "gif" }
        if n >= 12 && b[0] == UInt8(ascii: "R") && b[1] == UInt8(ascii: "I") &&
            b[8] == UInt8(ascii: "W") && b[9] == UInt8(ascii: "E") { return "webp" }
        return "jpg"
    }

    private static func imagesDir(_ filesDir: URL) -> URL {
        let dir = filesDir.appendingPathComponent("images", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) // Kotlin mkdirs()
        return dir
    }

    /// The file for a picture held in memory, `filesDir/images/<name>` (see `PictureNames.name`),
    /// without writing it; creates the directory. `source` identifies the picture within its book.
    static func targetFile(filesDir: URL, bytes: Data, baseName: String, names: PictureNames, source: String) -> URL {
        imagesDir(filesDir).appendingPathComponent(names.name(for: baseName, extension: sniffExtension(bytes), source: source))
    }

    /// A picture already on disk (an EPUB entry streamed out of the zip), copied -- never loaded whole --
    /// into a temp file staged in `staged` for `filesDir/images/<name>`. The name comes from `names`, where
    /// `sourceName` -- the entry's full path -- tells this picture from others of its `baseName`.
    /// With `move` the caller gives `source` up: it is renamed into the temp where the file system
    /// allows (no second copy of every picture on disk) and copied otherwise; `source` may be gone after.
    /// Returns that final path (filled only when `staged` commits; when the copy fails but an earlier
    /// parse's file of this same picture is still there, that file stays), or nil if `source` is empty or there
    /// is nothing to show; the owned file at the final path is never touched here.
    static func stage(filesDir: URL, source: URL, baseName: String, staged: StagedFiles, names: PictureNames, sourceName: String, move: Bool = false) -> String? {
        do {
            if length(source) == 0 { return nil }
            let file = imagesDir(filesDir).appendingPathComponent(
                names.name(for: baseName, extension: sniffExtension(try header(source)), source: sourceName)
            )
            // A rename is free; it fails across mounts -- the scratch folder and filesDir need not share one.
            let shown = staged.stage(file, isSame: { StagedFiles.sameContent(source, $0) }) { temp in
                if !move || rename(source.path, temp.path) != 0 {
                    try FileManager.default.copyItem(at: source, to: temp)
                }
            }
            return shown ? file.path : nil
        } catch {
            staged.noteLost(error)
            return nil
        }
    }

    /// Java `File.length()`: the size in bytes, 0 when the file is not there (a link is followed).
    private static func length(_ file: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: file.resolvingSymlinksInPath().path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// The first bytes of `file` — enough for `sniffExtension` and an SVG/XML check.
    static func header(_ file: URL) throws -> Data {
        guard let input = InputStream(url: file) else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: file.path]) }
        input.open()
        defer { input.close() }
        return try readUpTo(input, 12)
    }
}
