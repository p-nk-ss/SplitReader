import MirrolitCore
import SwiftUI

/// What the key sheet holds while it is open (`ApiKeyDialog`, `TranslatorPickerDialog.kt:295-416`;
/// notes §6.3): the key being typed and the region. It never holds the stored key — the sheet only
/// knows that one exists (`existing`, passed in on every draw) — and it forgets the typed key on
/// Save, Clear, Cancel and when the sheet goes. Not `Equatable`, and its descriptions and mirror
/// leave the typed key out, so neither a test dump nor a log line can carry it.
struct ApiKeySheetState: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    static let title = "API key"
    static let save = "Save"
    static let clear = "Clear"
    static let cancel = "Cancel"
    static let existingPlaceholder = "•••••••••• (existing key hidden)"
    static let emptyPlaceholder = "Paste key…"
    /// The field's VoiceOver label (the field's value is never read out).
    static let fieldLabel = "API key"

    static func message(_ provider: TranslationProvider) -> String {
        "Paste your \(provider.displayName) API key. Keys are stored encrypted on this device."
    }

    static func help(_ provider: TranslationProvider) -> String? {
        provider.helpUrl.map { "Get a key: \($0)" }
    }

    /// Clear forgets a stored key: only shown when one is stored.
    static func showsClear(existing: Bool) -> Bool { existing }

    static func placeholder(existing: Bool) -> String {
        existing ? existingPlaceholder : emptyPlaceholder
    }

    let provider: TranslationProvider
    /// The key being typed; empty when the sheet opens, whatever is stored.
    var input = ""
    /// The secondary setting being typed (Azure's region), prefilled with the stored one.
    var secondary: String

    /// `storedSecondary`: the stored region ("" when none); the region is not a secret.
    init(provider: TranslationProvider, storedSecondary: String) {
        self.provider = provider
        secondary = storedSecondary
    }

    /// Save needs a key: one typed, or one already stored (Save then keeps it and stores the region:
    /// how Azure's region alone is changed). A region typed without a key is not enough (user's
    /// decision of 2026-12-11; Kotlin enables Save for it and stores the provider keyless).
    static func canSave(input: String, existing: Bool) -> Bool {
        !isBlank(input) || existing
    }

    /// What Save sends: the key trimmed, nil when blank (the stored key is kept); the region trimmed
    /// (nil for a provider without one).
    static func saved(key: String, secondary: String?) -> (key: String?, secondary: String?) {
        let key = trimmed(key)
        return (key.isEmpty ? nil : key, secondary.map(trimmed))
    }

    func canSave(existing: Bool) -> Bool {
        Self.canSave(input: input, existing: existing)
    }

    /// Save: what to send, and the typed key is forgotten; nil (nothing to send) when Save is not
    /// available (`canSave`).
    mutating func save(existing: Bool) -> (key: String?, secondary: String?)? {
        guard canSave(existing: existing) else { return nil }
        let result = Self.saved(key: input, secondary: secondaryInput)
        input = ""
        return result
    }

    /// Clear, Cancel, or the sheet going away: the typed key is forgotten.
    mutating func forget() {
        input = ""
    }

    static let keyEntered = "Key entered"

    /// What VoiceOver says the field holds — never its text: "Key entered" once something is typed,
    /// else the placeholder.
    func fieldValue(existing: Bool) -> String {
        input.isEmpty ? Self.placeholder(existing: existing) : Self.keyEntered
    }

    /// The region field's text, only for a provider that has one.
    private var secondaryInput: String? { provider.secondaryLabel == nil ? nil : secondary }

    private static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func isBlank(_ s: String) -> Bool { trimmed(s).isEmpty }

    var description: String { "ApiKeySheetState(\(provider.rawValue), input: \(input.isEmpty ? "empty" : "<hidden>"))" }
    var debugDescription: String { description }
    var customMirror: Mirror {
        Mirror(self, children: ["provider": provider, "hasInput": !input.isEmpty], displayStyle: .struct)
    }
}

/// The key sheet: the message, a secure key field (never filled with the stored key), Azure's region,
/// Save / Clear (only with a stored key) / Cancel, and where to get a key. A sheet over the picker
/// (never a pushed screen); there is no validation request (a bad key shows when translating).
struct ApiKeySheet: View {
    let provider: TranslationProvider
    /// A key is stored (`config.configs[p]?.configured`), as it is now.
    let existing: Bool
    let palette: ReaderPalette
    /// Save: the trimmed key (nil keeps the stored one) and the trimmed region.
    let onSave: (_ key: String?, _ secondary: String?) -> Void
    let onClear: () -> Void
    let onCancel: () -> Void

    @State private var state: ApiKeySheetState
    @Environment(\.dynamicTypeSize) private var dynamicType

