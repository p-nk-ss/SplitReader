import MirrolitCore
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// The language picker (`LanguagePickerDialog`, notes §5.6; Kotlin `SourceLanguageUiTest`,
/// `LanguagePickerWiringTest`, `TranslationPrivacyLineTest`): its tiles and texts on each tab, what
/// picking does, and the pack check when it opens.
@MainActor
struct LanguagePickerTests {
    private static func content(
        _ tab: LanguagePickerTab, detection: SourceDetection = .supported(.german), chosen: Language? = nil,
        target: Language = .russian, provider: TranslationProvider = .bergamot,
        status: ReaderTranslationModel.ModelStatus = .unknown, fallbackFrom: TranslationProvider? = nil
    ) -> LanguagePickerContent {
        LanguagePickerContent(
            tab: tab, detection: detection, chosenSource: chosen, target: target, provider: provider, modelStatus: status,
            fallbackFrom: fallbackFrom)
    }

    @Test("after a fallback the TO strip speaks of the translator that answers")
    func fallbackStrip() {
        let deepl = Self.content(.target, provider: .bergamot, status: .downloaded, fallbackFrom: .deepl)
        #expect(deepl.statusLine == "OFFLINE HQ · DOWNLOADED · FALLBACK FROM DEEPL")
        #expect(deepl.privacy == .onDevice, "the text is not sent to DeepL while Offline HQ answers")
        let system = Self.content(.target, provider: .bergamot, status: .unknown, fallbackFrom: .system)
        #expect(system.statusLine == "OFFLINE HQ · FALLBACK FROM SYSTEM")
        // No fallback: as before.
        #expect(Self.content(.target, provider: .system, status: .downloaded).statusLine == "SYSTEM · DOWNLOADED")
        #expect(Self.content(.target, provider: .deepl, status: .unknown).statusLine == nil)
        #expect(Self.content(.source, provider: .bergamot, status: .downloaded, fallbackFrom: .system).statusLine == nil)
    }

    private static func tile(_ language: Language, in content: LanguagePickerContent) -> LanguagePickerTile {
        content.tiles.first { $0.choice == language }!
    }

    @Test("the source tab shows what was detected and picks or clears the book's language")
    func sourceTabPicks() {
        let content = Self.content(.source, detection: .unsupported("fi"))
        #expect(content.automatic?.subtitle == "Detected: Finnish — not supported")
        var picked: [Language?] = []
        var targets: [Language] = []
        var dismissed = 0
        for tile in [Self.tile(.german, in: content), content.automatic!] {
            LanguagePickerContent.pick(
                tile, on: .source, selectSource: { picked.append($0) }, selectTarget: { targets.append($0) },
                dismiss: { dismissed += 1 })
        }
        #expect(picked == [.german, nil])
        #expect(targets.isEmpty)
        #expect(dismissed == 2)
    }

    @Test("the target tab still picks the translation's language")
    func targetTabPicks() {
        let content = Self.content(.target)
        #expect(content.automatic == nil)
        var sources: [Language?] = []
        var targets: [Language] = []
        var dismissed = 0
        LanguagePickerContent.pick(
            Self.tile(.german, in: content), on: .target, selectSource: { sources.append($0) },
            selectTarget: { targets.append($0) }, dismiss: { dismissed += 1 })
        #expect(targets == [.german])
        #expect(sources.isEmpty)
        #expect(dismissed == 1)
    }

    @Test("picking a language calls the model once and closes the picker")
    func pickReachesModel() async throws {
        try await withTranslationRig { rig in
            let model = await rig.opened(TranslationBooks.marked([[("eng_", 12)]]))
            #expect(model.source == .english && model.target != .french)
            var calls = 0
            var dismissed = 0
            let content = Self.content(.target, target: model.target)
            LanguagePickerContent.pick(
                Self.tile(.french, in: content), on: .target, selectSource: { _ in calls += 1 },
                selectTarget: { calls += 1; model.setTargetLanguage($0) }, dismiss: { dismissed += 1 })
            #expect(calls == 1)
            #expect(dismissed == 1)
            #expect(model.target == .french)
            #expect(rig.preferences.getTargetLanguage() == .french)
        }
    }

