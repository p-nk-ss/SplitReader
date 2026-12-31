import MirrolitCore
import SwiftUI

/// What Settings' translation sections show (`SettingsScreen.kt:204-315`, notes §6.5 and
/// `android-offline-hq.md` §7), as plain values.
struct SettingsContent: Equatable {
    static let targetSection = "Default translation language"
    static let translationSection = "Translation"
    static let packsSection = "Language packs"
    static let storageSection = "Storage"
    static let aboutSection = "About"
    static let readAloudSection = "Read aloud"
    static let speechRate = "Speech rate"
    static let pitch = "Pitch"
    static let testVoice = "Test voice"
    static let change = "Change"
    static let delete = "Delete"
    /// A pack's action while its delete runs (iOS: the delete waits for a running download).
    static let deleting = "Deleting…"
    static let clear = "Clear"
    static let cancel = "Cancel"
    static let translationCaption = "Manage providers, API keys, region and monthly usage."
    static let noPacks =
        "No Offline HQ packs downloaded yet. Choose “Offline HQ” as the translator and packs download as you read."
    static let storageCaption = "Clearing the cache frees space; translations will be re-fetched as you read."
    static let clearTitle = "Clear cache"
    static let aboutTranslationLabel = "Translation"
    /// "Differs" 9.
    static let aboutTranslation = "Offline HQ (Mozilla/Bergamot) · System (Apple)"
    /// The translator's name before the settings' first value.
    static let unknownTranslator = "—"

    static func cachedLabel(_ count: Int) -> String { "Cached translations: \(count)" }

    static func clearMessage(_ count: Int) -> String {
        "Delete all \(count) cached translations? They will be re-fetched on demand."
    }

    /// One installed pack.
    struct PackRow: Identifiable, Equatable {
        let pair: ModelPair
        let label: String
        let deleting: Bool

        var id: String { "settings_pack_\(pair.source.code)_\(pair.target.code)" }
        var deleteID: String { "settings_pack_delete_\(pair.source.code)_\(pair.target.code)" }
        var action: String { deleting ? SettingsContent.deleting : SettingsContent.delete }
    }

    let targetName: String
    let translatorName: String
    let packRows: [PackRow]
    /// "Total … MB · Models by Mozilla (MPL-2.0)"; nil without packs (the empty text shows instead).
    let packsFooter: String?
    let cacheLabel: String

    init(
        target: Language, config: TranslatorConfigState?, packs: [InstalledPack], deleting: Set<ModelPair>,
        cachedCount: Int
    ) {
        targetName = target.displayName
        translatorName = config?.current.displayName ?? Self.unknownTranslator
        packRows = packs.map {
            PackRow(pair: $0.pair, label: SettingsViewModel.packRow($0), deleting: deleting.contains($0.pair))
        }
        packsFooter = packs.isEmpty ? nil : SettingsViewModel.packsFooter(packs)
        cacheLabel = Self.cachedLabel(cachedCount)
    }

    @MainActor
    init(_ model: SettingsViewModel) {
        self.init(
            target: model.target, config: model.config, packs: model.packs, deleting: model.deleting,
            cachedCount: model.cachedCount)
    }

    /// Settings' translator picker: no book, so no fill bar and no "not available" note; System is
    /// listed when the system can translate any pair (ruling P4).
    static func picker(_ config: TranslatorConfigState, systemListed: Bool) -> TranslatorPickerContent {
        TranslatorPickerContent.make(config, systemSupportsPair: systemListed, hasPair: false, canFillChapter: false)
    }
}

/// Settings: the reading appearance (`SettingsScreen.kt:156-211` with "Split ratio" and "Show
/// translation"), the default translation language, the translator, the Offline HQ language packs,
/// the translation cache, Read aloud (after Storage, before About: the plan's "Differs from Android"
/// 10), About, the library tier and, in debug builds, the premium switch for testing. It is a tab of
/// its own (never over the reader); its pickers are sheets.
struct SettingsScreen: View {
    let entitlement: any EntitlementRepository
    let appearance: LiveAppearance
    let viewModel: SettingsViewModel

    @State private var isPremium = false
    @State private var showLanguageGrid = false
    @State private var showTranslatorPicker = false
    @State private var showClearCache = false

