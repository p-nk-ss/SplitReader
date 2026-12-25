import MirrolitCore
import SwiftUI

/// The picker's two tabs: the book's language ("FROM") and the translation's ("TO").
enum LanguagePickerTab: String, Identifiable, CaseIterable {
    case source, target

    var id: String { rawValue }
}

/// One tile of the picker: "AUTO" (choice nil) or a language.
struct LanguagePickerTile: Identifiable, Equatable {
    let choice: Language?
    let badge: String
    let title: String
    let subtitle: String
    let selected: Bool

    var id: String { choice.map { "language_\($0.code)" } ?? "language_auto" }
}

/// What the language picker shows on one tab (`LanguagePickerDialog`, `ReaderDialogs.kt:184-276`;
/// notes §5.6, "Differs" 9), as plain values.
struct LanguagePickerContent: Equatable {
    static let eyebrow = "Languages"
    static let sourceInfo = "Detected from the book's text. Choose a language if it's wrong; it's remembered for this book."
    /// The TARGET strip for an on-device translator (Offline HQ, System): "On-device translation · "
    /// and, in italics, "no cloud calls".
    static let onDeviceInfo = "On-device translation · "
    static let noCloudCalls = "no cloud calls"

    /// The TARGET strip for an online translator: who receives the text.
    static func onlineInfo(sendsTextTo: String) -> String {
        "Online translation · text is sent to \(sendsTextTo)"
    }

    /// What the TARGET strip says about where the text goes (Kotlin `TranslationPrivacyLineTest`).
    enum Privacy: Equatable {
        case onDevice
        case online(sendsTextTo: String)

        static func of(_ provider: TranslationProvider) -> Privacy {
            provider.sendsTextTo.map { .online(sendsTextTo: $0) } ?? .onDevice
        }

        /// The strip's whole text.
        var text: String {
            switch self {
            case .onDevice: LanguagePickerContent.onDeviceInfo + LanguagePickerContent.noCloudCalls
            case .online(let to): LanguagePickerContent.onlineInfo(sendsTextTo: to)
            }
        }
    }

    let tab: LanguagePickerTab
    let title: String
    /// "AUTO" on the FROM tab; nil on TO.
    let automatic: LanguagePickerTile?
    /// The languages in `Language.allCases` order.
    let tiles: [LanguagePickerTile]
    /// Where the translator sends the text, on the TO tab; nil on FROM.
    let privacy: Privacy?
    /// The on-device translator's state on the TO tab, only when known.
    let statusLine: String?

    /// `provider`: the translator that answers (after a fallback, not the one chosen, which is
    /// `fallbackFrom`).
    init(
        tab: LanguagePickerTab, detection: SourceDetection, chosenSource: Language?, target: Language,
        provider: TranslationProvider, modelStatus: ReaderTranslationModel.ModelStatus,
        fallbackFrom: TranslationProvider? = nil
    ) {
        self.tab = tab
        switch tab {
        case .source:
            title = "Book's language"
            automatic = LanguagePickerTile(
                choice: nil, badge: "AUTO", title: "Automatic", subtitle: Self.detected(detection),
                selected: chosenSource == nil)
            tiles = Self.grid(selected: chosenSource)
            privacy = nil
            statusLine = nil
        case .target:
            title = "Translate into"
            automatic = nil
            tiles = Self.grid(selected: target)
            privacy = Privacy.of(provider)
            statusLine = modelStatus.label(provider, fallbackFrom: fallbackFrom)
        }
    }

    /// The "AUTO" tile's subtitle.
    static func detected(_ detection: SourceDetection) -> String {
        switch detection {
        case .supported(let language): "Detected: \(language.displayName)"
        case .unsupported(let code): "Detected: \(ParagraphNoteView.languageName(code)) — not supported"
        case .unknown: "Not detected"
        }
    }

    /// The tab's label.
    static func tabLabel(_ tab: LanguagePickerTab) -> String {
        switch tab {
        case .source: "FROM"
        case .target: "TO"
        }
    }

