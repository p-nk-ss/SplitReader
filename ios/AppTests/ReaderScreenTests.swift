import MirrolitCore
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// `ReaderScreen` in a SwiftUI host: another `uri` opens another book, and the old book's list
/// reports its last place to the old book as it goes.
@MainActor
struct ReaderScreenTests {
    @Observable
    final class Model {
        var uri = "book-a"
        var made: [String] = []
        var left = 0
    }

    private static func controller(in view: UIViewController) -> ReaderListController? {
        if let c = view as? ReaderListController { return c }
        for child in view.children { if let c = controller(in: child) { return c } }
        return nil
    }

    private static func book(_ title: String) -> Book {
        Book(
            title: title, author: "A",
            chapters: [Chapter(index: 0, title: "One", paragraphs: prose(40))],
            filePath: title)
    }

    @Test("another uri opens another book; the old book's last place is saved under the old uri")
    func uriChangeOpensOtherBook() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let preferences = FakeReadingPreferences()
        let books = files.root.appendingPathComponent("books", isDirectory: true)
        try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
        for name in ["book-a", "book-b"] {
            try Data("a book".utf8).write(to: books.appendingPathComponent("\(name).epub"))
        }
        let parser = ScriptedBookParser([.success(Self.book("book-a")), .success(Self.book("book-b"))])
        let parse = ParseBookUseCase(
            parsers: [parser],
            environment: ParserEnvironment(
                filesDir: files.root.appendingPathComponent("files", isDirectory: true),
                cacheDir: files.root.appendingPathComponent("cache", isDirectory: true)),
            crashReporter: .none)
        let live = LiveAppearance(preferences: preferences)
        let bookFiles = FakeBookFiles(root: files.root)
        let model = Model()

        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: ReaderListHarness.phone)
        let host = UIHostingController(rootView: Host(model: model, live: live) { uri in
            model.made.append(uri)
            return ReaderViewModel(
                uri: uri, files: bookFiles, parse: parse, preferences: preferences, appearance: live,
                pictureSizes: PictureSizes())
        })
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        func settle() async {
            for _ in 0..<20 {
                window.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        func shownTitle() -> String? { Self.controller(in: host)?.content.book.title }

        for _ in 0..<100 where shownTitle() == nil { await settle() }
        #expect(shownTitle() == "book-a")
        let list = try #require(Self.controller(in: host))
        list.scrollViewWillBeginDragging(list.collectionView)
        list.collectionView.contentOffset.y += 600
        await settle()
        let seen = list.currentPosition()
        #expect(seen != .START)

        model.uri = "book-b"
        for _ in 0..<100 where shownTitle() != "book-b" { await settle() }

        #expect(model.made == ["book-a", "book-b"])
        #expect(shownTitle() == "book-b")
        #expect(preferences.getReadingPosition("book-a") == seen)
        #expect(preferences.getReadingPosition("book-b") == .START)
        #expect(model.left >= 1)  // the old book's screen part went: the Library hears of it
    }

    struct Host: View {
        let model: Model
        let live: LiveAppearance
        let make: (String) -> ReaderViewModel

        var body: some View {
            ReaderScreen(uri: model.uri, makeViewModel: make, appearance: live) { model.left += 1 }
        }
    }
}
