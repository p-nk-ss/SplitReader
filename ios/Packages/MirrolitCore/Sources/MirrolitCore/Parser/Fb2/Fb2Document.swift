import Foundation

/// Pure result of parsing an FB2 event stream; `Fb2Parser` turns this into a Book.
public struct Fb2Document: Sendable {
    public let title: String
    public let author: String
    public let annotation: String
    public let chapters: [Fb2ChapterData]
    public let coverBinaryId: String?
    /// The cover binary's saved file path (independent of `binaries` below).
    public let coverPath: String?
    /// Inline-image binary id -> saved image path (written during parsing). Keys are exact (Kotlin map).
    public let binaries: ExactNameMap<String>
}

public struct Fb2ChapterData: Sendable {
    public let index: Int
    public let title: String
    /// Epigraph paragraphs first, then body.
    public let paragraphs: [String]
    public let epigraphCount: Int
    /// (final anchor into paragraphs, binary id) -- Kotlin's `List<Pair<Int, String>>`.
    public let imageRefs: [Fb2ImageRef]
}

/// Kotlin's `Pair<Int, String>` of `Fb2ChapterData.imageRefs`. Equality is exact (scalar by scalar).
public struct Fb2ImageRef: Equatable, Sendable {
    public let anchor: Int
    public let id: String

    public init(anchor: Int, id: String) {
        self.anchor = anchor
        self.id = id
    }

    public static func == (lhs: Fb2ImageRef, rhs: Fb2ImageRef) -> Bool {
        lhs.anchor == rhs.anchor && scalarsEqual(lhs.id, rhs.id)
    }
}
