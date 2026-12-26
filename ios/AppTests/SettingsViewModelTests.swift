import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import MirrolitData
import Synchronization
import Testing
@testable import Mirrolit

/// A value with subscribers (Kotlin's `MutableStateFlow` in the fakes): a stream yields the value
/// now, then every new one; `finishAll` ends every stream (an in-memory publisher that stops).
/// Counts subscriptions.
final class TestFlow<T: Sendable>: Sendable {
    private struct State {
        var value: T
        var next = 0
        var subscribers: [Int: AsyncStream<T>.Continuation] = [:]
        var subscriptions = 0
    }

    private let state: Mutex<State>

    init(_ value: T) {
        state = Mutex(State(value: value))
    }

    var value: T {
        get { state.withLock { $0.value } }
        set {
            let subscribers = state.withLock { state in
                state.value = newValue
                return Array(state.subscribers.values)
            }
            subscribers.forEach { $0.yield(newValue) }
        }
    }

    /// Streams ever asked for.
    var subscriptions: Int { state.withLock { $0.subscriptions } }
    /// Streams not ended yet.
    var active: Int { state.withLock { $0.subscribers.count } }

    func stream() -> AsyncStream<T> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let id = state.withLock { state in
                state.next += 1
                state.subscriptions += 1
                state.subscribers[state.next] = continuation
                continuation.yield(state.value)
                return state.next
            }
            continuation.onTermination = { [weak self] _ in
                _ = self?.state.withLock { $0.subscribers.removeValue(forKey: id) }
            }
        }
    }

    /// Ends every stream: only an in-memory publisher's can end by itself (the packs feed); Data's
    /// cache count never does.
    func finishAll() {
        let subscribers = state.withLock { state in
            let all = Array(state.subscribers.values)
            state.subscribers = [:]
            return all
        }
        subscribers.forEach { $0.finish() }
    }
}

/// A flag set from a task and read from the test.
final class Flag: Sendable {
    private let value = Mutex(false)
    var isSet: Bool { value.withLock { $0 } }
    func set() { value.withLock { $0 = true } }
}

/// Kotlin `FakeTranslatorSettings`: logs every command ("select AZURE", "saveKey DEEPL" — never the
/// key), its config a `TestFlow`.
final class RecordingSettings: TranslatorSettings {
    let flow: TestFlow<TranslatorConfigState>
    let log = EventLog()

    init(current: TranslationProvider) {
        flow = TestFlow(TranslatorConfigState(current: current, configs: [:]))
    }

    var config: TranslatorConfigState { flow.value }
    func configUpdates() -> AsyncStream<TranslatorConfigState> { flow.stream() }
    func select(_ p: TranslationProvider) async { log.add("select \(p.rawValue)") }
    func saveKey(_ p: TranslationProvider, key: String?, secondary: String?) async { log.add("saveKey \(p.rawValue)") }
    func clear(_ p: TranslationProvider) async { log.add("clear \(p.rawValue)") }
    func resetUsage(_ p: TranslationProvider) async { log.add("resetUsage \(p.rawValue)") }
    func refresh() async { log.add("refresh") }
}

/// The composition as Settings sees it: packs and the cache count as `TestFlow`s; a delete logs the
/// pair, waits at `deleteGate` (when set), then publishes the list without the pack; a clear sets
/// the count to 0 (Kotlin `FakeTranslationRepository`).
@MainActor
final class FakeSettingsTranslation: SettingsTranslation {
    let recording = RecordingSettings(current: .quickTranslate)
    let packs = TestFlow<[InstalledPack]>([])
    let cache = TestFlow(0)
    var deleteGate: AsyncGate?
    /// When set, the settings are built only once it opens (System's language list is slow).
    var settingsGate: AsyncGate?
    private(set) var deletes: [ModelPair] = []
    var systemConfigured = false

    var settings: any TranslatorSettings {
        get async {
            await settingsGate?.wait()
            return recording
        }
    }
    var installedPacks: AsyncStream<[InstalledPack]> { packs.stream() }

