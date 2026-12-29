import Foundation

/// Pure result of parsing an FB2 event stream; `Fb2Parser` turns this into a Book.
struct Fb2Document: Sendable {
    let title: String
    let author: String
    let annotation: String
    let chapters: [Fb2ChapterData]
    let coverBinaryId: String?
    /// The cover binary's saved file path (independent of `binaries` below).
    let coverPath: String?
    /// Inline-image binary id -> saved image path (written during parsing). Keys are exact (Kotlin map).
    let binaries: ExactNameMap<String>
}

struct Fb2ChapterData: Sendable {
    let index: Int
    let title: String
    let paragraphs: [String]
    /// The epigraph paragraphs before the first other text.
    let epigraphCount: Int
    /// (final anchor into paragraphs, binary id) -- Kotlin's `List<Pair<Int, String>>`.
    let imageRefs: [Fb2ImageRef]
}

/// Kotlin's `Pair<Int, String>` of `Fb2ChapterData.imageRefs`. Equality is exact (scalar by scalar).
struct Fb2ImageRef: Equatable, Sendable {
    let anchor: Int
    let id: String

    init(anchor: Int, id: String) {
        self.anchor = anchor
        self.id = id
    }

    static func == (lhs: Fb2ImageRef, rhs: Fb2ImageRef) -> Bool {
        lhs.anchor == rhs.anchor && scalarsEqual(lhs.id, rhs.id)
    }
}
