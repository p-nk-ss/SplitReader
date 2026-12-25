import Foundation
import MirrolitCore
import Observation
import Synchronization

/// What Settings uses of the translation composition: the app passes `TranslationComposition`;
/// tests pass a fake (a held delete, a packs stream that ends).
@MainActor
protocol SettingsTranslation: AnyObject {
    /// The one `TranslatorSettings` (built off the main actor; it reads the Keychain).
    var settings: any TranslatorSettings { get async }
    /// Offline HQ's installed packs now, then after every change.
    var installedPacks: AsyncStream<[InstalledPack]> { get }
    /// The app's one way to delete a pack.
    func deletePack(_ pair: ModelPair) async
    /// The number of cached translations now, then after every change; never ends by itself (a
    /// failed read is observed again in Data).
    func cachedCount() -> AsyncStream<Int>
    func clearCache() async
    /// The system lists at least two languages (System (Apple) can translate some pair).
    var systemConfigured: Bool { get }
}

extension TranslationComposition: SettingsTranslation {
    func cachedCount() -> AsyncStream<Int> { repository.cachedCount() }
    func clearCache() async { await repository.clearCache() }
    var systemConfigured: Bool { systemProvider.isConfigured() }
}

/// Settings' translation sections (`SettingsViewModel.kt`'s translator, language-pack, storage and
/// default-language parts) and its Read aloud section (`setTtsRate`, `setTtsPitch`, `testVoice`).
/// The settings' config, the installed packs and the cache count are each followed while the screen
/// shows; the translator commands go to `TranslatorSettings` (the only writer of the provider), a
/// pack is deleted only through the composition, the default target is the reader's own global
/// preference.
///
/// The streams are followed inside the task that calls `appeared()` and end with it. A stream that
/// ends by itself (the packs or the config, in-memory publishers; the cache count never does) leaves
/// its last value and is followed again at the next `appeared()`; one still followed is never
/// followed twice.
@MainActor
@Observable
final class SettingsViewModel {
    /// The settings' last value; nil until the first one.
    private(set) var config: TranslatorConfigState?
    private(set) var packs: [InstalledPack] = []
    private(set) var cachedCount = 0
    /// The default translation language (`target_language`, shared with the reader).
    private(set) var target: Language
    /// The packs whose delete is running (it waits for a running download of that pair).
    private(set) var deleting: Set<ModelPair> = []
    /// The picker lists System (Apple): the system can translate some pair ("Differs" 1).
    private(set) var systemListed = false
    /// The speech rate and pitch, clamped (`SpeechTuning`; a stored value out of range or not a
    /// number reads as the clamp: the plan's "Differs from Android" 7).
    private(set) var ttsRate: Float
    private(set) var ttsPitch: Float
    /// Test voice's "No voice for this language".
    let notice: TransientNotice

    /// The streams `appeared()` follows.
    enum Feed: CaseIterable, Sendable {
        case config, packs, cachedCount
    }

    @ObservationIgnored private let translation: any SettingsTranslation
    @ObservationIgnored private let preferences: any ReadingPreferences
    @ObservationIgnored private let speaker: WordSpeaker
    /// Who follows each stream now: the `appeared()` call that started it.
    @ObservationIgnored private var followers: [Feed: Lease] = [:]

    init(
        translation: any SettingsTranslation, preferences: any ReadingPreferences,
        synthesizer: any SpeechSynthesizer, notice: TransientNotice = TransientNotice()
    ) {
        self.translation = translation
        self.preferences = preferences
        self.notice = notice
        speaker = WordSpeaker(synthesizer: synthesizer, notice: notice)
        target = preferences.getTargetLanguage()
        ttsRate = SpeechTuning.rate(preferences.getTtsRate())
        ttsPitch = SpeechTuning.pitch(preferences.getTtsPitch())
    }

    /// The streams followed now by an `appeared()` that has not been cancelled.
    var following: Set<Feed> {
        Set(followers.filter { !$0.value.cancelled }.map(\.key))
    }

    /// The screen shows: the packs and the cache count are followed at once; the target and the
    /// settings are read again (keys and usage: `refresh`) and the config is followed once the
    /// settings are built (they wait for System's language list); all until this task is cancelled.
    func appeared() async {
        target = preferences.getTargetLanguage()
        let lease = Lease()
        let feeds = Feed.allCases.filter { followers[$0].map(\.cancelled) ?? true }
        for feed in feeds { followers[feed] = lease }
        await withTaskCancellationHandler {
            await withDiscardingTaskGroup { group in
                for feed in feeds where feed != .config {
                    group.addTask {
                        await self.follow(feed, nil)
                        await self.ended(feed, lease)
                    }
                }
                let settings = await translation.settings
                guard !Task.isCancelled else {
                    ended(.config, lease)  // never started
                    return
                }
                systemListed = translation.systemConfigured
                group.addTask { await settings.refresh() }
                if feeds.contains(.config) {
                    group.addTask {
                        await self.follow(.config, settings)
                        await self.ended(.config, lease)
                    }
                }
            }
        } onCancel: {
            lease.cancel()
        }
    }

    // MARK: Translator (the settings are the only writer; the change comes back as a config)

    func select(_ p: TranslationProvider) async {
        await translation.settings.select(p)
    }

    /// The key sheet's Save: the key goes straight to the settings and is never kept here.
    func configure(_ p: TranslationProvider, key: String?, secondary: String?) async {
        await translation.settings.saveKey(p, key: key, secondary: secondary)
    }

    func clear(_ p: TranslationProvider) async {
        await translation.settings.clear(p)
    }

    func resetUsage(_ p: TranslationProvider) async {
        await translation.settings.resetUsage(p)
    }

