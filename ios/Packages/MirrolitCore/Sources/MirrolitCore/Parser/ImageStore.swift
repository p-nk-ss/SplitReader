import Foundation

/// Names the files extracted inline-illustration bytes go to in `filesDir/images`, so the reader
/// can display them by path (same scheme covers use). Format is sniffed from magic bytes; failures
/// are swallowed so a bad image can never break a parse.
///
/// Kotlin's `save` is not ported: no parser calls it (they stage through `StagedFiles`).
public enum ImageStore {

    /// Sniffs an image extension from magic bytes (jpg/png/gif/webp); defaults to jpg.
    public static func sniffExtension(_ bytes: Data) -> String {
        let b = Array(bytes.prefix(12))
        let n = bytes.count
        if n >= 3 && b[0] == 0xFF && b[1] == 0xD8 { return "jpg" }
        if n >= 4 && b[0] == 0x89 && b[1] == UInt8(ascii: "P") { return "png" }
        if n >= 3 && b[0] == UInt8(ascii: "G") && b[1] == UInt8(ascii: "I") { return "gif" }
        if n >= 12 && b[0] == UInt8(ascii: "R") && b[1] == UInt8(ascii: "I") &&
            b[8] == UInt8(ascii: "W") && b[9] == UInt8(ascii: "E") { return "webp" }
        return "jpg"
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
        let safe = String(scalars).takeUTF16(100)
        return safe.kotlinTrim().isEmpty ? "img" : safe
    }

    private static func imagesDir(_ filesDir: URL) -> URL {
        let dir = filesDir.appendingPathComponent("images", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) // Kotlin mkdirs()
        return dir
    }

    /// The file `filesDir/images/<sanitized baseName>.<sniffed ext>` for `bytes`, without writing it;
    /// creates the directory. For callers that stage the bytes elsewhere first.
    public static func targetFile(filesDir: URL, bytes: Data, baseName: String) -> URL {
        imagesDir(filesDir).appendingPathComponent("\(safeName(baseName)).\(sniffExtension(bytes))")
    }

    /// A picture already on disk (an EPUB entry streamed out of the zip), copied -- never loaded whole --
    /// into a temp file staged in `staged` for `filesDir/images/<sanitized baseName>.<sniffed ext>`.
    /// With `move` the caller gives `source` up: it is renamed into the temp where the file system
    /// allows (no second copy of every picture on disk) and copied otherwise; `source` may be gone after.
    /// Returns that final path (filled only when `staged` commits; when the copy fails but an earlier
    /// parse's file is still there, that file stays the picture), or nil if `source` is empty or there
    /// is nothing to show; the owned file at the final path is never touched here.
    public static func stage(filesDir: URL, source: URL, baseName: String, staged: StagedFiles, move: Bool = false) -> String? {
        do {
            if length(source) == 0 { return nil }
            let file = imagesDir(filesDir).appendingPathComponent("\(safeName(baseName)).\(sniffExtension(try header(source)))")
            // A rename is free; it fails across mounts -- the scratch folder and filesDir need not share one.
            let shown = staged.stage(file) { temp in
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
    public static func header(_ file: URL) throws -> Data {
        guard let input = InputStream(url: file) else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: file.path]) }
        input.open()
        defer { input.close() }
        return try readUpTo(input, 12)
    }
}