    /// Three columns; two at the accessibility text sizes, so every endonym stays whole.
    static func columns(_ size: DynamicTypeSize) -> Int {
        size.isAccessibilitySize ? 2 : 3
    }

    /// A tile was picked: the model hears it once, then the picker closes.
    static func pick(
        _ tile: LanguagePickerTile, on tab: LanguagePickerTab, selectSource: (Language?) -> Void,
        selectTarget: (Language) -> Void, dismiss: () -> Void
    ) {
        switch tab {
        case .source: selectSource(tile.choice)
        case .target: if let language = tile.choice { selectTarget(language) }
        }
        dismiss()
    }

    /// Every language as a tile, `selected` marked (the TO tab's grid; Settings' default language).
    static func grid(selected: Language?) -> [LanguagePickerTile] {
        Language.allCases.map { language in
            LanguagePickerTile(
                choice: language, badge: language.badge, title: language.displayName, subtitle: language.displayName,
                selected: language == selected)
        }
    }
}

/// The language picker: a sheet (medium and large detents) with the FROM / TO tabs, the "AUTO" tile
/// on FROM, the grid, the info strip and, on TO, the pack's state. Opening it asks the model once
/// whether the pack is here (`onOpen`, never a download); picking calls the model and closes it.
struct LanguagePickerSheet: View {
    let detection: SourceDetection
    let chosenSource: Language?
    let target: Language
    /// The translator that answers: the TO strip's privacy line and status line.
    let provider: TranslationProvider
    let modelStatus: ReaderTranslationModel.ModelStatus
    /// The translator chosen when another one answers (a fallback), else nil.
    let fallbackFrom: TranslationProvider?
    let palette: ReaderPalette
    let onSelectSource: (Language?) -> Void
    let onSelectTarget: (Language) -> Void
    let onOpen: () async -> Void

    @State private var tab: LanguagePickerTab
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicType

    init(
        tab: LanguagePickerTab, detection: SourceDetection, chosenSource: Language?, target: Language,
        provider: TranslationProvider, modelStatus: ReaderTranslationModel.ModelStatus,
        fallbackFrom: TranslationProvider? = nil, palette: ReaderPalette,
        onSelectSource: @escaping (Language?) -> Void, onSelectTarget: @escaping (Language) -> Void,
        onOpen: @escaping () async -> Void
    ) {
        _tab = State(initialValue: tab)
        self.detection = detection
        self.chosenSource = chosenSource
        self.target = target
        self.provider = provider
        self.modelStatus = modelStatus
        self.fallbackFrom = fallbackFrom
        self.palette = palette
        self.onSelectSource = onSelectSource
        self.onSelectTarget = onSelectTarget
        self.onOpen = onOpen
    }

    private var content: LanguagePickerContent {
        LanguagePickerContent(
            tab: tab, detection: detection, chosenSource: chosenSource, target: target, provider: provider,
            modelStatus: modelStatus, fallbackFrom: fallbackFrom)
    }

