import MirrolitCore
import SwiftUI

/// What the picker's controls do, as plain functions (the view only calls them; tests drive them).
enum TranslatorPickerActions {
    /// A row was tapped: decided on `config` as it is now. Selecting closes the picker; a key
    /// provider without a key opens the key sheet instead (it does not select).
    static func rowTapped(
        _ row: TranslatorPickerContent.Row, config: TranslatorConfigState, select: (TranslationProvider) -> Void,
        openKeySheet: (TranslationProvider) -> Void, dismiss: () -> Void
    ) {
        switch TranslatorPickerContent.tap(row, config: config) {
        case .select:
            select(row.provider)
            dismiss()
        case .openKeySheet:
            openKeySheet(row.provider)
        }
    }

    /// The pencil: always the key sheet.
    static func pencilTapped(_ row: TranslatorPickerContent.Row, openKeySheet: (TranslationProvider) -> Void) {
        openKeySheet(row.provider)
    }

    /// The key sheet's Save: stored (and selected) by the caller, then both sheets close.
    static func keySaved(
        _ provider: TranslationProvider, key: String?, secondary: String?,
        configure: (TranslationProvider, String?, String?) -> Void, closeKeySheet: () -> Void, dismiss: () -> Void
    ) {
        configure(provider, key, secondary)
        closeKeySheet()
        dismiss()
    }

    /// The key sheet's Clear: the key is forgotten; the key sheet closes, the picker stays.
    static func keyCleared(_ provider: TranslationProvider, clear: (TranslationProvider) -> Void, closeKeySheet: () -> Void) {
        clear(provider)
        closeKeySheet()
    }

    /// "Translate the rest of this chapter", then the picker closes.
    static func fillChapter(_ fill: () -> Void, dismiss: () -> Void) {
        fill()
        dismiss()
    }
}

/// The translator picker (`TranslatorPickerDialog`; notes §6.2), shared by the reader and Settings: a
/// sheet with the two sections, each row's name, description, rating, note, key line and usage, the
/// pencil of a key provider, the reset-counter confirmation, the key sheet over it, and — in the
/// reader only — "Translate the rest of this chapter". It draws `content` and decides taps on
/// `config`, both as the caller has them now; it holds no model.
struct TranslatorPickerSheet: View {
    let content: TranslatorPickerContent
    let config: TranslatorConfigState
    let palette: ReaderPalette
    let onSelect: (TranslationProvider) -> Void
    /// Saves the key (nil keeps the stored one) and the region, and selects the provider.
    let onConfigure: (TranslationProvider, _ key: String?, _ secondary: String?) -> Void
    let onClear: (TranslationProvider) -> Void
    let onResetUsage: (TranslationProvider) -> Void
    let onFillChapter: () -> Void

    @State private var keyTarget: KeyTarget?
    @State private var resetTarget: TranslationProvider?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicType

    private struct KeyTarget: Identifiable {
        let provider: TranslationProvider
        var id: String { provider.rawValue }
    }

    init(
        content: TranslatorPickerContent, config: TranslatorConfigState, palette: ReaderPalette,
        onSelect: @escaping (TranslationProvider) -> Void,
        onConfigure: @escaping (TranslationProvider, _ key: String?, _ secondary: String?) -> Void,
        onClear: @escaping (TranslationProvider) -> Void, onResetUsage: @escaping (TranslationProvider) -> Void,
        onFillChapter: @escaping () -> Void = {}
    ) {
        self.content = content
        self.config = config
        self.palette = palette
        self.onSelect = onSelect
        self.onConfigure = onConfigure
        self.onClear = onClear
        self.onResetUsage = onResetUsage
        self.onFillChapter = onFillChapter
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PickerSheetHeader(
                    eyebrow: TranslatorPickerContent.eyebrow, title: TranslatorPickerContent.title, palette: palette)
                section(TranslatorPickerContent.freeSection, content.free).padding(.top, 16)
                section(TranslatorPickerContent.advancedSection, content.advanced).padding(.top, 20)
                if content.showsFillChapter {
                    fillBar.padding(.top, 20)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)
            .padding(.bottom, 16)
        }
        .background(Color(palette.bg).ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationBackground(Color(palette.bg))
        .sheet(item: $keyTarget) { target in
            ApiKeySheet(
                provider: target.provider, existing: config.configs[target.provider]?.configured ?? false,
                storedSecondary: config.configs[target.provider]?.secondaryValue ?? "", palette: palette,
                onSave: { key, secondary in
                    TranslatorPickerActions.keySaved(
                        target.provider, key: key, secondary: secondary, configure: onConfigure,
                        closeKeySheet: { keyTarget = nil }, dismiss: { dismiss() })
                },
                onClear: {
                    TranslatorPickerActions.keyCleared(target.provider, clear: onClear, closeKeySheet: { keyTarget = nil })
                },
                onCancel: { keyTarget = nil })
        }
        .alert(
            TranslatorPickerContent.resetCounter,
            isPresented: Binding(get: { resetTarget != nil }, set: { if !$0 { resetTarget = nil } }),
            presenting: resetTarget
        ) { provider in
            Button(TranslatorPickerContent.reset, role: .destructive) { onResetUsage(provider) }
            Button(TranslatorPickerContent.cancel, role: .cancel) {}
        } message: { provider in
            Text(TranslatorPickerContent.resetMessage(provider))
        }
    }

