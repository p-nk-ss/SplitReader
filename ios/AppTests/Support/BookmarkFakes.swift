import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
@testable import Mirrolit

/// A bookmark at (chapter, paragraph) of `uri` (by default `ReaderHarness.uri`).
func bookmark(_ id: Int64, _ chapter: Int, _ paragraph: Int, uri: String = "test-book") -> Bookmark {
    Bookmark(id: id, bookUri: uri, chapterIndex: chapter, paragraphIndex: paragraph, label: nil, createdAt: 0)
}