    var body: some View {
        let content = content
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header(content)
                tabs.padding(.top, 16)
                if let automatic = content.automatic {
                    tileView(automatic).padding(.top, 16)
                }
                grid(content).padding(.top, content.automatic == nil ? 16 : 10)
                infoStrip(content).padding(.top, 16)
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)
            .padding(.bottom, 16)
        }
        .background(Color(palette.bg).ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationBackground(Color(palette.bg))
        // Asked again when the translator that answers changes while the picker is open (a fallback
        // starting or ending), so the status line does not stay without its state.
        .task(id: provider) { await onOpen() }
    }

    private func header(_ content: LanguagePickerContent) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(LanguagePickerContent.eyebrow.uppercased())
                .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                .kerning(0.5)
                .foregroundStyle(Color(palette.ink3))
            Text(content.title)
                .font(ChromeFonts.serif(24, weight: .medium, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.ink))
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var tabs: some View {
        HStack(spacing: 8) {
            tabButton(.source, id: "language_tab_source")
            tabButton(.target, id: "language_tab_target")
        }
    }

    private func tabButton(_ value: LanguagePickerTab, id: String) -> some View {
        let selected = tab == value
        return Button { tab = value } label: {
            Text(LanguagePickerContent.tabLabel(value))
                .font(ChromeFonts.mono(12, dynamicType: dynamicType))
                .kerning(0.5)
                .foregroundStyle(Color(selected ? palette.bg : palette.ink))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color(selected ? palette.ink : palette.bg2)))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(selected ? palette.ink : palette.edge), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier(id)
    }

    private func grid(_ content: LanguagePickerContent) -> some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 10, alignment: .top),
            count: LanguagePickerContent.columns(dynamicType))
        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(content.tiles) { tileView($0) }
        }
    }

    private func tileView(_ tile: LanguagePickerTile) -> some View {
        LanguageTileButton(tile: tile, palette: palette) {
            LanguagePickerContent.pick(
                tile, on: tab, selectSource: onSelectSource, selectTarget: onSelectTarget, dismiss: { dismiss() })
        }
    }

    /// "On-device translation · " with "no cloud calls" in italics, or where an online translator
    /// sends the text.
    private func privacyLine(_ privacy: LanguagePickerContent.Privacy) -> Text {
        switch privacy {
        case .onDevice:
            Text("\(Text(LanguagePickerContent.onDeviceInfo))\(Text(LanguagePickerContent.noCloudCalls).font(ChromeFonts.serif(12, italic: true, dynamicType: dynamicType)))")
        case .online:
            Text(privacy.text)
        }
    }

    private func infoStrip(_ content: LanguagePickerContent) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "globe")
                .font(.system(size: 14))
                .foregroundStyle(Color(palette.ink3))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                switch content.tab {
                case .source:
                    Text(LanguagePickerContent.sourceInfo)
                        .font(ChromeFonts.serif(12, dynamicType: dynamicType))
                case .target:
                    privacyLine(content.privacy ?? .onDevice)
                        .font(ChromeFonts.serif(12, dynamicType: dynamicType))
                        .accessibilityIdentifier("language_privacy_line")
                    if let line = content.statusLine {
                        Text(line)
                            .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                            .kerning(0.3)
                            .foregroundStyle(Color(palette.ink3))
                            .accessibilityIdentifier("language_model_status")
                    }
                }
            }
            .foregroundStyle(Color(palette.ink2))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(palette.bg2)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(palette.edge), lineWidth: 1))
    }
}

/// One language tile (badge, name, subtitle; ink-filled when selected): the reader's picker and
/// Settings' default-language grid draw the same tile.
struct LanguageTileButton: View {
    let tile: LanguagePickerTile
    let palette: ReaderPalette
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Text(tile.badge)
                    .font(ChromeFonts.mono(11, weight: .semibold, dynamicType: dynamicType))
                    .foregroundStyle(Color(tile.selected ? palette.bg : palette.ink))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 3)
                            .fill(tile.selected ? Color(palette.bg).opacity(0.22) : Color(palette.bg3)))
                Text(tile.title)
                    .font(ChromeFonts.serif(14, dynamicType: dynamicType))
                    .foregroundStyle(Color(tile.selected ? palette.bg : palette.ink))
                Text(tile.subtitle)
                    .font(ChromeFonts.serif(11, italic: true, dynamicType: dynamicType))
                    .foregroundStyle(tile.selected ? Color(palette.bg).opacity(0.8) : Color(palette.ink3))
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(tile.selected ? palette.ink : palette.bg2)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(tile.selected ? palette.ink : palette.edge), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tile.choice == nil ? "\(tile.title), \(tile.subtitle)" : tile.title)
        .accessibilityAddTraits(tile.selected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityIdentifier(tile.id)
    }
}
