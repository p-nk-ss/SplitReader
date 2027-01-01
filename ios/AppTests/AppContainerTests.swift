import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import MirrolitData
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// The composition root with its real pieces over a temp folder and in-memory preference stores:
/// the wiring the app runs, not a re-typed copy of it.
@MainActor
struct AppContainerTests {
    @Test("the container sweeps old orphans at start and hands that sweep to the library's imports")
    func startupSweepHandOff() async throws {
        try await withContainer(plant: { paths in
            // An import killed two hours ago: a book file with no library row.
            let orphan = paths.filesDir.appendingPathComponent("books/\(String(repeating: "e", count: 64)).epub")
            try FileManager.default.createDirectory(at: orphan.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("old".utf8).write(to: orphan)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 3600)], ofItemAtPath: orphan.path)
            return orphan
        }) { container, orphan in
            // R11: the imports wait for this very sweep, not for some other task.
            #expect(container.libraryViewModel.startupSweep == container.startupSweep)
            await container.startupSweep.value
            #expect(!FileManager.default.fileExists(atPath: orphan.path))
        }
    }

    @Test("the startup sweep also clears the Inbox of copies left an hour ago, keeping fresh ones")
    func startupSweepClearsTheInbox() async throws {
        try await withContainer(plant: { paths in
            let inbox = paths.filesDir.deletingLastPathComponent().appendingPathComponent("Documents/Inbox", isDirectory: true)
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            let fresh = inbox.appendingPathComponent("fresh.epub")
            try Data("fresh".utf8).write(to: fresh)
            return fresh
        }, now: { Date() }) { container, fresh in
            await container.startupSweep.value
            #expect(FileManager.default.fileExists(atPath: fresh.path))
        }
        try await withContainer(plant: { paths in
            let inbox = paths.filesDir.deletingLastPathComponent().appendingPathComponent("Documents/Inbox", isDirectory: true)
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            let left = inbox.appendingPathComponent("left.epub")
            try Data("left".utf8).write(to: left)
            return left
        }, now: { Date().addingTimeInterval(2 * 3600) }) { container, left in
            await container.startupSweep.value
            #expect(!FileManager.default.fileExists(atPath: left.path))
        }
    }

    @Test("the start removes leftover language packs, in a task the imports do not wait for")
    func startRemovesLeftoverPacks() async throws {
        try await withContainer(plant: { paths in
            func folder(_ name: String, _ files: [String: String]) throws -> URL {
                let dir = paths.bergamotDir.appendingPathComponent(name, isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                for (file, text) in files { try Data(text.utf8).write(to: dir.appendingPathComponent(file)) }
                return dir
            }
            let version = String(try TranslationAssets.bundled().manifest.version)
            // Everything was changed just now; the container's clock is 8 days ahead.
            return (
                cut: try folder("en-ru", ["manifest.version": version, "model.bin.gz.part": "abc"]),
                installed: try folder("en-de", ["manifest.version": version, "installed.v1": version]))
        }, now: { Date().addingTimeInterval(8 * 24 * 3600) }) { container, packs in
            await container.packCleanUp.value
            #expect(!FileManager.default.fileExists(atPath: packs.cut.path))
            #expect(FileManager.default.fileExists(atPath: packs.installed.appendingPathComponent("installed.v1").path))
            #expect(container.packCleanUp != container.startupSweep)
        }
    }

    @Test("imports, adds and deletes share the container's one library lock")
    func oneLibraryLock() async throws {
        try await withContainer(plant: { _ in () }) { container, _ in
            #expect(container.importBook.lock === container.addBook.lock)
            #expect(container.deleteBook.lock === container.addBook.lock)
        }
    }

    @Test("the app's live appearance follows what is stored, so every screen sees a change")
    func liveAppearance() async throws {
        try await withContainer(plant: { _ in () }) { container, _ in
            #expect(container.appearance.value == ReadingAppearance.defaults)
            container.preferences.updateAppearance { var a = $0; a.theme = .NIGHT; a.textSize = 22; return a }
            await eventually { container.appearance.value.theme == .NIGHT }
            #expect(container.appearance.value.textSize == 22)
            #expect(container.appearance.palette.isDark)
        }
    }

    @Test("a real book imported through the container shows as one card with its cover")
    func importsARealBook() async throws {
        try await withContainer(plant: { _ in () }) { container, _ in
            let vm = container.libraryViewModel
            let key = contentKey(try Data(contentsOf: fixture("cover-b.epub")))

            await vm.importBook(fixture("cover-b.epub"), displayName: "cover-b.epub").value

            #expect(vm.openedBook == key)
            #expect(vm.errorMessage == nil)
            #expect(vm.books.map(\.title) == ["The Blue Cover Book"])
            let cover = try #require(vm.books.first?.coverPath)
            #expect(FileManager.default.fileExists(atPath: cover), "\(cover)")
            #expect(await container.files.bookFile(for: key) != nil)
        }
    }

    @Test("the reader's view model gets the book's bookmarks over the container's repository")
    func readerBookmarks() async throws {
        try await withContainer(plant: { _ in () }) { container, _ in
            let key = contentKey(try Data(contentsOf: fixture("cover-b.epub")))
            await container.libraryViewModel.importBook(fixture("cover-b.epub"), displayName: "cover-b.epub").value
            let viewModel = container.makeReaderViewModel(uri: key, in: .library)
            let bookmarks = try #require(viewModel.bookmarks)
            #expect(bookmarks.uri == key)
            let following = Task { await bookmarks.follow() }
            defer { following.cancel() }

            try await container.bookmarkRepository.add(key, chapterIndex: 0, paragraphIndex: 1)

            await eventually { bookmarks.bookmarks.map { [$0.chapterIndex, $0.paragraphIndex] } == [[0, 1]] }
            #expect(bookmarks.bookmarks.first?.bookUri == key)
        }
    }

    @Test("the reader's view model gets the book's word saver over the container's saved words", .timeLimit(.minutes(1)))
    func readerWordSaver() async throws {
        try await withContainer(plant: { _ in () }) { container, _ in
            let key = contentKey(try Data(contentsOf: fixture("cover-b.epub")))
            await container.libraryViewModel.importBook(fixture("cover-b.epub"), displayName: "cover-b.epub").value
            let viewModel = container.makeReaderViewModel(uri: key, in: .library)
            let saver = try #require(viewModel.wordSaver)
            #expect(saver.uri == key)
            let words = container.savedWordRepository.observeAll()
            var iterator = words.makeAsyncIterator()
            // The list before the save (an empty database); the next one is the save's.
            _ = await iterator.next()

            await saver.save(SaveWordRequest(
                word: "Blue", contextSnippet: "The blue cover", sourceLang: .english, targetLang: .german,
                bookUri: key, bookTitle: "The Blue Cover Book", chapterIndex: 0, paragraphIndex: 1,
                translation: "blau"))?.value

            let saved = try #require(await iterator.next())
            #expect(saved.map { [$0.word, $0.sourceLang, $0.translation, $0.bookUri] } == [["blue", "en", "blau", key]])
            #expect(saver.notice.text == "Saved to dictionary")
        }
    }

    @Test("the reader's view model gets the book's session tracker")
    func readerSessions() async throws {
        try await withContainer(plant: { _ in () }) { container, _ in
            let viewModel = container.makeReaderViewModel(uri: "book-a", in: .library)
            let sessions = try #require(viewModel.sessions)
            #expect(sessions.uri == "book-a")
        }
    }

    @Test("the container builds one app activity from UIKit's notifications, and every reader hears it")
    func readerAppActivity() async throws {
        try await withContainer(plant: { _ in () }) { container, _ in
            #expect(container.appActivity is UIKitAppActivity)
            let first = container.makeReaderViewModel(uri: "book-a", in: .library)
            let second = container.makeReaderViewModel(uri: "book-b", in: .library)
            #expect(first.appActivity === container.appActivity)
            #expect(second.appActivity === container.appActivity)
        }
    }

    @Test("with a session head start of 300 s a session shown and hidden at once is stored on the container's database with at least 300 s", .timeLimit(.minutes(1)))
    func sessionHeadStart() async throws {
        let log = EventLog()
        try await withContainer(
            plant: { _ in () }, background: RecordingBackgroundWork(log: log), sessionHeadStart: .seconds(300)
        ) { container, _ in
            let sessions = try #require(container.makeReaderViewModel(uri: "book-a", in: .library).sessions)
            sessions.bookShown(
                Book(title: "T", author: "A", chapters: [Chapter(index: 0, title: "C", paragraphs: ["p"])], filePath: "book-a"),
                appActive: true, position: { .START }, language: { "en" })

            await sessions.bookHidden()?.value

            var stored = container.readingSessionRepository.observeSessions(since: 0).makeAsyncIterator()
            let list = try #require(await stored.next())
            #expect(list.count == 1)
            #expect((list.first?.durationSeconds ?? 0) >= 300, "\(list)")
            #expect(log.all == ["begin Reading session", "end Reading session"])
        }
    }

    @Test("the container's one synthesizer is the one it was given; each reader's speech speaks through it on its word saver's notice, one notice per reader")
    func readerSpeech() async throws {
        let speech = FakeSpeechSynthesizer()
        try await withContainer(plant: { _ in () }, speech: speech) { container, _ in
            #expect(container.speechSynthesizer === speech)
            let first = container.makeReaderViewModel(uri: "book-a", in: .library)
            let second = container.makeReaderViewModel(uri: "book-b", in: .library)
            let firstSpeech = try #require(first.speech)
            let secondSpeech = try #require(second.speech)
            #expect(firstSpeech.notice === first.wordSaver?.notice)
            #expect(secondSpeech.notice === second.wordSaver?.notice)
            #expect(firstSpeech.notice !== secondSpeech.notice)

            firstSpeech.stop()

            #expect(speech.calls == [.stop], "the reader's speech goes through the container's synthesizer")
        }
    }

    @Test("entering the background stops the container's synthesizer; resigning active and becoming active do not")
    func backgroundStopsSpeech() async throws {
        let speech = FakeSpeechSynthesizer()
        let activity = FakeAppActivity()
        try await withContainer(plant: { _ in () }, speech: speech, appActivity: activity) { container, _ in
            #expect(container.appActivity === activity)
            activity.send(.resignedActive)
            #expect(speech.calls.isEmpty, "resigning active keeps speaking")
            activity.send(.enteredBackground)
            #expect(speech.calls == [.stop], "the background stops it, inside the event")
            activity.send(.becameActive)
            #expect(speech.calls == [.stop])
        }
    }

    @Test("a released container stops nothing and refreshes nothing: its observations end with it")
    func releasedContainerHearsNothing() async throws {
        let speech = FakeSpeechSynthesizer()
        let activity = FakeAppActivity()
        weak var released: AppContainer?
        try await withContainer(plant: { _ in () }, speech: speech, appActivity: activity) { container, _ in
            // The models that hear the activity, made.
            _ = container.catalogViewModel
            _ = container.librarySummary
            _ = container.almanacViewModel
            #expect(activity.observerCount == 5)
            await container.startupSweep.value
            released = container
        }
        #expect(released == nil, "the container was released")
        #expect(activity.observerCount == 0)
        activity.send(.resignedActive, .enteredBackground)
        #expect(speech.calls.isEmpty)
    }

    @Test("Words' Pronounce and Settings' Test voice speak through the container's one synthesizer")
    func wordsAndSettingsSpeech() async throws {
        let speech = FakeSpeechSynthesizer()
        try await withContainer(plant: { _ in () }, speech: speech) { container, _ in
            let word = SavedWord(
                word: "ferry", sourceLang: "en", targetLang: "de", translation: "Fähre", bookUri: nil,
                bookTitle: "B", chapterIndex: 0, paragraphIndex: 0, contextSnippet: "")
            container.wordsViewModel.pronounce(word)
            #expect(speech.calls == [.speak(text: "ferry", code: "en")], "Words speaks through the container's synthesizer")

            let settings = container.settingsViewModel
            settings.testVoice()
            #expect(speech.calls.count == 2, "Settings speaks through the container's synthesizer: \(speech.calls)")
            #expect(speech.calls.last == .speak(
                text: SettingsViewModel.voiceSample(for: settings.target), code: settings.target.code))
        }
    }

    #if DEBUG
    /// The real synthesizer over the container's preferences and `-debugSpeech`'s silent output; the
    /// packs come from a folder that does not exist (no network).
    @Test("the speech rate set in Settings is the rate the open reader's Listen speaks with", .timeLimit(.minutes(1)))
    func settingsRateReachesListen() async throws {
        let output = DebugSpeechOutput(noVoice: [])
        try await withContainer(
            plant: { _ in () },
            fetcher: DebugPackFetcher(folder: URL(fileURLWithPath: "/var/empty/mirrolit-test-no-packs", isDirectory: true)),
            makeSpeech: {
                SystemSpeechSynthesizer(preferences: $0, output: output, session: DebugSilentAudioSession())
            }
        ) { container, _ in
            let key = contentKey(try Data(contentsOf: fixture("short-novel.epub")))
            await container.libraryViewModel.importBook(fixture("short-novel.epub"), displayName: "short-novel.epub").value
            let reader = container.makeReaderViewModel(uri: key, in: .library)
            defer { reader.close() }
            await reader.load()
            let translation = try #require(reader.translation)
            translation.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            let word = try #require(translation.selection?.word)

            /// What Listen speaks now: `rate` is the system's scale, where 0.5 is ×1.00.
            @MainActor func listen(speaksAt rate: Float, _ what: Comment) {
                reader.listen()
                #expect(output.last?.plan == UtterancePlan(
                    text: word, voiceIdentifier: "debug.en", rate: rate, pitch: 1), what)
            }
            listen(speaksAt: 0.5, "nothing set: ×1.00")
            for (set, spoken) in [(1.25, 0.625), (2, 1), (0.5, 0.25)] as [(Float, Float)] {
                container.settingsViewModel.setTtsRate(set)
                listen(speaksAt: spoken, "×\(set) set in Settings")
            }
        }
    }
    #endif

    @Test("a file opened from another app goes through the container to the library's view model")
    func incomingFilesHandOff() async throws {
        try await withContainer(plant: { paths in
            let inbox = paths.filesDir.deletingLastPathComponent().appendingPathComponent("Documents/Inbox", isDirectory: true)
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            let file = inbox.appendingPathComponent("cover-b.epub")
            try FileManager.default.copyItem(at: fixture("cover-b.epub"), to: file)
            return file
        }) { container, file in
            let key = contentKey(try Data(contentsOf: fixture("cover-b.epub")))
            await container.incomingFiles.handle(file).value

            #expect(container.libraryViewModel.books.map(\.title) == ["The Blue Cover Book"])
            #expect(container.libraryViewModel.openedBook == key)
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }

    @Test("the container's translation composition works over its own packs folder and bundled lists")
    func oneTranslationComposition() async throws {
        try await withContainer(plant: { _ in () }) { container, _ in
            let translation = container.translation
            let pair = ModelPair(source: .english, target: .german)!
            #expect(translation.offlineHQ.store.packDir(pair).deletingLastPathComponent().standardizedFileURL
                    == container.paths.bergamotDir.standardizedFileURL)
            #expect(translation.offlineHQ.prefixes.fileFor(.english) != nil)
            #expect(await translation.settings.config.current == .bergamot)
        }
    }

    @Test("the container's translators are the ones it was given: one transport, one Keychain, its own suites")
    func translatorsWired() async throws {
        let transport = RecordingTransport()
        let items = FakeKeychainItems()
        let suites = SuiteStores()
        try await withContainer(
            plant: { _ in () }, suites: suites, translators: Self.fakeTranslators(transport: transport, keyItems: items)
        ) { container, _ in
            let settings = await container.translation.settings
            #expect(suites.store(TranslationComposition.keysCheckSuiteName).object(forKey: "keys_checked_v1") as? Bool == true)
            #expect(items.log.all.contains("deleteAll \(KeychainKeyStore.service)"))
            await settings.saveKey(.deepl, key: "c-key", secondary: nil)
            #expect(items.value(service: KeychainKeyStore.service, account: "deepl_key") == Data("c-key".utf8))
            let answer = try await container.translation.repository.translate("Hi.", .english, .german, .deepl)
            #expect(answer == "[DEEPL] Hi.")
            #expect(transport.sent.count == 1)
        }
    }

    @Test("a bundle whose Offline HQ manifest is broken makes the container a launch error, never a trap")
    func brokenManifestIsALaunchError() async throws {
        try await withTempRoot { root in
            let resources = root.appendingPathComponent("Resources", isDirectory: true)
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
            try Data(#"{"version":1"#.utf8).write(to: resources.appendingPathComponent("manifest.json"))
            try FileManager.default.copyItem(
                at: TranslationAssets.bundled().prefixDirectory, to: resources.appendingPathComponent("ssplit"))
            let bundle = try #require(Bundle(url: resources))
            let paths = AppPaths(
                filesDir: root.appendingPathComponent("files", isDirectory: true),
                cacheDir: root.appendingPathComponent("cache", isDirectory: true))
            try FileManager.default.createDirectory(at: paths.filesDir, withIntermediateDirectories: true)

            let error = #expect(throws: TranslationLaunchError.self) {
                try AppContainer(
                    paths: paths, inbox: root.appendingPathComponent("Inbox", isDirectory: true),
                    stores: { _ in InMemoryKeyValueStore() }, translators: Self.fakeTranslators(), resources: bundle)
            }
            #expect(error?.localizedDescription == TranslationAssets.manifestUnreadable)
        }
    }

    @Test("the catalog's first start() reaches the injected transport with the popular list; building the container reaches it with nothing", .timeLimit(.minutes(1)))
    func catalogWired() async throws {
        let transport = FakeCatalogTransport()
        let popular = GutenbergFeed.searchURL("")
        // A 4xx never falls back, so the popular list is the one request.
        transport.answer(popular, with: .failure(CatalogHTTPError(status: 404)))
        try await withContainer(plant: { _ in () }, catalogTransport: transport) { container, _ in
            let viewModel = container.catalogViewModel
            _ = container.catalogCovers
            await container.startupSweep.value
            // No search was started while the container was built (one would be its task).
            #expect(viewModel.searchTask == nil)
            #expect(transport.requested.isEmpty)

            viewModel.start()
            await viewModel.searchTask?.value

            #expect(transport.requested == [popular])
            #expect(container.catalogViewModel === viewModel)
        }
    }

    @Test("the container's catalog downloads a book inside background work; its search begins none", .timeLimit(.minutes(1)))
    func catalogDownloadInsideBackgroundWork() async throws {
        let transport = FakeCatalogTransport()
        let popular = GutenbergFeed.searchURL("")
        transport.answer(popular, with: .failure(CatalogHTTPError(status: 404)))
        let log = EventLog()
        try await withContainer(
            plant: { _ in () }, catalogTransport: transport, background: RecordingBackgroundWork(log: log)
        ) { container, _ in
            await container.startupSweep.value
            let viewModel = container.catalogViewModel
            viewModel.start()
            await viewModel.searchTask?.value
            #expect(transport.requested == [popular])
            #expect(log.all.isEmpty, "a search begins no background work: \(log.all)")

            // The fake transport fails every download as offline.
            let book = catalogBook()
            let outcome = try await container.openCatalogBook(book)
            #expect(outcome == .failed(message: "No internet connection."))
            // The book's URL is the first download asked for, inside the one piece of work.
            #expect(transport.requested.dropFirst().first == book.epubUrl, "\(transport.requested)")
            let name = BackgroundCatalogRepository.workName
            #expect(log.all == ["begin \(name)", "threw \(name)"])
        }
    }

    @Test("the container's Catalog opens a Standard Ebooks book in the injected browser, or from the library when its download is remembered there; the transport is asked for nothing", .timeLimit(.minutes(1)))
    func catalogBrowserBookWired() async throws {
        let transport = FakeCatalogTransport()
        let browser = FakeBrowser()
        let suites = SuiteStores()
        try await withContainer(
            plant: { _ in () }, suites: suites, catalogTransport: transport, browser: browser
        ) { container, _ in
            container.selectedTab.select(.catalog)
            let viewModel = container.catalogViewModel
            await viewModel.downloadAndOpen(browserBook())?.value
            #expect(browser.pages == [browserBook().pageUrl])
            #expect(viewModel.openedBook == nil)

            // As an earlier version left it: the row, the file and the remembered key.
            let key = try await imported("tiny.epub", container)
            CatalogDownloadsStore(store: suites.store(CatalogDownloadsStore.suiteName)).remember(key, for: browserBook())
            await eventually { viewModel.action(for: browserBook()) == .read }
            await viewModel.downloadAndOpen(browserBook())?.value
            #expect(viewModel.openedBook == key)
            #expect(browser.pages.count == 1)
            #expect(transport.requested.isEmpty, "\(transport.requested)")
        }
    }

    @Test("the catalog's covers go through the injected transport, one cache for the app's life", .timeLimit(.minutes(1)))
    func catalogCoversShareTheTransport() async throws {
        let transport = FakeCatalogTransport()
        let cover = URL(string: "https://www.gutenberg.org/cache/epub/1342/pg1342.cover.medium.jpg")!
        try await withContainer(plant: { _ in () }, catalogTransport: transport) { container, _ in
            _ = await container.catalogCovers.image(cover)
            #expect(transport.requested == [cover])
            #expect(container.catalogCovers === container.catalogCovers)
        }
    }

    @Test("the tabs show the Library first and fetch nothing from the catalog until the Catalog tab is opened", .timeLimit(.minutes(1)))
    func catalogTabFetchesOnlyWhenOpened() async throws {
        let transport = FakeCatalogTransport()
        transport.answer(GutenbergFeed.searchURL(""), with: .failure(CatalogHTTPError(status: 404)))
        try await withContainer(plant: { _ in () }, catalogTransport: transport) { container, _ in
            try await HostedTree.host(
                UIHostingController(rootView: RootTabs(container: container)), size: ReaderListHarness.phone
            ) { tree in
                @MainActor func tab(_ label: String) -> HostedTree.Element? {
                    tree.elements().first { $0.label == label && $0.traits.contains(.button) }
                }
                let shown = await tree.settle { _ in tab("Catalog") != nil }
                #expect(shown)
                #expect(tab("Library") != nil)
                // The Library on screen, laid out over many passes: still nothing asked.
                await tree.settle(passes: 100)
                #expect(transport.requested.isEmpty)

                let catalogTab = try #require(tab("Catalog"))
                let control = try #require(catalogTab.node as? UIControl, "\(type(of: catalogTab.node))")
                control.sendActions(for: .touchUpInside)  // a tap on the tab (its accessibility activation is refused)
                await transport.requests.wait(1)
                #expect(transport.requested == [GutenbergFeed.searchURL("")])
            }
        }
    }

    // MARK: - A reader only in the selected tab

    /// The reader of `key` in `tab`, loaded and shown, with a list that has gone where it was sent. As
    /// `RootTabs` makes it.
    private func reader(_ container: AppContainer, _ key: String, in tab: AppTab) async -> (ReaderViewModel, FakeReaderList) {
        let viewModel = container.makeReaderViewModel(uri: key, in: tab)
        await viewModel.load()
        viewModel.shown()
        let list = FakeReaderList(for: viewModel)
        if let jump = viewModel.pendingJump {
            list.place = jump.position
            viewModel.consumePendingJump()
        }
        return (viewModel, list)
    }

    private func imported(_ name: String, _ container: AppContainer) async throws -> String {
        let key = contentKey(try Data(contentsOf: fixture(name)))
        await container.libraryViewModel.importBook(fixture(name), displayName: name, opensBook: false).value
        try #require(container.libraryViewModel.books.contains { $0.uri == key })
        return key
    }

    private static let placeA = ReadingPosition(chapter: 1, paragraph: 1, offset: 0)
    private static let placeB = ReadingPosition(chapter: 2, paragraph: 2, offset: 0)

    @Test("the Catalog's reader left by a tab change: its place, not yet reported, is stored and its destination cleared within the change; the Library opens the book there, and nothing the old reader still says overwrites what is read on; each reader's session is stored once", .timeLimit(.minutes(1)))
    func leavingTheCatalogsReaderKeepsThePlace() async throws {
        try await withContainer(plant: { _ in () }, sessionHeadStart: .seconds(300)) { container, _ in
            let key = try await imported("en-novel.epub", container)
            container.selectedTab.select(.catalog)
            container.catalogViewModel.openedBook = key
            let (old, oldList) = await reader(container, key, in: .catalog)
            oldList.place = Self.placeA // scrolled there a moment ago: the list has not reported it

            container.selectedTab.select(.library)
            #expect(container.preferences.getReadingPosition(key) == Self.placeA, "the place is not stored when the tab has changed")
            #expect(container.catalogViewModel.openedBook == nil, "the reader stays pushed in the Catalog")

            let (new, newList) = await reader(container, key, in: .library)
            #expect(newList.place == Self.placeA, "the Library opens the book where the Catalog's reader was left")
            newList.place = Self.placeB
            newList.flushPosition()
            // What SwiftUI and the old list still deliver, some hundreds of milliseconds later.
            oldList.place = ReadingPosition(chapter: 0, paragraph: 3, offset: 0)
            old.hidden()
            old.close()
            oldList.flushPosition()
            #expect(container.preferences.getReadingPosition(key) == Self.placeB, "the old reader overwrote a newer place")
            old.shown()
            old.hidden()

            new.hidden()
            new.close()
            #expect(container.preferences.getReadingPosition(key) == Self.placeB)
            // Every session either reader has ended is written when these return, so one read sees them all.
            old.sessions?.appTerminating()
            new.sessions?.appTerminating()
            var stored: [ReadingSession] = []
            for await list in container.readingSessionRepository.observeSessions(since: 0) { stored = list; break }
            #expect(stored.count == 2, "one session per reader: \(stored)")
            #expect(stored.allSatisfy { (300..<400).contains($0.durationSeconds) && $0.bookUri == key }, "\(stored)")
        }
    }

    @Test("a reader replaced in its tab by another book's, its screen's going not delivered yet, is not cut off by the new one and leaves with the tab like it", .timeLimit(.minutes(1)))
    func replacedReaderLeavesWithTheTab() async throws {
        try await withContainer(plant: { _ in () }) { container, _ in
            let first = try await imported("en-novel.epub", container)
            let second = try await imported("short-novel.epub", container)
            let (replaced, replacedList) = await reader(container, first, in: .library)
            replacedList.place = Self.placeA
            let (current, list) = await reader(container, second, in: .library)
            list.place = ReadingPosition(chapter: 0, paragraph: 2, offset: 0)
            #expect(replaced.sessions?.startedAt != nil, "the new reader cut the replaced one off")

            container.selectedTab.select(.settings)
            #expect(container.preferences.getReadingPosition(first) == Self.placeA, "the replaced reader did not leave")
            #expect(replaced.sessions?.startedAt == nil, "the replaced reader's session runs on")
            #expect(container.preferences.getReadingPosition(second) == list.place)
            #expect(current.sessions?.startedAt == nil)
        }
    }

    private static let enDeWaiting = TranslationBanner.needsDownload(
        message: TranslationBannerRule.waitingText(LanguagePair(.english, .german)), waiting: true)

    /// The reader's wait for System's languages used to end with the reader: the book opened again said
    /// "tap Download" and never started by itself.
    @Test("iOS's sheet closed while it downloads, a look at another tab, then the book again or another of the same languages: it waits at once, and is translated without a tap when the languages are here",
          .timeLimit(.minutes(1)), arguments: ["en-novel.epub", "short-novel.epub"])
    func systemWaitOutlivesTheReader(reopened: String) async throws {
        let system = FakeSystemBackend()
        let clock = TestClock()
        try await withContainer(
            plant: { _ in () }, translators: Self.fakeTranslators(system: system), appActivity: FakeAppActivity(),
            systemClock: clock
        ) { container, _ in
            container.preferences.setTargetLanguage(.german)
            await container.translation.settings.select(.system)
            let first = try await imported("en-novel.epub", container)
            let second = try await imported(reopened, container)
            let (old, _) = await reader(container, first, in: .library)
            let translation = try #require(old.translation)
            await eventually { if case .needsDownload = translation.banner { true } else { false } }
            translation.downloadSystemLanguages()
            try #require(translation.systemDownloadRequest != nil)
            translation.systemDownloadRequest = nil // iOS's sheet closed: its download goes on
            await eventually { translation.banner == Self.enDeWaiting }

            container.selectedTab.select(.words)
            container.selectedTab.select(.library)
            let (new, _) = await reader(container, second, in: .library)
            let reading = try #require(new.translation)
            var written: [TranslationBanner] = []
            reading.onBannerChange = { written.append($1) }
            await eventually { if case .needsDownload = reading.banner { true } else { false } }
            #expect(reading.banner == Self.enDeWaiting)
            #expect(!written.contains { if case .needsDownload(_, waiting: false) = $0 { true } else { false } }, "the plain card first: \(written)")

            system.downloads.markInstalled(source: .english, target: .german)
            await eventually { clock.sleeperCount == 1 }
            clock.advance(by: .seconds(5))
            await eventually { self.reading(reading) }
            #expect(reading.systemDownloadRequest == nil)
        }
    }

    @Test("Control Centre over a waiting reader, or the app away: System's languages are not asked about; at the return at once, and the card does not blink",
          .timeLimit(.minutes(1)), arguments: [false, true])
    func systemWaitFollowsTheActivity(away: Bool) async throws {
        let system = FakeSystemBackend()
        let activity = FakeAppActivity()
        let clock = TestClock()
        try await withContainer(
            plant: { _ in () }, translators: Self.fakeTranslators(system: system), appActivity: activity, systemClock: clock
        ) { container, _ in
            container.preferences.setTargetLanguage(.german)
            await container.translation.settings.select(.system)
            let book = try await imported("en-novel.epub", container)
            let (viewModel, _) = await reader(container, book, in: .library)
            let translation = try #require(viewModel.translation)
            await eventually { if case .needsDownload = translation.banner { true } else { false } }
            translation.downloadSystemLanguages()
            translation.systemDownloadRequest = nil
            await eventually { translation.banner == Self.enDeWaiting }
            await eventually { clock.sleeperCount == 1 }
            var written: [TranslationBanner] = []
            translation.onBannerChange = { written.append($1) }

            activity.send(.resignedActive)
            if away { activity.send(.enteredBackground) }
            await eventually { clock.sleeperCount == 0 }
            let asked = system.statusCalls(.english, .german)
            clock.advance(by: .seconds(60))
            #expect(system.statusCalls(.english, .german) == asked, "asked while not active")

            activity.send(.becameActive)
            await eventually { system.statusCalls(.english, .german) > asked }
            await eventually { clock.sleeperCount == 1 }
            system.downloads.markInstalled(source: .english, target: .german)
            clock.advance(by: .seconds(5))
            await eventually { reading(translation) }
            #expect(!written.drop { $0 == Self.enDeWaiting }.contains(Self.enDeWaiting), "the card blinked: \(written)")
        }
    }

    @Test("an app that starts not active: a silent System is asked again only from the first became-active, at once")
    func startsInactive() async throws {
        let system = FakeSystemBackend()
        system.answer = .noAnswer
        let activity = FakeAppActivity(phase: .inactive)
        let clock = TestClock()
        try await withContainer(
            plant: { _ in () }, translators: Self.fakeTranslators(system: system), appActivity: activity, systemClock: clock
        ) { container, _ in
            container.preferences.setTargetLanguage(.german)
            await container.translation.settings.select(.system)
            let (viewModel, _) = await reader(container, try await imported("en-novel.epub", container), in: .library)
            let translation = try #require(viewModel.translation)
            await eventually { if case .failed = translation.banner { true } else { false } }
            #expect(clock.sleeperCount == 0)
            let asked = system.statusCalls(.english, .german)
            activity.send(.becameActive)
            await eventually { system.statusCalls(.english, .german) == asked + 1 }
            // A schedule that ran while not active would have stood on the clock, which nobody moves.
            await eventually { clock.sleeperCount == 1 }
        }
    }

    /// The reader shows System's translation.
    private func reading(_ model: ReaderTranslationModel) -> Bool {
        model.snapshot.translations.values.contains { $0.contains { $0.hasPrefix("[SYSTEM] ") } }
    }

    @Test("a book deleted with its reading data right after its Catalog reader was left stays forgotten: imported again it is new", .timeLimit(.minutes(1)))
    func deletedRightAfterTheSwitch() async throws {
        try await withContainer(plant: { _ in () }) { container, _ in
            let key = try await imported("en-novel.epub", container)
            container.selectedTab.select(.catalog)
            let (old, oldList) = await reader(container, key, in: .catalog)
            oldList.place = Self.placeB

            container.selectedTab.select(.library)
            await container.libraryViewModel.deleteBook(key, alsoReadingData: true).value
            oldList.place = Self.placeA
            old.bookEndChanged(true)
            old.hidden()
            old.close()
            oldList.flushPosition()

            #expect(try await imported("en-novel.epub", container) == key)
            #expect(container.preferences.getReadingPosition(key) == .START, "a deleted book came back read")
            #expect(container.preferences.getProgress(key) == nil)
            #expect(container.preferences.getExcerpt(key) == nil)
            #expect(!container.preferences.isFinished(key))
        }
    }

    @Test("a reader made for a tab that has been left meanwhile loads and shows nothing", .timeLimit(.minutes(1)))
    func readerMadeAfterTheTabWasLeft() async throws {
        try await withContainer(plant: { _ in () }) { container, _ in
            let key = try await imported("en-novel.epub", container)
            let (late, _) = await reader(container, key, in: .catalog)

            #expect(late.sessions?.startedAt == nil, "a session runs in a tab that is not selected")
            guard case .loading = late.state else {
                Issue.record("a book was loaded in a tab that is not selected: \(late.state)")
                return
            }
        }
    }

    private static func list(in controller: UIViewController) -> ReaderListController? {
        if let list = controller as? ReaderListController { return list }
        for child in controller.children { if let list = list(in: child) { return list } }
        return nil
    }

    @Test("on screen: the tab changed under the Catalog's reader stores the place the list has not reported, takes the reader away for good and leaves the tab bar", .timeLimit(.minutes(1)))
    func hostedTabChangeUnderTheReader() async throws {
        try await withContainer(plant: { _ in () }) { container, _ in
            let key = try await imported("en-novel.epub", container)
            let host = UIHostingController(rootView: RootTabs(container: container))
            try await HostedTree.host(host, size: ReaderListHarness.phone) { tree in
                container.selectedTab.select(.catalog)
                container.catalogViewModel.openedBook = key
                try #require(await tree.pump(until: { Self.list(in: host)?.viewIfLoaded?.window != nil }))
                await tree.pump(passes: 100) // the first layout and the start's own report
                weak var list = Self.list(in: host)
                let view = try #require(list?.collectionView)
                view.contentOffset.y = 900
                list?.scrollViewDidScroll(view)
                try #require(container.preferences.getReadingPosition(key) == .START, "precondition: not reported yet")

                container.selectedTab.select(.library)
                let stored = container.preferences.getReadingPosition(key)
                #expect(stored != .START, "the place on top is not stored when the tab has changed")
                #expect(await tree.pump(until: { list?.viewIfLoaded?.window == nil }), "the reader stays on screen")
                let bar = try #require(ReaderLifecycleFactsTests.tabBar(host))
                #expect(await tree.pump(until: { !bar.isTabBarHidden }, passes: 400), "the tab bar stays hidden")
                #expect(container.preferences.getReadingPosition(key) == stored)

                container.selectedTab.select(.catalog)
                let back = await tree.settle { els in els.contains { $0.label == "FREE PUBLIC-DOMAIN BOOKS" } }
                #expect(back, "the Catalog shows its list")
                #expect(Self.list(in: host) == nil, "a reader is back in the Catalog")
                #expect(!bar.isTabBarHidden)
            }
        }
    }

    /// The "Library is full" alert over `tree`'s tabs.
    private static func limitAlert(_ tree: HostedTree) -> UIAlertController? { alert("Library is full", tree) }

    /// The alert titled `title` over `tree`'s tabs.
    private static func alert(_ title: String, _ tree: HostedTree) -> UIAlertController? {
        var top = tree.window.rootViewController
        while let next = top?.presentedViewController {
            if let alert = next as? UIAlertController, alert.title == title { return alert }
            top = next
        }
        return nil
    }

    /// What a tap on the one button of the alert titled `title` does: UIKit closes the alert, then runs
    /// the button's action (SwiftUI's, which writes the binding). A hosted alert takes no
    /// accessibility activation, so the action is read from the button, under a private UIKit key: a
    /// failure in here after an OS update means this helper, not the app.
    private static func tapButton(of title: String, _ tree: HostedTree) async throws {
        let alert = try #require(Self.alert(title, tree))
        let button = try #require(alert.actions.first)
        try #require(alert.actions.count == 1)
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        let handler = try #require(button.value(forKey: "handler").map { unsafeBitCast($0 as AnyObject, to: Handler.self) })
        await withCheckedContinuation { closed in alert.dismiss(animated: true) { closed.resume() } }
        handler(button)
    }

    enum LimitedTab: CaseIterable { case catalog, library }

    @Test("on screen: the limit reached under another tab shows no alert there; the tab selected again shows it, once; Read (an import) at the limit shows it again", .timeLimit(.minutes(1)), arguments: LimitedTab.allCases)
    func hostedLimitUnderAnotherTab(_ limited: LimitedTab) async throws {
        try await withContainer(plant: { _ in () }) { container, _ in
            for name in ["en-novel.epub", "short-novel.epub", "tiny.epub"] { _ = try await imported(name, container) }
            let tab: AppTab = limited == .catalog ? .catalog : .library
            @MainActor func reachTheLimit() async {
                switch limited {
                case .catalog: await container.catalogViewModel.downloadAndOpen(catalogBook())?.value
                case .library:
                    await container.libraryViewModel.importBook(fixture("cover-b.epub"), displayName: "cover-b.epub").value
                }
            }
            // What the alert's button writes.
            @MainActor func gotIt() {
                if limited == .catalog { container.catalogViewModel.showLimitReached = false }
                else { container.libraryViewModel.showLimitReached = false }
            }
            try await HostedTree.host(
                UIHostingController(rootView: RootTabs(container: container)), size: ReaderListHarness.phone
            ) { tree in
                container.selectedTab.select(tab)
                await tree.pump(passes: 60)
                container.selectedTab.select(.settings)
                await tree.pump(passes: 60)
                await reachTheLimit()
                #expect(await !tree.pump(until: { Self.limitAlert(tree) != nil }, passes: 100), "the alert shows over another tab")

                container.selectedTab.select(tab)
                #expect(await tree.pump(until: { Self.limitAlert(tree) != nil }, passes: 400), "the return shows no alert")
                gotIt()
                #expect(await tree.pump(until: { Self.limitAlert(tree) == nil }, passes: 400), "the alert stays")

                container.selectedTab.select(.settings)
                await tree.pump(passes: 60)
                container.selectedTab.select(tab)
                #expect(await !tree.pump(until: { Self.limitAlert(tree) != nil }, passes: 100), "the alert shows twice")

                await reachTheLimit()
                #expect(await tree.pump(until: { Self.limitAlert(tree) != nil }, passes: 400), "at the limit again: no alert")
            }
        }
    }

    @Test("on screen: an import that fails just after the Library was left shows no alert over the other tab; the Library selected again shows it with its title and message, once; a later failure shows again", .timeLimit(.minutes(1)), arguments: [AppTab.settings, .words])
    func hostedErrorUnderAnotherTab(_ other: AppTab) async throws {
        try await withContainer(plant: { _ in () }) { container, _ in
            let library = container.libraryViewModel
            @MainActor func fail() async {
                await library.importBook(fixture("corrupt.epub"), displayName: "corrupt.epub").value
            }
            try await HostedTree.host(
                UIHostingController(rootView: RootTabs(container: container)), size: ReaderListHarness.phone
            ) { tree in
                @MainActor func shown(_ tree: HostedTree) -> UIAlertController? { Self.alert("Can't open this book", tree) }
                await tree.pump(passes: 60)
                container.selectedTab.select(other)
                await tree.pump(passes: 60)
                await fail()
                let message = try #require(library.errorMessage)
                #expect(await !tree.pump(until: { shown(tree) != nil }, passes: 200), "the alert shows over another tab")

                container.selectedTab.select(.library)
                #expect(await tree.pump(until: { shown(tree) != nil }, passes: 400), "the return shows no alert")
                #expect(shown(tree)?.message == message)
                library.dismissError() // what the alert's button does
                #expect(await tree.pump(until: { shown(tree) == nil }, passes: 400), "the alert stays")

                container.selectedTab.select(other)
                await tree.pump(passes: 60)
                container.selectedTab.select(.library)
                #expect(await !tree.pump(until: { shown(tree) != nil }, passes: 100), "the alert shows twice")

                await fail()
                #expect(await tree.pump(until: { shown(tree) != nil }, passes: 400), "a later failure shows no alert")
            }
        }
    }

    @Test("on screen: an import at the limit and a failed one under another tab: the return shows both alerts, one after the other, in the order they came", .timeLimit(.minutes(1)), arguments: [true, false])
    func hostedBothAlertsWaiting(limitFirst: Bool) async throws {
        try await withContainer(plant: { _ in () }) { container, _ in
            for name in ["en-novel.epub", "short-novel.epub"] { _ = try await imported(name, container) }
            let library = container.libraryViewModel
            /// Asks for the imports together: a new one drops the error of one that ended before it.
            @MainActor func importAll(_ names: String...) async {
                for task in names.map({ library.importBook(fixture($0), displayName: $0, opensBook: false) }) { await task.value }
            }
            try await HostedTree.host(
                UIHostingController(rootView: RootTabs(container: container)), size: ReaderListHarness.phone
            ) { tree in
                await tree.pump(passes: 60)
                container.selectedTab.select(.settings)
                await tree.pump(passes: 60)
                // A full library refuses a broken file at the limit too, so it fails while a place is free.
                if limitFirst {
                    await importAll("tiny.epub", "cover-b.epub")
                    await library.deleteBook(contentKey(try Data(contentsOf: fixture("tiny.epub"))), alsoReadingData: false).value
                    await importAll("corrupt.epub")
                } else {
                    await importAll("corrupt.epub", "tiny.epub", "cover-b.epub")
                }
                try #require(library.errorMessage != nil, "precondition: an import failed")

                container.selectedTab.select(.library)
                let titles = ["Library is full", "Can't open this book"]
                let (first, second) = limitFirst ? (titles[0], titles[1]) : (titles[1], titles[0])
                #expect(await tree.pump(until: { Self.alert(first, tree) != nil }, passes: 400), "no first alert")
                #expect(Self.alert(second, tree) == nil)
                try await Self.tapButton(of: first, tree)
                #expect(await tree.pump(until: { Self.alert(second, tree) != nil }, passes: 400), "the second alert was swallowed")
                #expect(Self.alert(first, tree) == nil)
                try await Self.tapButton(of: second, tree)
                #expect(await tree.pump(until: { tree.window.rootViewController?.presentedViewController == nil }, passes: 400), "an alert stays")
            }
        }
    }

    /// "Open in" while an alert is up: the alert stays until the reader closes it, then the next comes.
    /// An alert replaced by another in one update is not presented and stays asked for.
    @Test("on screen: \"Open in\" while the Library's error alert is up: the error stays, its button brings \"Library is full\" (waiting already, or the new file's), and a later limit shows too", .timeLimit(.minutes(1)), arguments: [true, false])
    func hostedOpenInOverTheErrorAlert(limitWaits: Bool) async throws {
        try await withContainer(plant: { _ in () }) { container, _ in
            for name in ["en-novel.epub", "short-novel.epub"] + (limitWaits ? [] : ["tiny.epub"]) { _ = try await imported(name, container) }
            let library = container.libraryViewModel
            try await HostedTree.host(
                UIHostingController(rootView: RootTabs(container: container)), size: ReaderListHarness.phone
            ) { tree in
                await tree.pump(passes: 60)
                if limitWaits {
                    let imports = ["corrupt.epub", "tiny.epub", "cover-b.epub"].map {
                        library.importBook(fixture($0), displayName: $0, opensBook: false)
                    }
                    for task in imports { await task.value }
                } else {
                    library.pickerFailed(FakeFailure("The file is not available."))
                }
                try #require(await tree.pump(until: { Self.alert("Can't open this book", tree) != nil }, passes: 400))
                await tree.pump(passes: 100) // the alert has come up

                await container.openIn(fixture(limitWaits ? "en-novel.epub" : "cover-b.epub")).value
                await tree.pump(passes: 100)
                try await Self.tapButton(of: "Can't open this book", tree)
                #expect(await tree.pump(until: { Self.limitAlert(tree) != nil }, passes: 400), "the next alert was swallowed")
                try await Self.tapButton(of: "Library is full", tree)
                await library.importBook(fixture("cover-b.epub"), displayName: "cover-b.epub").value
                #expect(await tree.pump(until: { Self.limitAlert(tree) != nil }, passes: 400), "a later limit shows no alert")
            }
        }
    }

    @Test("on screen: \"Open in\" of a broken file while the Catalog's \"Library is full\" is up: the alert stays, its button brings the error in the Library, and a later one shows too; the Catalog does not tell the limit again", .timeLimit(.minutes(1)), arguments: [true, false])
    func hostedOpenInOverTheCatalogsAlert(errorWaits: Bool) async throws {
        try await withContainer(plant: { _ in () }) { container, _ in
            for name in ["en-novel.epub", "short-novel.epub", "tiny.epub"] { _ = try await imported(name, container) }
            let library = container.libraryViewModel
            try await HostedTree.host(
                UIHostingController(rootView: RootTabs(container: container)), size: ReaderListHarness.phone
            ) { tree in
                container.selectedTab.select(.catalog)
                await tree.pump(passes: 60)
                await container.catalogViewModel.downloadAndOpen(catalogBook())?.value
                try #require(await tree.pump(until: { Self.limitAlert(tree) != nil }, passes: 400))
                await tree.pump(passes: 100)
                // A place is free again, so the broken file is read.
                await library.deleteBook(contentKey(try Data(contentsOf: fixture("tiny.epub"))), alsoReadingData: false).value
                if errorWaits { library.pickerFailed(FakeFailure("The file is not available.")) }

                await container.openIn(fixture(errorWaits ? "en-novel.epub" : "corrupt.epub")).value
                await tree.pump(passes: 100)
                try await Self.tapButton(of: "Library is full", tree)
                #expect(await tree.pump(until: { Self.alert("Can't open this book", tree) != nil }, passes: 400), "the error shows no alert")
                try await Self.tapButton(of: "Can't open this book", tree)
                await library.importBook(fixture("corrupt.epub"), displayName: "corrupt.epub").value
                #expect(await tree.pump(until: { Self.alert("Can't open this book", tree) != nil }, passes: 400), "a later error shows no alert")
                try await Self.tapButton(of: "Can't open this book", tree)

                container.selectedTab.select(.catalog)
                #expect(await !tree.pump(until: { Self.limitAlert(tree) != nil }, passes: 100), "the limit is told twice")
            }
        }
    }

    @Test("the app's notice is drawn over every tab", .timeLimit(.minutes(1)), arguments: AppTab.allCases)
    func noticeOverEveryTab(_ tab: AppTab) async throws {
        try await withContainer(plant: { _ in () }) { container, _ in
            try await HostedTree.host(
                UIHostingController(rootView: RootTabs(container: container)), size: ReaderListHarness.phone
            ) { tree in
                container.selectedTab.select(tab)
                container.notice.show("“T” is in your library", for: .seconds(60))
                let shown = await tree.settle { els in els.contains { $0.identifier == "transient_notice" } }
                #expect(shown, "\(tree.labels())")
                let element = try #require(tree.element("transient_notice"))
                #expect(element.label == "“T” is in your library")
                let bar = try #require(ReaderLifecycleFactsTests.tabBar(tree.window.rootViewController!)?.tabBar)
                let frame = element.node.accessibilityFrame
                #expect(!frame.intersects(bar.convert(bar.bounds, to: nil)), "the notice covers the tab bar: \(frame)")
            }
        }
    }

    /// A container over a fresh temp folder (its Inbox is `Documents/Inbox` beside `files`); `plant` runs on its paths before the container is
    /// built (the startup sweep runs at once). `makeSpeech`: a synthesizer over the container's
    /// preferences, in place of `speech`.
    private func withContainer<P: Sendable>(
        plant: (AppPaths) throws -> P, now: @escaping @Sendable () -> Date = { Date() },
        suites: SuiteStores = SuiteStores(), translators: TranslatorBackends = AppContainerTests.fakeTranslators(),
        fetcher: (any PackFetcher)? = nil, catalogTransport: any CatalogTransport = FakeCatalogTransport(),
        browser: FakeBrowser = FakeBrowser(),
        background: any BackgroundWork = ApplicationBackgroundWork(),
        speech: any SpeechSynthesizer = FakeSpeechSynthesizer(),
        makeSpeech: ((any ReadingPreferences) -> any SpeechSynthesizer)? = nil, sessionHeadStart: Duration = .zero,
        appActivity: (any AppActivity)? = nil, systemClock: TestClock = TestClock(),
        _ body: (AppContainer, P) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mirrolit-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(
            filesDir: root.appendingPathComponent("files", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true))
        try FileManager.default.createDirectory(at: paths.filesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.cacheDir, withIntermediateDirectories: true)
        let planted = try plant(paths)
        let container = try AppContainer(
            paths: paths, inbox: root.appendingPathComponent("Documents/Inbox", isDirectory: true),
            stores: { suites.store($0) }, translators: translators, now: now, fetcher: fetcher,
            catalogTransport: catalogTransport, openInBrowser: { await browser.open($0) }, background: background, speech: makeSpeech ?? { _ in speech }, sessionHeadStart: sessionHeadStart,
            appActivity: appActivity, systemClock: systemClock)
        try await body(container, planted)
    }

    /// Fakes for the network, the Keychain and Apple's translation: no test touches the real ones.
    private static func fakeTranslators(
        transport: RecordingTransport = RecordingTransport(), keyItems: FakeKeychainItems = FakeKeychainItems(),
        system: FakeSystemBackend = FakeSystemBackend()
    ) -> TranslatorBackends {
        TranslatorBackends(transport: transport, keyItems: keyItems, systemBackend: system)
    }
}