    @Test("the selected tile: AUTO with no choice, the choice on FROM, the target on TO")
    func selectedTiles() {
        let automatic = Self.content(.source)
        #expect(automatic.automatic?.selected == true)
        #expect(automatic.tiles.filter(\.selected).isEmpty)

        let chosen = Self.content(.source, chosen: .french, target: .russian)
        #expect(chosen.automatic?.selected == false)
        #expect(chosen.tiles.filter(\.selected).map(\.choice) == [.french])

        let target = Self.content(.target, chosen: .french, target: .russian)
        #expect(target.tiles.filter(\.selected).map(\.choice) == [.russian])
    }

    @Test("the AUTO tile says what was detected")
    func autoSubtitles() {
        #expect(Self.content(.source, detection: .supported(.german)).automatic?.subtitle == "Detected: Deutsch")
        #expect(Self.content(.source, detection: .unsupported("fi")).automatic?.subtitle == "Detected: Finnish — not supported")
        #expect(Self.content(.source, detection: .unknown).automatic?.subtitle == "Not detected")
        let auto = Self.content(.source).automatic
        #expect(auto?.badge == "AUTO")
        #expect(auto?.title == "Automatic")
        #expect(auto?.id == "language_auto")
    }

    @Test("the grid: every language in the enum's order, badge, endonym and endonym again")
    func grid() {
        for tab in [LanguagePickerTab.source, .target] {
            let tiles = Self.content(tab).tiles
            #expect(tiles.map(\.choice) == Language.allCases)
            #expect(tiles.map(\.badge) == Language.allCases.map(\.badge))
            #expect(tiles.map(\.title) == Language.allCases.map(\.displayName))
            #expect(tiles.map(\.subtitle) == Language.allCases.map(\.displayName))
        }
        let ukrainian = Self.tile(.ukrainian, in: Self.content(.target))
        #expect(ukrainian.badge == "UA")
        #expect(ukrainian.id == "language_uk")
    }

    @Test("the titles, the tabs and the eyebrow")
    func titles() {
        #expect(LanguagePickerContent.eyebrow == "Languages")
        #expect(Self.content(.source).title == "Book's language")
        #expect(Self.content(.target).title == "Translate into")
        #expect(LanguagePickerContent.tabLabel(.source) == "FROM")
        #expect(LanguagePickerContent.tabLabel(.target) == "TO")
    }

