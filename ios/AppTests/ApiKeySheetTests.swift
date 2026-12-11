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

    /// Question 4 (2026-12-11): a translator cannot be saved without a key (differs from Kotlin,
    /// which saves Azure keyless with a region alone).
    @Test("Save is enabled by a typed key or a stored key; not by blanks, not by a region alone")
    func canSave() {
        // Blank, nothing stored.
        #expect(!ApiKeySheetState.canSave(input: "", existing: false))
        #expect(!ApiKeySheetState.canSave(input: "  \n", existing: false))
        // A key stored.
        #expect(ApiKeySheetState.canSave(input: "", existing: true))
        // A key typed.
        #expect(ApiKeySheetState.canSave(input: "k", existing: false))
        // A region alone (Azure) is no key.
        var azure = ApiKeySheetState(provider: .azure, storedSecondary: "")
        azure.secondary = "westeurope"
        #expect(!azure.canSave(existing: false))
        azure.input = "k"
        #expect(azure.canSave(existing: false))
        for provider in TranslationProvider.allCases where provider.requiresApiKey {
            var state = ApiKeySheetState(provider: provider, storedSecondary: "westeurope")
            #expect(!state.canSave(existing: false), "\(provider)")
            state.input = "   "
            #expect(!state.canSave(existing: false), "\(provider)")
        }
    }

    @Test("without a key the state refuses Save: nothing is sent")
    func saveRefused() {
        var azure = ApiKeySheetState(provider: .azure, storedSecondary: "")
        azure.secondary = "westeurope"
        let azureSent = azure.save(existing: false)
        #expect(azureSent == nil)
        var deepl = ApiKeySheetState(provider: .deepl, storedSecondary: "")
        deepl.input = "  "
        let deeplSent = deepl.save(existing: false)
        #expect(deeplSent == nil)
    }

    @Test("a stored Azure key: Save with only the region changed keeps the key and sends the region")
    func regionOnlyChange() throws {
        var azure = ApiKeySheetState(provider: .azure, storedSecondary: "westeurope")
        azure.secondary = " eastus "
        let saved = azure.save(existing: true)
        let sent = try #require(saved)
        #expect(sent.key == nil, "nil keeps the stored key")
        #expect(sent.secondary == "eastus")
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
        let sent = azure.save(existing: false)
        #expect(sent?.key == "k")
        #expect(sent?.secondary == "global")
        var deepl = ApiKeySheetState(provider: .deepl, storedSecondary: "ignored")
        deepl.input = "k"
        let deeplSent = deepl.save(existing: false)
        #expect(deeplSent != nil)
        #expect(deeplSent?.secondary == nil)
    }

    @Test("the typed key is forgotten after Save, Clear and Cancel; the region opens with the stored one")
    func inputForgotten() {
        let opened = ApiKeySheetState(provider: .azure, storedSecondary: "westeurope")
        #expect(opened.secondary == "westeurope")

        var state = ApiKeySheetState(provider: .deepl, storedSecondary: "")
        state.input = Self.secret
        _ = state.save(existing: false)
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

    @Test("the key field offers no suggestions and is no password")
    func secureFieldTraits() async throws {
        try await withHostedField(existing: true) { field in
            #expect(field.textContentType == .oneTimeCode)
            #expect(field.autocorrectionType == .no)
            #expect(field.autocapitalizationType == .none)
            #expect(field.textContentType != .password && field.textContentType != .newPassword)
        }
    }
}
