import Foundation

public struct Book: Equatable, Sendable {
    public var title: String
    public var author: String
    public var chapters: [Chapter]
    public var filePath: String
    /// An absolute path under `ParserEnvironment.filesDir`, as on Android. An iOS data-container
    /// path is not stable across reinstall or restore: Plan 1B persists it relative to `filesDir`.
    public var coverPath: String?
    public var synopsis: String?

    public init(
        title: String,
        author: String,
        chapters: [Chapter],
        filePath: String,
        coverPath: String? = nil,
        synopsis: String? = nil
    ) {
        self.title = title
        self.author = author
        self.chapters = chapters
        self.filePath = filePath
        self.coverPath = coverPath
        self.synopsis = synopsis
    }
}

public struct Chapter: Equatable, Sendable {
    public var index: Int
    public var title: String
    public var paragraphs: [String]
    public var epigraphCount: Int
    public var images: [ChapterImage]

    public init(index: Int, title: String, paragraphs: [String], epigraphCount: Int = 0, images: [ChapterImage] = []) {
        self.index = index
        self.title = title
        self.paragraphs = paragraphs
        self.epigraphCount = epigraphCount
        self.images = images
    }
}

/// An illustration anchored into a chapter's flow. `anchorParagraph` is an index in
/// 0...paragraphs.count: the image renders immediately before `paragraphs[anchorParagraph]`
/// (`== count` means after the last paragraph). Images are a parallel list so paragraph indices
/// stay stable for translation / selection.
public struct ChapterImage: Equatable, Sendable {
    public var anchorParagraph: Int
    /// An absolute path under `ParserEnvironment.filesDir`, as on Android. An iOS data-container
    /// path is not stable across reinstall or restore: Plan 1B persists it relative to `filesDir`.
    public var path: String

    public init(anchorParagraph: Int, path: String) {
        self.anchorParagraph = anchorParagraph
        self.path = path
    }
}

/// The outcome of a parse. Android's `Idle` / `Loading` are UI states and are not ported here.
public enum ParseResult: Sendable {
    case success(Book)
    case error(String)
}