    @Test("the source strip says the choice is remembered and makes no claim about the translator")
    func sourceStrip() {
        #expect(LanguagePickerContent.sourceInfo
            == "Detected from the book's text. Choose a language if it's wrong; it's remembered for this book.")
        #expect(Self.content(.source, provider: .deepl).privacy == nil)
    }

    // MARK: `TranslationPrivacyLineTest.kt` (its four tests, under their names)

    @Test("an online translator does not claim no cloud calls and says where the text goes")
    func onlineTranslatorSaysWhereTextGoes() {
        let text = Self.content(.target, provider: .deepl).privacy?.text
        #expect(text?.contains("no cloud calls") == false)
        #expect(text?.contains("On-device translation") == false)
        #expect(text == "Online translation · text is sent to DeepL")
    }

    @Test("Quick Translate names Google, where its text actually goes")
    func quickTranslateNamesGoogle() {
        let text = Self.content(.target, provider: .quickTranslate).privacy?.text
        #expect(text?.contains("no cloud calls") == false)
        #expect(text == "Online translation · text is sent to Google")
    }

    @Test("an on-device translator keeps the on-device line", arguments: [TranslationProvider.bergamot, .system])
    func onDeviceTranslatorKeepsLine(provider: TranslationProvider) {
        let privacy = Self.content(.target, provider: provider).privacy
        #expect(privacy == .onDevice)
        #expect(LanguagePickerContent.onDeviceInfo == "On-device translation · ")
        #expect(LanguagePickerContent.noCloudCalls == "no cloud calls")
        #expect(privacy?.text == "On-device translation · no cloud calls")
        #expect(privacy?.text.contains("text is sent to") == false)
    }

    @Test("every online translator names who receives the text, and no on-device one does",
          arguments: TranslationProvider.allCases)
    func everyOnlineTranslatorNamesReceiver(provider: TranslationProvider) {
        #expect(provider.requiresNetwork == (provider.sendsTextTo != nil))
        let privacy = Self.content(.target, provider: provider).privacy
        if let to = provider.sendsTextTo {
            #expect(privacy == .online(sendsTextTo: to))
            #expect(privacy?.text == "Online translation · text is sent to \(to)")
        } else {
            #expect(privacy == .onDevice)
        }
    }

    @Test("the on-device translator's state shows on TO only when it is known, under its own name")
    func statusLine() {
        #expect(Self.content(.target, status: .unknown).statusLine == nil)
        #expect(Self.content(.target, status: .downloaded).statusLine == "OFFLINE HQ · DOWNLOADED")
        #expect(Self.content(.target, status: .notDownloaded).statusLine == "OFFLINE HQ · NOT DOWNLOADED")
        #expect(Self.content(.target, provider: .system, status: .downloaded).statusLine == "SYSTEM · DOWNLOADED")
        #expect(Self.content(.target, provider: .system, status: .notDownloaded).statusLine == "SYSTEM · NOT DOWNLOADED")
        // An online translator has nothing to download.
        #expect(Self.content(.target, provider: .deepl, status: .downloaded).statusLine == nil)
        #expect(Self.content(.source, status: .downloaded).statusLine == nil)
    }

    @Test("three columns, two at the accessibility text sizes")
    func columns() {
        #expect(LanguagePickerContent.columns(.large) == 3)
        #expect(LanguagePickerContent.columns(.xxxLarge) == 3)
        #expect(LanguagePickerContent.columns(.accessibility1) == 2)
        #expect(LanguagePickerContent.columns(.accessibility5) == 2)
    }

    @Test("opening the language picker checks the model once")
    func opensChecksOnce() async throws {
        var checks = 0
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: ReaderListHarness.phone)
        let host = UIHostingController(rootView: LanguagePickerSheet(
            tab: .target, detection: .supported(.english), chosenSource: nil, target: .russian, provider: .bergamot,
            modelStatus: .unknown,
            palette: ReaderPalette.of(.PAPER), onSelectSource: { _ in }, onSelectTarget: { _ in },
            onOpen: { checks += 1 }))
        window.rootViewController = host
        window.isHidden = false  // shown, not made key over the host app's window
        defer { window.isHidden = true; window.rootViewController = nil }
        // Until the sheet's task has run, with a generous limit (no fixed wait).
        for _ in 0..<2_000 where checks == 0 {
            window.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(checks == 1)
        window.frame = CGRect(origin: .zero, size: CGSize(width: 852, height: 393))
        for _ in 0..<10 {
            window.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(checks == 1)
    }

    @Test("the picker asks again when the translator that answers changes while it is open, not on other changes")
    func checksAgainWhenAnsweringChanges() async throws {
        var checks = 0
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: ReaderListHarness.phone)
        func sheet(_ provider: TranslationProvider, _ status: ReaderTranslationModel.ModelStatus,
                   fallbackFrom: TranslationProvider?) -> LanguagePickerSheet {
            LanguagePickerSheet(
                tab: .target, detection: .supported(.english), chosenSource: nil, target: .french, provider: provider,
                modelStatus: status, fallbackFrom: fallbackFrom,
                palette: ReaderPalette.of(.PAPER), onSelectSource: { _ in }, onSelectTarget: { _ in },
                onOpen: { checks += 1 })
        }
        let host = UIHostingController(rootView: sheet(.system, .unknown, fallbackFrom: nil))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        func settle(until count: Int) async {
            for _ in 0..<2_000 where checks < count {
                window.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(5))
            }
            for _ in 0..<10 {
                window.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        await settle(until: 1)
        #expect(checks == 1)

        host.rootView = sheet(.system, .notDownloaded, fallbackFrom: nil)  // its own answer arrives
        await settle(until: 2)
        #expect(checks == 1, "a new state is no reason to ask again")

        host.rootView = sheet(.bergamot, .unknown, fallbackFrom: .system)  // the fallback starts
        await settle(until: 2)
        #expect(checks == 2)
    }
}
