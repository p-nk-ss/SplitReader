import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// The Catalog screen: what it shows for each state of a real view model over a fake catalog
/// (`CatalogContent`), and the hosted screen — the list, its label, the error banner, the rows.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CatalogScreenTests {
    private static let pride = CatalogBook(
        source: .gutenberg, id: "1342", title: "Pride and Prejudice", author: "Jane Austen",
        languages: ["en", "fr"], coverUrl: nil,
        epubUrl: URL(string: "https://www.gutenberg.org/ebooks/1342.epub.images")!)
    private static let carol = CatalogBook(
        source: .gutenberg, id: "46", title: "A Christmas Carol", author: "Charles Dickens",
        languages: [], coverUrl: nil,
        epubUrl: URL(string: "https://www.gutenberg.org/ebooks/46.epub.images")!)

    // MARK: - CatalogContent

    @Test("an error with no list is the message with Retry")
    func errorWithoutList() async throws {
        let harness = try CatalogHarness()
        defer { harness.close() }
        harness.catalog.searchFailure = FakeFailure("boom")

        await harness.startAndSettle()

        #expect(CatalogContent.of(harness.viewModel) == .message("Search failed", retry: true))
    }

    @Test("loading with no list is the spinner")
    func loadingWithoutList() async throws {
        let harness = try CatalogHarness()
        defer { harness.close() }
        harness.catalog.holdsSearches = true

        harness.viewModel.start()
        await harness.catalog.searchCalls.wait(1)

        #expect(CatalogContent.of(harness.viewModel) == .loading)
        harness.catalog.release(0, with: .success([]))
        await harness.viewModel.searchTask?.value
    }

    @Test("no books after a search is No books found")
    func noBooksAfterSearch() async throws {
        let harness = try CatalogHarness()
        defer { harness.close() }

        await harness.startAndSettle()

        #expect(CatalogContent.of(harness.viewModel) == .message("No books found", retry: false))
    }

    @Test("no books before any search is the invitation to search")
    func noBooksBeforeSearch() throws {
        let harness = try CatalogHarness()
        defer { harness.close() }

        #expect(CatalogContent.of(harness.viewModel) == .message("Search by title or author to begin", retry: false))
    }

    @Test("books are the list under its label")
    func listUnderItsLabel() async throws {
        let harness = try CatalogHarness()
        defer { harness.close() }
        harness.catalog.listing = [Self.pride, Self.carol]

        await harness.startAndSettle()

        #expect(CatalogContent.of(harness.viewModel) == .list(label: "POPULAR", books: [Self.pride, Self.carol]))
    }

    @Test("an error with a list on screen is still the list (the error is the banner)")
    func errorWithListIsTheList() async throws {
        let harness = try CatalogHarness()
        defer { harness.close() }
        harness.catalog.listing = [Self.pride, Self.carol]
        await harness.startAndSettle()
        harness.catalog.searchFailure = FakeFailure("boom")

        harness.viewModel.retry()
        await harness.viewModel.searchTask?.value

        #expect(harness.viewModel.errorMessage == "Search failed")
        #expect(CatalogContent.of(harness.viewModel) == .list(label: "POPULAR", books: [Self.pride, Self.carol]))
    }

    // MARK: - The hosted screen

    private static let prideRow = "catalog_read_GUTENBERG/1342"
    private static let carolRow = "catalog_read_GUTENBERG/46"
    private static let emmaRow = "catalog_read_STANDARD_EBOOKS/jane-austen/emma"
    private static let banner = "catalog_error_banner"

    @Test("two books show both titles under POPULAR, and no banner")
    func showsTheList() async throws {
        let harness = try CatalogHarness()
        defer { harness.close() }
        harness.catalog.listing = [Self.pride, Self.carol]

        try await withHostedScreen(harness) { tree in
            await tree.settle { els in els.contains { $0.identifier == Self.carolRow } }

            #expect(tree.element(Self.prideRow)?.label == "Pride and Prejudice, Jane Austen")
            #expect(tree.element(Self.carolRow)?.label == "A Christmas Carol, Charles Dickens")
            #expect(tree.element(Self.prideRow)?.containers.last == "catalog_row_GUTENBERG/1342")
            #expect(tree.element(Self.prideRow)?.actions == ["Read"])
            #expect(tree.labels().contains("POPULAR"))
            #expect(tree.labels().contains("FREE PUBLIC-DOMAIN BOOKS"))
            #expect(tree.inside("catalog_source_picker").compactMap(\.label) == ["Classics", "Standard Ebooks"])
            #expect(tree.inside(Self.banner).isEmpty)
        }
    }

    @Test("Standard Ebooks: the line above the list, and rows whose action is Get in browser, or Read for a book the library holds; Classics has neither")
    func standardEbooks() async throws {
        let harness = try CatalogHarness()
        defer { harness.close() }
        harness.catalog.listing = [Self.pride]
        let hint = "Download the EPUB in the browser, then open it in Mirrolit."

        try await withHostedScreen(harness) { tree in
            await tree.settle { els in els.contains { $0.identifier == Self.prideRow } }
            #expect(!tree.labels().contains(hint))
            #expect(tree.element(Self.prideRow)?.node.accessibilityHint ?? "" == "")

            harness.catalog.listing = [browserBook(), browserBook("jane-austen/persuasion", title: "Persuasion")]
            harness.viewModel.onSourceSelected(.standardEbooks)
            #expect(await tree.settle { els in els.contains { $0.identifier == Self.emmaRow } })
            #expect(tree.element("catalog_browser_hint")?.label == hint)
            #expect(tree.element(Self.emmaRow)?.label == "Emma, Jane Austen")
            #expect(tree.element(Self.emmaRow)?.actions == ["Get in browser"])
            #expect(tree.element(Self.emmaRow)?.node.accessibilityHint == "Get in browser")

            harness.library.put("key-of-emma")
            harness.downloads.remember("key-of-emma", for: browserBook())
            #expect(await tree.settle { _ in tree.element(Self.emmaRow)?.actions == ["Read"] })
            #expect(tree.element(Self.emmaRow)?.node.accessibilityHint ?? "" == "")
            #expect(tree.element("catalog_read_STANDARD_EBOOKS/jane-austen/persuasion")?.actions == ["Get in browser"])

            // The row itself opens the page.
            let row = try #require(tree.element("catalog_read_STANDARD_EBOOKS/jane-austen/persuasion"))
            _ = row.node.accessibilityActivate()
            #expect(await tree.settle { _ in !harness.browser.pages.isEmpty })
            #expect(harness.browser.pages == [browserBook("jane-austen/persuasion").pageUrl])

            harness.viewModel.onSourceSelected(.gutenberg)
            #expect(await tree.settle { _ in tree.element("catalog_browser_hint") == nil })
        }
    }

    @Test("a failed search over the list shows the banner with Retry, the list stays POPULAR; Retry searches again")
    func failedSearchBanner() async throws {
        let harness = try CatalogHarness()
        defer { harness.close() }
        harness.catalog.listing = [Self.pride, Self.carol]

        try await withHostedScreen(harness) { tree in
            await tree.settle { els in els.contains { $0.identifier == Self.carolRow } }
            harness.catalog.searchFailure = CatalogUnavailableError(source: .gutenberg)
            harness.viewModel.retry()
            await harness.viewModel.searchTask?.value
            await tree.settle { _ in !tree.inside(Self.banner).isEmpty }

            let banner = tree.inside(Self.banner).compactMap(\.label)
            #expect(banner == ["This catalog is temporarily unavailable. Try again later.", "Dismiss", "Retry"])
            #expect(tree.labels().contains("POPULAR"))
            #expect(!tree.labels().contains("RESULTS"))
            #expect(tree.element(Self.prideRow) != nil)

            let searches = harness.catalog.searches.count
            let retry = try #require(tree.inside(Self.banner).first { $0.label == "Retry" })
            _ = retry.node.accessibilityActivate()
            await harness.catalog.searchCalls.wait(searches + 1)
        }
    }

    @Test("a failed download shows the banner without Retry; Dismiss removes it")
    func failedDownloadBanner() async throws {
        let harness = try CatalogHarness()
        defer { harness.close() }
        harness.catalog.listing = [Self.pride, Self.carol]
        harness.catalog.downloadFailure = CatalogHTTPError(status: 404)

        try await withHostedScreen(harness) { tree in
            await tree.settle { els in els.contains { $0.identifier == Self.carolRow } }
            await harness.viewModel.downloadAndOpen(Self.pride)?.value
            await tree.settle { _ in !tree.inside(Self.banner).isEmpty }

            #expect(tree.inside(Self.banner).compactMap(\.label) == ["Download failed: HTTP 404", "Dismiss"])
            #expect(tree.element(Self.prideRow) != nil)

            let dismiss = try #require(tree.inside(Self.banner).first { $0.label == "Dismiss" })
            _ = dismiss.node.accessibilityActivate()
            await tree.settle { _ in tree.inside(Self.banner).isEmpty }
            #expect(tree.inside(Self.banner).isEmpty)
            #expect(harness.viewModel.errorMessage == nil)
        }
    }

    @Test("a row shows its languages upper-cased and joined; a row without languages shows none")
    func languagesLine() async throws {
        let harness = try CatalogHarness()
        defer { harness.close() }
        harness.catalog.listing = [Self.pride, Self.carol]

        try await withHostedScreen(harness) { tree in
            await tree.settle { els in els.contains { $0.identifier == Self.carolRow } }

            #expect(tree.element(Self.prideRow)?.value == "EN · FR")
            #expect(tree.element(Self.carolRow)?.value ?? "" == "")
        }
    }

    @Test("while a book downloads its row shows the spinner and every row is disabled; afterwards all are enabled")
    func downloadingRow() async throws {
        let harness = try CatalogHarness()
        defer { harness.close() }
        harness.catalog.listing = [Self.pride, Self.carol]
        let gate = Gate()
        harness.catalog.downloadGate = gate
        harness.catalog.cancelDownload = true

        try await withHostedScreen(harness) { tree in
            await tree.settle { els in els.contains { $0.identifier == Self.carolRow } }
            let download = harness.viewModel.downloadAndOpen(Self.pride)
            await tree.settle { _ in tree.element(Self.prideRow)?.value?.contains("Downloading") == true }

            let pride = try #require(tree.element(Self.prideRow))
            let carol = try #require(tree.element(Self.carolRow))
            #expect(pride.value == "EN · FR, Downloading")
            #expect(!pride.enabled)
            #expect(carol.value ?? "" == "")
            #expect(!carol.enabled)

            gate.open()
            await download?.value
            await tree.settle { _ in tree.element(Self.carolRow)?.enabled == true }
            #expect(tree.element(Self.prideRow)?.enabled == true)
            #expect(tree.element(Self.prideRow)?.value == "EN · FR")
            #expect(tree.element(Self.carolRow)?.enabled == true)
        }
    }

    /// The screen over `harness`'s view model, hosted in a phone-sized window; its first search runs
    /// from the screen's own `.task`.
    private func withHostedScreen(
        _ harness: CatalogHarness, _ body: (HostedTree) async throws -> Void
    ) async throws {
        let screen = CatalogScreen(
            viewModel: harness.viewModel, covers: CatalogCovers(transport: FakeCatalogTransport()),
            appearance: LiveAppearance(preferences: FakeReadingPreferences()),
            makeReader: { _ in fatalError("no reader opens in these tests") }, onReaderClosed: {})
        try await HostedTree.host(UIHostingController(rootView: screen), size: ReaderListHarness.phone, body)
    }
}