    var body: some View {
        let content = SettingsContent(viewModel)
        NavigationStack {
            Form {
                section("Reading") {
                    AppearanceControls(appearance: appearance.value, place: .settings) { transform in
                        appearance.update(transform)
                    }
                    .padding(.vertical, 8)
                }
                section(SettingsContent.targetSection) {
                    SettingsActionRow(
                        label: content.targetName, action: SettingsContent.change, rowID: "settings_target_row",
                        actionID: "settings_target_change", palette: palette
                    ) { showLanguageGrid = true }
                }
                Section {
                    SettingsActionRow(
                        label: content.translatorName, action: SettingsContent.change, rowID: "settings_translator_row",
                        actionID: "settings_translator_change", enabled: viewModel.config != nil,
                        palette: palette
                    ) { showTranslatorPicker = true }
                } header: {
                    ChromeSectionHeader(title: SettingsContent.translationSection, palette: palette)
                } footer: {
                    Text(SettingsContent.translationCaption).chrome(.hint, palette)
                }
                .chromeRow(palette)
                packsSection(content)
                Section {
                    SettingsActionRow(
                        label: content.cacheLabel, action: SettingsContent.clear, labelID: "settings_cache_count",
                        actionID: "settings_cache_clear", palette: palette
                    ) { showClearCache = true }
                } header: {
                    ChromeSectionHeader(title: SettingsContent.storageSection, palette: palette)
                } footer: {
                    Text(SettingsContent.storageCaption).chrome(.hint, palette)
                }
                .chromeRow(palette)
                ReadAloudSection(viewModel: viewModel, palette: palette)
                section(SettingsContent.aboutSection) {
                    LabeledContent {
                        Text(SettingsContent.aboutTranslation).chrome(.rowSubtitle, palette)
                    } label: {
                        Text(SettingsContent.aboutTranslationLabel).chrome(.rowTitle, palette)
                    }
                }
                section("Premium") {
                    Text(isPremium
                        ? "Premium active · unlimited library"
                        : "Free tier · up to \(AddBookToLibraryUseCase.FREE_BOOK_LIMIT) books")
                        .chrome(.rowSubtitle, palette)
                }
                #if DEBUG
                section("Debug") {
                    Toggle(isOn: Binding(get: { isPremium }, set: { entitlement.setPremium($0) })) {
                        Text("Premium (debug)").chrome(.rowTitle, palette)
                        Text("Unlock unlimited library for testing. Debug builds only.").chrome(.hint, palette)
                    }
                    .accessibilityIdentifier("settings_debug_premium_switch")
                    NavigationLink { BergamotProbeView(palette: palette) } label: {
                        Text("Bergamot probe").chrome(.rowTitle, palette)
                    }
                }
                #endif
            }
            .chromeScreen(palette)
            .chromeTitle("Settings", palette)
        }
        .overlay(alignment: .bottom) {
            if let text = viewModel.notice.text {
                TransientNoticeView(text: text, palette: palette)
                    .padding(.bottom, 16)
            }
        }
        .task {
            for await premium in entitlement.premiumUpdates() { isPremium = premium }
        }
        .task { await viewModel.appeared() }
        .sheet(isPresented: $showLanguageGrid) {
            LanguageGridSheet(current: viewModel.target, palette: palette) { viewModel.setTarget($0) }
        }
        .sheet(isPresented: $showTranslatorPicker) {
            SettingsTranslatorPicker(viewModel: viewModel, palette: palette)
        }
        .alert(SettingsContent.clearTitle, isPresented: $showClearCache) {
            Button(SettingsContent.clear, role: .destructive) {
                Task { await viewModel.clearCache() }
            }
            Button(SettingsContent.cancel, role: .cancel) {}
        } message: {
            Text(SettingsContent.clearMessage(viewModel.cachedCount))
        }
    }

    private var palette: ReaderPalette { appearance.palette }

    private func section(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        Section {
            rows()
        } header: {
            ChromeSectionHeader(title: title, palette: palette)
        }
        .chromeRow(palette)
    }

    private func packsSection(_ content: SettingsContent) -> some View {
        Section {
            if content.packRows.isEmpty {
                Text(SettingsContent.noPacks)
                    .chrome(.hint, palette)
                    .accessibilityIdentifier("settings_packs_empty")
            } else {
                ForEach(content.packRows) { row in
                    SettingsActionRow(
                        label: row.label, action: row.action, rowID: row.id, actionID: row.deleteID,
                        enabled: !row.deleting, palette: palette
                    ) {
                        Task { await viewModel.deletePack(row.pair) }
                    }
                }
            }
        } header: {
            ChromeSectionHeader(title: SettingsContent.packsSection, palette: palette)
        } footer: {
            if let footer = content.packsFooter {
                Text(footer).chrome(.hint, palette).accessibilityIdentifier("settings_packs_footer")
            }
        }
        .chromeRow(palette)
    }
}

