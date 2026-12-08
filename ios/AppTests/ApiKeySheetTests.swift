import MirrolitCore
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// The key sheet (`ApiKeyDialog`, notes §6.3): Save's enabling and what it sends, Clear only with a
/// stored key, and the key's safety — the stored key is never loaded, the typed one is forgotten on
/// Save, Clear and Cancel and never appears in a description, a dump or the field's value.
@MainActor
struct ApiKeySheetTests {
    private static let secret = "sk-SECRET-0123456789"

    @Test("Save is enabled by a typed key, a stored key, or a typed region; not by blanks")
    func canSave() {
        // Blank, nothing stored.
        #expect(!ApiKeySheetState.canSave(input: "", secondary: nil, existing: false))
        #expect(!ApiKeySheetState.canSave(input: "  \n", secondary: "   ", existing: false))
        // A key stored.
        #expect(ApiKeySheetState.canSave(input: "", secondary: nil, existing: true))
        // A region alone (Azure).
        #expect(ApiKeySheetState.canSave(input: "", secondary: "westeurope", existing: false))
        // Both.
        #expect(ApiKeySheetState.canSave(input: "k", secondary: "westeurope", existing: false))
        #expect(ApiKeySheetState.canSave(input: "k", secondary: nil, existing: false))
        // The state asks with the region only for a provider that has one.
        var deepl = ApiKeySheetState(provider: .deepl, storedSecondary: "")
        deepl.secondary = "westeurope"
        #expect(!deepl.canSave(existing: false))
        var azure = ApiKeySheetState(provider: .azure, storedSecondary: "")
        azure.secondary = "westeurope"
        #expect(azure.canSave(existing: false))
    }

    @Test("Save sends the key trimmed, or nil to keep the stored one, and the region trimmed")
    func savedValues() {
        let trimmed = ApiKeySheetState.saved(key: "  abc:fx \n", secondary: " westeurope ")
        #expect(trimmed.key == "abc:fx")
        #expect(trimmed.secondary == "westeurope")
        let blank = ApiKeySheetState.saved(key: "   ", secondary: nil)
        #expect(blank.key == nil)
        #expect(blank.secondary == nil)
        #expect(ApiKeySheetState.saved(key: "", secondary: "  ").secondary == "")

        var azure = ApiKeySheetState(provider: .azure, storedSecondary: "global")
        azure.input = " k "
        let sent = azure.save()
        #expect(sent.key == "k")
        #expect(sent.secondary == "global")
        var deepl = ApiKeySheetState(provider: .deepl, storedSecondary: "ignored")
        deepl.input = "k"
        #expect(deepl.save().secondary == nil)
    }

    @Test("the typed key is forgotten after Save, Clear and Cancel; the sheet opens empty whatever is stored")
    func inputForgotten() {
        let opened = ApiKeySheetState(provider: .azure, storedSecondary: "westeurope")
        #expect(opened.input == "")
        #expect(opened.secondary == "westeurope")

        var state = ApiKeySheetState(provider: .deepl, storedSecondary: "")
        state.input = Self.secret
        _ = state.save()
        #expect(state.input == "")
        state.input = Self.secret
        state.forget()
        #expect(state.input == "")
    }

    @Test("the typed key appears in no description, dump or VoiceOver value")
    func keyNeverDescribed() {
        var state = ApiKeySheetState(provider: .deepl, storedSecondary: "")
        state.input = Self.secret
        var dumped = ""
        dump(state, to: &dumped)
        for text in [String(describing: state), String(reflecting: state), dumped, "\(state)"] {
            #expect(!text.contains(Self.secret), "\(text)")
            #expect(!text.contains("SECRET"), "\(text)")
        }
        #expect(state.fieldValue(existing: true) == "Key entered")
        state.forget()
        #expect(state.fieldValue(existing: true) == "•••••••••• (existing key hidden)")
        #expect(state.fieldValue(existing: false) == "Paste key…")
    }

    @Test("the texts, verbatim; Clear only with a stored key")
    func texts() {
        #expect(ApiKeySheetState.placeholder(existing: true) == "•••••••••• (existing key hidden)")
        #expect(ApiKeySheetState.placeholder(existing: false) == "Paste key…")
        #expect(ApiKeySheetState.message(.deepl) == "Paste your DeepL API key. Keys are stored encrypted on this device.")
        #expect(ApiKeySheetState.help(.azure) == "Get a key: portal.azure.com → Translator resource → Keys and Endpoint")
        #expect(ApiKeySheetState.help(.bergamot) == nil)
        #expect(ApiKeySheetState.showsClear(existing: true))
        #expect(!ApiKeySheetState.showsClear(existing: false))
    }

    // MARK: - The drawn field

    /// The sheet hosted in a window; `body` gets the key field.
    private func withHostedField(
        existing: Bool, provider: TranslationProvider = .deepl, _ body: (UITextField) async throws -> Void
    ) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 800)
        let sheet = ApiKeySheet(
            provider: provider, existing: existing, storedSecondary: "", palette: ReaderPalette.of(.PAPER),
            onSave: { _, _ in }, onClear: {}, onCancel: {})
        window.rootViewController = UIHostingController(rootView: sheet)
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        var field: UITextField?
        for _ in 0..<200 where field == nil {
            window.layoutIfNeeded()
            field = Self.textFields(in: window).first { $0.isSecureTextEntry }
            if field == nil { try? await Task.sleep(for: .milliseconds(5)) }
        }
        try await body(try #require(field, "no secure field drawn"))
    }

    private static func textFields(in view: UIView) -> [UITextField] {
        ((view as? UITextField).map { [$0] } ?? []) + view.subviews.flatMap { textFields(in: $0) }
    }

    @Test("the key field is a secure field that starts empty, offers no suggestions and is no password")
    func secureFieldTraits() async throws {
        try await withHostedField(existing: true) { field in
            #expect(field.isSecureTextEntry)
            #expect((field.text ?? "").isEmpty)
            #expect(field.textContentType == .oneTimeCode)
            #expect(field.autocorrectionType == .no)
            #expect(field.autocapitalizationType == .none)
            #expect(field.textContentType != .password && field.textContentType != .newPassword)
        }
    }
}