    private func section(_ title: String, _ rows: [TranslatorPickerContent.Row]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                .kerning(0.5)
                .foregroundStyle(Color(palette.ink3))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            ForEach(rows) { row in
                TranslatorRowView(
                    row: row, palette: palette,
                    onTap: {
                        TranslatorPickerActions.rowTapped(
                            row, config: config, select: onSelect, openKeySheet: { keyTarget = KeyTarget(provider: $0) },
                            dismiss: { dismiss() })
                    },
                    onPencil: {
                        TranslatorPickerActions.pencilTapped(row, openKeySheet: { keyTarget = KeyTarget(provider: $0) })
                    },
                    onReset: { resetTarget = row.provider })
            }
        }
    }

    private var fillBar: some View {
        TranslatorFillBar(palette: palette) {
            TranslatorPickerActions.fillChapter(onFillChapter, dismiss: { dismiss() })
        }
    }
}

/// "Translate the rest of this chapter": an ink bar, its text wrapping whole.
struct TranslatorFillBar: View {
    let palette: ReaderPalette
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        Button(action: action) {
            Text(TranslatorPickerContent.fillChapter)
                .font(ChromeFonts.serif(14, weight: .medium, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.bg))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color(palette.ink)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("translator_fill_chapter")
    }
}

/// One provider's card (`ProviderRow`): the row's button (name, description, stars, note, key line,
/// the check when selected), the pencil for a key provider, and the usage line with its reset.
/// Every line wraps; nothing is cut.
struct TranslatorRowView: View {
    let row: TranslatorPickerContent.Row
    let palette: ReaderPalette
    let onTap: () -> Void
    let onPencil: () -> Void
    let onReset: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    private var name: String { row.provider.rawValue.lowercased() }
    private var selected: Bool { row.selected }
    /// Secondary text on the card: dimmed ink, or the background's colour on the selected (ink) card.
    private func soft(_ alpha: Double, else colour: UIColor) -> Color {
        selected ? Color(palette.bg).opacity(alpha) : Color(colour)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                Button(action: onTap) { mainLines.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                    .accessibilityIdentifier("translator_row_\(name)")
                if row.hasKey { pencil }
            }
            if let usage = row.usage { usageLine(usage) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(selected ? palette.ink : palette.bg2)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(selected ? palette.ink : palette.edge), lineWidth: 1))
    }

    private var mainLines: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.provider.displayName)
                    .font(ChromeFonts.serif(15, weight: .medium, dynamicType: dynamicType))
                    .foregroundStyle(Color(selected ? palette.bg : palette.ink))
                Text(row.provider.description)
                    .font(ChromeFonts.serif(11, dynamicType: dynamicType))
                    .foregroundStyle(soft(0.75, else: palette.ink3))
                if let stars = row.stars {
                    starsLine(stars).padding(.top, 2)
                }
                if let note = row.note {
                    Text(note)
                        .font(ChromeFonts.mono(10, dynamicType: dynamicType))
                        .kerning(0.3)
                        .foregroundStyle(selected ? Color(palette.bg).opacity(0.85) : Color(UsageTone.warn))
                        .padding(.top, 2)
                }
                if let keyLine = row.keyLine {
                    Text(keyLine)
                        .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                        .kerning(0.4)
                        .foregroundStyle(soft(0.85, else: palette.ink2))
                        .padding(.top, 2)
                        .accessibilityIdentifier("translator_key_\(name)")
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color(palette.bg))
                    .accessibilityHidden(true)
            }
        }
    }

    /// Five stars and "OUR RATING", read out as one label; the label goes under the stars when the
    /// two do not fit side by side.
    private func starsLine(_ stars: Float) -> some View {
        let tone = soft(0.85, else: palette.ink2)
        let icons = HStack(spacing: 1) {
            ForEach(0..<5, id: \.self) { index in
                Image(systemName: Self.symbol(TranslatorPickerContent.star(index, of: stars)))
            }
        }
        .font(ChromeFonts.mono(11, dynamicType: dynamicType))
        let label = Text(TranslatorPickerContent.ourRating)
            .font(ChromeFonts.mono(10, dynamicType: dynamicType))
            .kerning(0.3)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { icons; label }
            VStack(alignment: .leading, spacing: 2) { icons; label.fixedSize(horizontal: false, vertical: true) }
        }
        .foregroundStyle(tone)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TranslatorPickerContent.ratingLabel(row.provider) ?? "")
        .accessibilityIdentifier("translator_rating_\(name)")
    }

    static func symbol(_ star: TranslatorPickerContent.Star) -> String {
        switch star {
        case .full: "star.fill"
        case .half: "star.leadinghalf.filled"
        case .empty: "star"
        }
    }

    private var pencil: some View {
        Button(action: onPencil) {
            Image(systemName: "pencil")
                .font(.system(size: 14))
                .foregroundStyle(Color(selected ? palette.bg : palette.ink2))
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(selected ? Color(palette.bg).opacity(0.18) : Color(palette.bg)))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(selected ? Color(palette.bg).opacity(0.35) : Color(palette.edge), lineWidth: 1))
                .padding(8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(-8)
        .accessibilityLabel("Edit \(row.provider.displayName) API key")
        .accessibilityIdentifier("translator_edit_\(name)")
    }

    private func usageLine(_ usage: TranslatorPickerContent.UsageLine) -> some View {
        let tone: Color = switch usage.tone {
        case .normal: soft(0.85, else: palette.ink2)
        case .warn: Color(UsageTone.warn)
        case .danger: Color(UsageTone.danger)
        }
        return HStack(alignment: .center, spacing: 6) {
            Text(usage.text)
                .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                .kerning(0.4)
                .foregroundStyle(tone)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("translator_usage_\(name)")
            Button(action: onReset) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(tone)
                    .frame(width: 20, height: 20)
                    .padding(8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(-8)
            .accessibilityLabel(TranslatorPickerContent.resetCounter)
            .accessibilityIdentifier("translator_reset_\(name)")
        }
    }
}