/// Read aloud (`SettingsScreen.kt:324-347`): "Speech rate" and "Pitch", each its label with the value
/// ("×1.00") trailing and a continuous slider over `ReadingDefaults.TTS_*_RANGE` under them, then
/// "Test voice". A slider writes on every change, as Android's. VoiceOver reads a row once: the texts
/// above the slider are hidden from it, the slider is labelled ("Speech rate") and valued ("×1.00").
struct ReadAloudSection: View {
    let viewModel: SettingsViewModel
    let palette: ReaderPalette

    init(viewModel: SettingsViewModel, palette: ReaderPalette) {
        self.viewModel = viewModel
        self.palette = palette
    }

    var body: some View {
        Section {
            SliderRow(
                label: SettingsContent.speechRate, value: viewModel.ttsRate, range: ReadingDefaults.TTS_RATE_RANGE,
                id: "settings_tts_rate", palette: palette
            ) { viewModel.setTtsRate($0) }
            SliderRow(
                label: SettingsContent.pitch, value: viewModel.ttsPitch, range: ReadingDefaults.TTS_PITCH_RANGE,
                id: "settings_tts_pitch", palette: palette
            ) { viewModel.setTtsPitch($0) }
            Button(SettingsContent.testVoice) { viewModel.testVoice() }
                .quietButton(palette)
                .accessibilityIdentifier("settings_test_voice")
        } header: {
            ChromeSectionHeader(title: SettingsContent.readAloudSection, palette: palette)
        }
        .chromeRow(palette)
    }

    private struct SliderRow: View {
        let label: String
        let value: Float
        let range: ClosedRange<Float>
        let id: String
        let palette: ReaderPalette
        let onChange: (Float) -> Void

        var body: some View {
            let valueText = SettingsViewModel.valueLabel(value)
            VStack(alignment: .leading, spacing: 4) {
                // Hidden from accessibility: the slider carries the label and the value, so VoiceOver
                // reads the row once (the user's answer of 2026-12-23).
                HStack {
                    Text(label).chrome(.rowTitle, palette)
                    Spacer()
                    Text(valueText).chrome(.eyebrow, palette)
                }
                .accessibilityHidden(true)
                // The slider's label is its accessibility label (the visible one is the row's text).
                Slider(value: Binding(get: { value }, set: { onChange($0) }), in: range) {
                    Text(label)
                }
                .accessibilityValue(valueText)
                .accessibilityIdentifier(id)
            }
        }
    }
}

/// A Settings row: a label and an action button (Android's `RowValue`) side by side, or the button
/// under the label when the two do not fit on one line (large text on a narrow phone). The label
/// wraps; it is never cut. `rowID` names the row (its label and button inside); `labelID` the label.
struct SettingsActionRow: View {
    let label: String
    let action: String
    var rowID: String?
    var labelID: String?
    let actionID: String
    var enabled = true
    let palette: ReaderPalette
    let onTap: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                labelText
                Spacer(minLength: 0)
                button
            }
            VStack(alignment: .leading, spacing: 8) {
                labelText
                button
            }
        }
        .accessibilityElement(children: .contain)
        .modifier(OptionalIdentifier(id: rowID))
        // The button's 44 pt are most of the row's height.
        .listRowInsets(.vertical, 4)
    }

    private var labelText: some View {
        Text(label)
            .chrome(.rowTitle, palette)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(OptionalIdentifier(id: labelID))
    }

    private var button: some View {
        // A style of its own: in a Form a default-style button would take taps on the whole row.
        Button(action, action: onTap)
            .quietButton(palette)
            .fixedSize(horizontal: false, vertical: true)
            .disabled(!enabled)
            .accessibilityIdentifier(actionID)
    }
}

private struct OptionalIdentifier: ViewModifier {
    let id: String?

    func body(content: Content) -> some View {
        if let id {
            content.accessibilityIdentifier(id)
        } else {
            content
        }
    }
}

/// Settings' translator picker: the reader's sheet over the view model (no fill-chapter action).
/// Opening it reads keys and usage again; it follows the config while open.
struct SettingsTranslatorPicker: View {
    let viewModel: SettingsViewModel
    let palette: ReaderPalette

    var body: some View {
        let viewModel = viewModel
        if let config = viewModel.config {
            TranslatorPickerSheet(
                content: SettingsContent.picker(config, systemListed: viewModel.systemListed), config: config,
                palette: palette,
                onSelect: { p in Task { await viewModel.select(p) } },
                onConfigure: { p, key, secondary in
                    Task { await viewModel.configure(p, key: key, secondary: secondary) }
                },
                onClear: { p in Task { await viewModel.clear(p) } },
                onResetUsage: { p in Task { await viewModel.resetUsage(p) } })
            .task { await viewModel.refreshConfig() }
        }
    }
}
