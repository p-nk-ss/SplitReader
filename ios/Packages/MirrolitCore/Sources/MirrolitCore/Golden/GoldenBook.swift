import Foundation

/// One book as the Android parsers produce it (`golden/<file>.json`).
/// A book Android cannot parse is exactly `{file, fails: true}`.
public struct GoldenBook: Codable, Equatable, Sendable {
    public var file: String
    public var fails: Bool
    public var title: String?
    public var author: String?
    public var synopsis: String?
    public var hasCover: Bool?
    /// SHA-256 (lowercase hex) of the cover file's bytes when `hasCover` is true, else nil.
    public var coverSha256: String?
    public var chapters: [GoldenChapter]?
}

public struct GoldenChapter: Codable, Equatable, Sendable {
    public var index: Int
    public var title: String
    public var epigraphCount: Int
    public var paragraphs: [String]
    public var images: [GoldenImage]
}

public struct GoldenImage: Codable, Equatable, Sendable {
    public var anchorParagraph: Int
    public var sha256: String
}

public struct GoldenLoadError: Error, CustomStringConvertible, Sendable {
    public var file: String
    public var reason: String
    public var description: String { "golden \(file): \(reason)" }
}

public enum GoldenFiles {
    /// Reads every `*.json` in `directory` (not recursive), sorted by `file`.
    /// A file that does not decode makes the whole call throw, naming that file.
    public static func load(from directory: URL) throws -> [GoldenBook] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasSuffix(".json") }
        let decoder = JSONDecoder()
        var books: [GoldenBook] = []
        for name in names {
            do {
                let data = try Data(contentsOf: directory.appendingPathComponent(name))
                books.append(try decoder.decode(GoldenBook.self, from: data))
            } catch {
                throw GoldenLoadError(file: name, reason: "\(error)")
            }
        }
        return books.sorted { $0.file < $1.file }
    }
}