    init(
        provider: TranslationProvider, existing: Bool, storedSecondary: String, palette: ReaderPalette,
        onSave: @escaping (_ key: String?, _ secondary: String?) -> Void, onClear: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.provider = provider
        self.existing = existing
        self.palette = palette
        self.onSave = onSave
        self.onClear = onClear
        self.onCancel = onCancel
        _state = State(initialValue: ApiKeySheetState(provider: provider, storedSecondary: storedSecondary))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PickerSheetHeader(eyebrow: provider.displayName, title: ApiKeySheetState.title, palette: palette)
                Text(ApiKeySheetState.message(provider))
                    .font(ChromeFonts.serif(13, dynamicType: dynamicType))
                    .foregroundStyle(Color(palette.ink2))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
                keyField.padding(.top, 12)
                if let label = provider.secondaryLabel {
                    Text(label.uppercased())
                        .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                        .kerning(0.5)
                        .foregroundStyle(Color(palette.ink3))
                        .padding(.top, 12)
                    regionField.padding(.top, 6)
                }
                buttons.padding(.top, 16)
                if let help = ApiKeySheetState.help(provider) {
                    Text(help)
                        .font(ChromeFonts.serif(11, dynamicType: dynamicType))
                        .foregroundStyle(Color(palette.ink3))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)
            .padding(.bottom, 16)
        }
        .background(Color(palette.bg).ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationBackground(Color(palette.bg))
        .onDisappear { state.forget() }
    }

    private var keyField: some View {
        SecureField(
            "", text: $state.input,
            prompt: Text(ApiKeySheetState.placeholder(existing: existing)).foregroundStyle(Color(palette.ink3)))
        .font(ChromeFonts.mono(13, dynamicType: dynamicType))
        .foregroundStyle(Color(palette.ink))
        // Not a password: no offer to save it, no suggestions, no corrections.
        .textContentType(.oneTimeCode)
        .keyboardType(.asciiCapable)
        .autocorrectionDisabled(true)
        .textInputAutocapitalization(.never)
        .submitLabel(.done)
        .fieldBox(palette)
        .accessibilityLabel(ApiKeySheetState.fieldLabel)
        .accessibilityValue(state.fieldValue(existing: existing))
        .accessibilityIdentifier("api_key_field")
    }

    private var regionField: some View {
        TextField(
            "", text: $state.secondary,
            prompt: Text(provider.secondaryPlaceholder ?? "").foregroundStyle(Color(palette.ink3)))
        .font(ChromeFonts.mono(13, dynamicType: dynamicType))
        .foregroundStyle(Color(palette.ink))
        .textContentType(nil)
        .autocorrectionDisabled(true)
        .textInputAutocapitalization(.never)
        .fieldBox(palette)
        .accessibilityLabel(provider.secondaryLabel ?? "")
        .accessibilityIdentifier("api_key_region")
    }

    private var buttons: some View {
        // One row when they fit, else one per row: never squeezed.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttonList }
            VStack(alignment: .leading, spacing: 8) { buttonList }
        }
    }

    @ViewBuilder
    private var buttonList: some View {
        SheetButton(
            title: ApiKeySheetState.save, primary: true, enabled: state.canSave(existing: existing), palette: palette
        ) {
            guard let saved = state.save(existing: existing) else { return }
            onSave(saved.key, saved.secondary)
        }
        .accessibilityIdentifier("api_key_save")
        if ApiKeySheetState.showsClear(existing: existing) {
            SheetButton(title: ApiKeySheetState.clear, primary: false, enabled: true, palette: palette) {
                state.forget()
                onClear()
            }
            .accessibilityIdentifier("api_key_clear")
        }
        SheetButton(title: ApiKeySheetState.cancel, primary: false, enabled: true, palette: palette) {
            state.forget()
            onCancel()
        }
        .accessibilityIdentifier("api_key_cancel")
    }
}

private extension View {
    func fieldBox(_ palette: ReaderPalette) -> some View {
        padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(palette.bg2)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(palette.edge), lineWidth: 1))
    }
}

/// The picker's and the key sheet's eyebrow and title (`EditorialDialog`).
struct PickerSheetHeader: View {
    let eyebrow: String
    let title: String
    let palette: ReaderPalette

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(eyebrow.uppercased())
                .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                .kerning(0.5)
                .foregroundStyle(Color(palette.ink3))
            Text(title)
                .font(ChromeFonts.serif(24, weight: .medium, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.ink))
                .accessibilityAddTraits(.isHeader)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A dialog button (`DialogButton`): ink-filled when primary, outlined otherwise; dimmed when disabled.
struct SheetButton: View {
    let title: String
    let primary: Bool
    let enabled: Bool
    let palette: ReaderPalette
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(ChromeFonts.serif(13, weight: .medium, dynamicType: dynamicType))
                .foregroundStyle(Color(!enabled ? palette.ink3 : primary ? palette.bg : palette.ink))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color(enabled && primary ? palette.ink : palette.bg2)))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(primary ? palette.ink : palette.edge), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}