    /// The picker opens: keys and usage are read again, and whether the system lists languages.
    func refreshConfig() async {
        await translation.settings.refresh()
        systemListed = translation.systemConfigured
    }

    // MARK: Language packs and the cache

    /// "Delete": immediate. The pair shows as deleting until the delete returns (it waits for a
    /// running download of that pair); a second delete of it meanwhile is ignored. The row leaves
    /// when the store publishes the shorter list.
    func deletePack(_ pair: ModelPair) async {
        guard !deleting.contains(pair) else { return }
        deleting.insert(pair)
        await translation.deletePack(pair)
        deleting.remove(pair)
    }

    /// The count follows through the cache-count stream.
    func clearCache() async {
        await translation.clearCache()
    }

    // MARK: Default translation language

    /// The reader's own global target (no source == target guard here, as on Android).
    func setTarget(_ language: Language) {
        preferences.setTargetLanguage(language)
        target = language
    }

    // MARK: Read aloud

    /// Clamped (`SpeechTuning`), stored, then shown. Every call writes, as Android on every drag step.
    func setTtsRate(_ value: Float) {
        let clamped = SpeechTuning.rate(value)
        preferences.saveTtsRate(clamped)
        ttsRate = clamped
    }

    func setTtsPitch(_ value: Float) {
        let clamped = SpeechTuning.pitch(value)
        preferences.saveTtsPitch(clamped)
        ttsPitch = clamped
    }

    /// Speaks the target's sample in the target's language; no voice for it → nothing is spoken and
    /// `notice` says so.
    func testVoice() {
        speaker.speak(SpeechRequest(text: Self.voiceSample(for: target), languageCode: target.code))
    }

    /// Test voice's sentence in the target language (the user's answer of 2026-12-23, 4C Q3; Android's
    /// `VOICE_SAMPLE` has English and Russian only and gives every other target the English one).
    nonisolated static func voiceSample(for target: Language) -> String {
        switch target {
        case .english: "The quick brown fox jumps over the lazy dog."
        case .russian: "Съешь же ещё этих мягких французских булочек."
        case .ukrainian: "Жебракують філософи при ґанку церкви в Гадячі, ще й шатро їхнє п'яне знаємо."
        case .german: "Franz jagt im komplett verwahrlosten Taxi quer durch Bayern."
        case .french: "Portez ce vieux whisky au juge blond qui fume."
        case .spanish: "El veloz murciélago hindú comía feliz cardillo y kiwi."
        case .italian: "Quel vituperabile xenofobo zelante assaggia il whisky ed esclama: alleluja!"
        case .portuguese: "Um pequeno jabuti xereta viu dez cegonhas felizes."
        case .dutch: "Pa's wijze lynx bezag vroom het fikse aquaduct."
        case .polish: "Pchnąć w tę łódź jeża lub ośm skrzyń fig."
        case .chinese: "天地玄黄，宇宙洪荒，日月盈昃，辰宿列张。"
        case .japanese: "いろはにほへと ちりぬるを わかよたれそ つねならむ。"
        case .korean: "키스의 고유조건은 입술끼리 만나야 하고 특별한 기술은 필요치 않다."
        case .arabic: "نص حكيم له سر قاطع وذو شأن عظيم مكتوب على ثوب أخضر ومغلف بجلد أزرق."
        case .hindi:
            "ऋषियों को सताने वाले दुष्ट राक्षसों के राजा रावण का सर्वनाश करने वाले विष्णुवतार भगवान श्रीराम अयोध्या के महाराज दशरथ के बड़े सुपुत्र थे।"
        case .turkish: "Pijamalı hasta yağız şoföre çabucak güvendi."
        case .swedish: "Flygande bäckasiner söka hwila på mjuka tuvor."
        case .czech: "Příliš žluťoučký kůň úpěl ďábelské ódy."
        }
    }

    /// "×" + the value with two decimals, always with a full stop ("×1.00": the plan's "Differs from
    /// Android" 8), an exact half rounded up as Android's `"%.2f"` (1.125 → "×1.13").
    nonisolated static func valueLabel(_ value: Float) -> String {
        "×" + Double(value).formatted(
            .number.precision(.fractionLength(2)).rounded(rule: .toNearestOrAwayFromZero).grouping(.never)
                .locale(Locale(identifier: "en_US_POSIX")))
    }

    // MARK: Texts

    /// "EN → DE · 31 MB" (whole megabytes, cut).
    nonisolated static func packRow(_ pack: InstalledPack) -> String {
        "\(pack.pair.source.badge) → \(pack.pair.target.badge) · \(pack.bytes / 1_000_000) MB"
    }

    nonisolated static func packsFooter(_ packs: [InstalledPack]) -> String {
        "Total \(packs.reduce(Int64(0)) { $0 + $1.bytes } / 1_000_000) MB · Models by Mozilla (MPL-2.0)"
    }

    // MARK: Following

    /// `settings`: the config's source (nil for the other feeds, which do not need it).
    private func follow(_ feed: Feed, _ settings: (any TranslatorSettings)?) async {
        switch feed {
        case .config:
            guard let settings else { return }
            for await value in settings.configUpdates() { config = value }
        case .packs:
            for await value in translation.installedPacks { packs = value }
        case .cachedCount:
            for await value in translation.cachedCount() { cachedCount = value }
        }
    }

    /// `feed` stopped (cancelled, or its stream ended): the next `appeared()` follows it again.
    private func ended(_ feed: Feed, _ lease: Lease) {
        if followers[feed] === lease { followers[feed] = nil }
    }

    /// One `appeared()` call's hold on the streams it follows; cancelled with its task.
    private final class Lease: Sendable {
        private let flag = Mutex(false)

        var cancelled: Bool { flag.withLock { $0 } }
        func cancel() { flag.withLock { $0 = true } }
    }
}