    func deletePack(_ pair: ModelPair) async {
        deletes.append(pair)
        await deleteGate?.wait()
        packs.value = packs.value.filter { $0.pair != pair }
    }

    func cachedCount() -> AsyncStream<Int> { cache.stream() }
    func clearCache() async { cache.value = 0 }
}

/// `SettingsViewModel` (Kotlin `SettingsViewModelTest`): the translator commands go to the settings,
/// the config, packs and cache count follow their streams while the screen shows, a pack is deleted
/// through the composition, and the default target is the reader's own preference.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SettingsViewModelTests {
    private static let enDe = ModelPair(source: .english, target: .german)!
    private static let enFr = ModelPair(source: .english, target: .french)!
    private static let ukEn = ModelPair(source: .ukrainian, target: .english)!

    private func make(_ fake: FakeSettingsTranslation, prefs: FakeReadingPreferences = FakeReadingPreferences()) -> SettingsViewModel {
        SettingsViewModel(translation: fake, preferences: prefs, synthesizer: FakeSpeechSynthesizer())
    }

    /// Runs `appeared()` as the screen's task, and the body while it runs; then cancels it.
    private func shown(_ vm: SettingsViewModel, _ body: () async throws -> Void) async rethrows {
        let task = Task { await vm.appeared() }
        defer { task.cancel() }
        try await body()
        task.cancel()
        await task.value
    }

    @Test("translator commands are delegated")
    func translatorCommandsAreDelegated() async {
        let fake = FakeSettingsTranslation()
        let vm = make(fake)

        await vm.select(.azure)
        await vm.configure(.deepl, key: "k", secondary: nil)
        await vm.clear(.deepl)
        await vm.resetUsage(.azure)

        #expect(fake.recording.log.all == ["select AZURE", "saveKey DEEPL", "clear DEEPL", "resetUsage AZURE"])
    }

    @Test("config reaches the UI state")
    func configReachesTheUIState() async {
        let fake = FakeSettingsTranslation()
        let vm = make(fake)
        await shown(vm) {
            await eventually { vm.config?.current == .quickTranslate }
            let next = TranslatorConfigState(current: .deepl, configs: [.deepl: ProviderConfig(configured: true)])

            fake.recording.flow.value = next

            await eventually { vm.config == next }
            #expect(SettingsContent(vm).translatorName == "DeepL")
        }
    }

    /// "Cached translations: N" was read once on Android at first: translations cached while
    /// reading afterwards showed only after a restart.
    @Test("the cached translation count follows the cache")
    func theCachedTranslationCountFollowsTheCache() async {
        let fake = FakeSettingsTranslation()
        fake.cache.value = 3
        let vm = make(fake)
        await shown(vm) {
            await eventually { vm.cachedCount == 3 }

            fake.cache.value = 7  // the reader cached more
            await eventually { vm.cachedCount == 7 }

            await vm.clearCache()
            await eventually { vm.cachedCount == 0 }
            #expect(SettingsContent(vm).cacheLabel == "Cached translations: 0")

            fake.cache.value = 2  // counts again after the clear
            await eventually { vm.cachedCount == 2 }
        }
    }

    @Test("a pack row and the footer: badges, whole megabytes cut")
    func packTexts() {
        let one = InstalledPack(pair: Self.enDe, bytes: 31_400_000)
        #expect(SettingsViewModel.packRow(one) == "EN → DE · 31 MB")
        #expect(SettingsViewModel.packRow(InstalledPack(pair: Self.ukEn, bytes: 999_999)) == "UA → EN · 0 MB")
        #expect(SettingsViewModel.packsFooter([]) == "Total 0 MB · Models by Mozilla (MPL-2.0)")
        #expect(SettingsViewModel.packsFooter([one]) == "Total 31 MB · Models by Mozilla (MPL-2.0)")
        // The sum is cut once, not each pack: 31.4 + 25.7 + 0.9 = 58.0.
        let several = [one, InstalledPack(pair: Self.enFr, bytes: 25_700_000), InstalledPack(pair: Self.ukEn, bytes: 900_000)]
        #expect(SettingsViewModel.packsFooter(several) == "Total 58 MB · Models by Mozilla (MPL-2.0)")
    }

    @Test("Delete goes to the composition at once; while it waits the row says Deleting…, a second tap is ignored; the row leaves when the list is published")
    func heldDelete() async {
        let fake = FakeSettingsTranslation()
        fake.packs.value = [InstalledPack(pair: Self.enDe, bytes: 31_400_000), InstalledPack(pair: Self.enFr, bytes: 25_000_000)]
        let gate = AsyncGate()
        fake.deleteGate = gate
        let vm = make(fake)
        await shown(vm) {
            await eventually { vm.packs.count == 2 }

            let first = Task { await vm.deletePack(Self.enDe) }
            await eventually { fake.deletes == [Self.enDe] }
            // The main actor is free while the delete waits: the row reads as deleting, disabled.
            #expect(vm.deleting == [Self.enDe])
            let row = SettingsContent(vm).packRows.first { $0.pair == Self.enDe }
            #expect(row?.deleting == true)
            #expect(row?.action == "Deleting…")
            #expect(SettingsContent(vm).packRows.first { $0.pair == Self.enFr }?.action == "Delete")

            // A second tap (in a task of its own: a second delete would wait at the gate too). An
            // ignored tap returns at once; one that went through reaches the composition.
            let secondDone = Flag()
            let second = Task {
                await vm.deletePack(Self.enDe)
                secondDone.set()
            }
            await eventually { secondDone.isSet || fake.deletes.count > 1 }
            #expect(secondDone.isSet, "the second tap waits like a delete")
            #expect(fake.deletes == [Self.enDe])
            #expect(vm.packs.count == 2)

            gate.open()
            await first.value
            await second.value
            #expect(vm.deleting.isEmpty)
            await eventually { vm.packs.map(\.pair) == [Self.enFr] }
            #expect(SettingsContent(vm).packRows.map(\.label) == ["EN → FR · 25 MB"])
        }
    }

    @Test("Settings deletes a pack through the composition: the real store's list loses it")
    func deleteThroughTheComposition() async throws {
        try await withTranslationRig { rig in
            for try await _ in rig.composition.download(.english, .german, provider: .bergamot) {}
            let vm = SettingsViewModel(
                translation: rig.composition, preferences: rig.preferences, synthesizer: FakeSpeechSynthesizer())
            await shown(vm) {
                await eventually { vm.packs.map(\.pair) == [Self.enDe] }
                #expect(vm.systemListed)  // the fake system lists English, German and Russian
                #expect(vm.config?.current == .bergamot)

                await vm.deletePack(Self.enDe)

                await eventually { vm.packs.isEmpty }
                #expect(!rig.composition.offlineHQ.store.isInstalled(Self.enDe))
            }
        }
    }

    /// The cache count never ends by itself (Data observes a failed read again:
    /// `TranslationCacheStoreTests.failedCountObservesAgain`); the packs and the config are in-memory
    /// publishers, whose end Settings still answers.
    @Test("when the packs stream ends by itself its last list stays, and the next appearance follows it again (the others are not doubled)")
    func packsStreamEnds() async {
        let fake = FakeSettingsTranslation()
        fake.packs.value = [InstalledPack(pair: Self.enDe, bytes: 31_400_000)]
        let vm = make(fake)
        let first = Task { await vm.appeared() }
        await eventually { vm.packs.count == 1 && vm.following == Set(SettingsViewModel.Feed.allCases) }

        fake.packs.finishAll()
        await eventually { !vm.following.contains(.packs) }
        #expect(vm.packs.map(\.pair) == [Self.enDe])

        fake.packs.value = [InstalledPack(pair: Self.enFr, bytes: 30_000_000)]
        let second = Task { await vm.appeared() }
        await eventually { vm.packs.map(\.pair) == [Self.enFr] }
        #expect(fake.packs.subscriptions == 2)
        #expect(fake.recording.flow.subscriptions == 1)
        #expect(fake.cache.subscriptions == 1)

        first.cancel()
        second.cancel()
        await first.value
        await second.value
    }

    @Test("the streams end when the screen goes; the next appearance follows them again")
    func subscriptionsEndWithTheScreen() async {
        let fake = FakeSettingsTranslation()
        let vm = make(fake)
        let task = Task { await vm.appeared() }
        await eventually { fake.recording.flow.active == 1 && fake.packs.active == 1 && fake.cache.active == 1 }

        task.cancel()
        await task.value

        #expect(fake.recording.flow.active == 0)
        #expect(fake.packs.active == 0)
        #expect(fake.cache.active == 0)
        #expect(vm.following.isEmpty)

        await shown(vm) {
            await eventually { fake.recording.flow.active == 1 && fake.packs.active == 1 && fake.cache.active == 1 }
        }
    }

    @Test("appeared twice does not follow anything twice, and each appearance refreshes the settings")
    func appearedTwice() async {
        let fake = FakeSettingsTranslation()
        let vm = make(fake)
        let first = Task { await vm.appeared() }
        await eventually { fake.recording.flow.active == 1 && fake.packs.active == 1 && fake.cache.active == 1 }
        // With everything followed already, the second appearance only refreshes and returns; one
        // that follows a stream again never returns by itself.
        let secondDone = Flag()
        let second = Task {
            await vm.appeared()
            secondDone.set()
        }
        await eventually {
            secondDone.isSet || fake.recording.flow.subscriptions > 1 || fake.packs.subscriptions > 1
                || fake.cache.subscriptions > 1
        }
        #expect(fake.recording.log.all.count { $0 == "refresh" } == 2)
        #expect(fake.recording.flow.subscriptions == 1)
        #expect(fake.packs.subscriptions == 1)
        #expect(fake.cache.subscriptions == 1)

        first.cancel()
        second.cancel()
        await first.value
        await second.value
    }

    /// The settings are built once System's language list is read (up to 10 s): the packs and the
    /// cache count do not wait for them ("No Offline HQ packs downloaded yet" would be false meanwhile).
    @Test("the packs and the cache count show before the settings are built")
    func feedsBeforeTheSettings() async {
        let fake = FakeSettingsTranslation()
        fake.packs.value = [InstalledPack(pair: Self.enDe, bytes: 31_400_000)]
        fake.cache.value = 5
        let gate = AsyncGate()
        fake.settingsGate = gate
        let vm = make(fake)
        await shown(vm) {
            await eventually { vm.packs.map(\.pair) == [Self.enDe] && vm.cachedCount == 5 }

            gate.open()  // then the config follows, and the keys and usage are read again
            await eventually { vm.config?.current == .quickTranslate }
            await eventually { fake.recording.log.all == ["refresh"] }
        }
    }

    @Test("System is listed when the system lists languages, read at each appearance and when the picker opens")
    func systemListed() async {
        let fake = FakeSettingsTranslation()
        let vm = make(fake)
        await shown(vm) {
            await eventually { vm.config != nil }
            #expect(!vm.systemListed)
            fake.systemConfigured = true
            await vm.refreshConfig()
            #expect(vm.systemListed)
        }
        fake.systemConfigured = false
        await shown(vm) {
            await eventually { !vm.systemListed }
        }
    }

    @Test("the default language is the reader's own target: stored, and read by a reader model; a target the reader set is shown at the next appearance")
    func targetIsTheReadersPreference() async throws {
        try await withTranslationRig { rig in
            let vm = SettingsViewModel(
                translation: rig.composition, preferences: rig.preferences, synthesizer: FakeSpeechSynthesizer())
            #expect(vm.target == .english)

            vm.setTarget(.german)

            #expect(vm.target == .german)
            #expect(rig.preferences.getTargetLanguage() == .german)
            #expect(SettingsContent(vm).targetName == "Deutsch")
            #expect(rig.model().target == .german)

            rig.preferences.setTargetLanguage(.russian)  // the reader's picker
            await shown(vm) {
                await eventually { vm.target == .russian }
            }
        }
    }

    // MARK: Read aloud (Plan 4C)

    private func speaking(
        target: Language = .english, rate: Float? = nil, pitch: Float? = nil, noVoice: Set<String> = []
    ) -> (vm: SettingsViewModel, prefs: FakeReadingPreferences, speech: FakeSpeechSynthesizer) {
        let prefs = FakeReadingPreferences()
        prefs.setTargetLanguage(target)
        if let rate { prefs.saveTtsRate(rate) }
        if let pitch { prefs.saveTtsPitch(pitch) }
        let speech = FakeSpeechSynthesizer(noVoice: noVoice)
        let vm = SettingsViewModel(
            translation: FakeSettingsTranslation(), preferences: prefs, synthesizer: speech,
            notice: TransientNotice(clock: TestClock(), announce: { _ in }))
        return (vm, prefs, speech)
    }

    @Test("rate and pitch read at init through SpeechTuning: the defaults, stored values, out of range, NaN")
    func ttsRead() {
        #expect(speaking().vm.ttsRate == 1)
        #expect(speaking().vm.ttsPitch == 1)
        let stored = speaking(rate: 1.25, pitch: 0.75).vm
        #expect(stored.ttsRate == 1.25)
        #expect(stored.ttsPitch == 0.75)
        let high = speaking(rate: 7, pitch: 7).vm
        #expect(high.ttsRate == 2)
        #expect(high.ttsPitch == 2)
        let nan = speaking(rate: .nan, pitch: .nan).vm
        #expect(nan.ttsRate == 1)
        #expect(nan.ttsPitch == 1)
    }

    @Test("setTtsRate and setTtsPitch clamp, store and show")
    func ttsWrite() {
        let (vm, prefs, _) = speaking()
        for (given, expected): (Float, Float) in [(3, 2), (0.1, 0.5), (1.37, 1.37), (.nan, 1)] {
            vm.setTtsRate(given)
            #expect(vm.ttsRate == expected, "rate \(given)")
            #expect(prefs.getTtsRate() == expected, "stored rate \(given)")
            vm.setTtsPitch(given)
            #expect(vm.ttsPitch == expected, "pitch \(given)")
            #expect(prefs.getTtsPitch() == expected, "stored pitch \(given)")
        }
    }

    @Test("Test voice speaks the target's sample in the target's code: English, Russian, German")
    func testVoiceSamples() {
        let english = "The quick brown fox jumps over the lazy dog."
        let en = speaking(target: .english)
        en.vm.testVoice()
        #expect(en.speech.calls == [.speak(text: english, code: "en")])

        let ru = speaking(target: .russian)
        ru.vm.testVoice()
        guard case let .speak(text, code) = ru.speech.calls.first else {
            Issue.record("nothing spoken: \(ru.speech.calls)")
            return
        }
        #expect(ru.speech.calls.count == 1)
        #expect(Array(text.unicodeScalars) == Array("Съешь же ещё этих мягких французских булочек.".unicodeScalars))
        #expect(code == "ru")

        let de = speaking(target: .german)
        de.vm.testVoice()
        #expect(de.speech.calls == [.speak(text: Self.samples[.german]!, code: "de")])
        #expect(de.vm.notice.text == nil)
    }

    /// The user's answer of 2026-12-23 (4C Q3): a sample sentence per target language.
    private static let samples: [Language: String] = [
        .english: "The quick brown fox jumps over the lazy dog.",
        .russian: "Съешь же ещё этих мягких французских булочек.",
        .ukrainian: "Жебракують філософи при ґанку церкви в Гадячі, ще й шатро їхнє п'яне знаємо.",
        .german: "Franz jagt im komplett verwahrlosten Taxi quer durch Bayern.",
        .french: "Portez ce vieux whisky au juge blond qui fume.",
        .spanish: "El veloz murciélago hindú comía feliz cardillo y kiwi.",
        .italian: "Quel vituperabile xenofobo zelante assaggia il whisky ed esclama: alleluja!",
        .portuguese: "Um pequeno jabuti xereta viu dez cegonhas felizes.",
        .dutch: "Pa's wijze lynx bezag vroom het fikse aquaduct.",
        .polish: "Pchnąć w tę łódź jeża lub ośm skrzyń fig.",
        .chinese: "天地玄黄，宇宙洪荒，日月盈昃，辰宿列张。",
        .japanese: "いろはにほへと ちりぬるを わかよたれそ つねならむ。",
        .korean: "키스의 고유조건은 입술끼리 만나야 하고 특별한 기술은 필요치 않다.",
        .arabic: "نص حكيم له سر قاطع وذو شأن عظيم مكتوب على ثوب أخضر ومغلف بجلد أزرق.",
        .hindi: "ऋषियों को सताने वाले दुष्ट राक्षसों के राजा रावण का सर्वनाश करने वाले विष्णुवतार भगवान श्रीराम अयोध्या के महाराज दशरथ के बड़े सुपुत्र थे।",
        .turkish: "Pijamalı hasta yağız şoföre çabucak güvendi.",
        .swedish: "Flygande bäckasiner söka hwila på mjuka tuvor.",
        .czech: "Příliš žluťoučký kůň úpěl ďábelské ódy.",
    ]

    @Test("every target language has its own sample, non-empty; only English gets the English one")
    func voiceSamplePerLanguage() {
        let english = SettingsViewModel.voiceSample(for: .english)
        for language in Language.allCases {
            let sample = SettingsViewModel.voiceSample(for: language)
            #expect(!sample.isEmpty, "\(language)")
            #expect((sample == english) == (language == .english), "\(language): \(sample)")
            // Exactly the given text, scalar by scalar (String == is canonical equivalence).
            #expect(
                Array(sample.unicodeScalars) == Array((Self.samples[language] ?? "").unicodeScalars),
                "\(language): \(sample)")
        }
        #expect(Set(Language.allCases.map(SettingsViewModel.voiceSample(for:))).count == Language.allCases.count)
    }

    @Test("Test voice after setTarget(.russian) from English speaks the Russian sample")
    func testVoiceFollowsTarget() {
        let (vm, _, speech) = speaking(target: .english)
        vm.setTarget(.russian)
        vm.testVoice()
        #expect(speech.calls == [.speak(text: SettingsViewModel.voiceSample(for: .russian), code: "ru")])
        #expect(SettingsViewModel.voiceSample(for: .russian) == "Съешь же ещё этих мягких французских булочек.")
    }

    @Test("Test voice with no voice for the target: the notice names German and the way out")
    func testVoiceNoVoice() {
        let (vm, _, speech) = speaking(target: .german, noVoice: ["de"])
        vm.testVoice()
        #expect(speech.spokenCodes == ["de"])
        #expect(vm.notice.text == "No German voice on this device — add one in Settings › Accessibility › Spoken Content")
    }

    @Test("valueLabel: × and two decimals with a full stop")
    func valueLabels() {
        #expect(SettingsViewModel.valueLabel(1) == "×1.00")
        #expect(SettingsViewModel.valueLabel(0.5) == "×0.50")
        #expect(SettingsViewModel.valueLabel(2) == "×2.00")
        #expect(SettingsViewModel.valueLabel(1.234) == "×1.23")
        #expect(SettingsViewModel.valueLabel(1.236) == "×1.24")
    }

    @Test("valueLabel rounds an exact half up, as Android's \"%.2f\"")
    func valueLabelHalves() {
        #expect(SettingsViewModel.valueLabel(1.125) == "×1.13")
        #expect(SettingsViewModel.valueLabel(0.625) == "×0.63")
        #expect(SettingsViewModel.valueLabel(1.625) == "×1.63")
    }
}
