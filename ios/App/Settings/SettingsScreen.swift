import MirrolitCore
import SwiftUI

/// Settings: the reading appearance (`SettingsScreen.kt:156-211`, without the split ratio, the
/// translation toggle and the default language of later phases), the library tier and, in debug
/// builds, the premium switch for testing (`SettingsScreen.kt`'s Premium and Debug sections).
struct SettingsScreen: View {
    let entitlement: any EntitlementRepository
    let appearance: LiveAppearance
    let preferences: any ReadingPreferences

    @State private var isPremium = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Reading") {
                    AppearanceControls(appearance: appearance.value, showsMargins: true) { transform in
                        preferences.updateAppearance(transform)
                    }
                    .padding(.vertical, 8)
                }
                Section("Premium") {
                    Text(isPremium
                        ? "Premium active · unlimited library"
                        : "Free tier · up to \(AddBookToLibraryUseCase.FREE_BOOK_LIMIT) books")
                        .foregroundStyle(.secondary)
                }
                #if DEBUG
                Section("Debug") {
                    Toggle(isOn: Binding(get: { isPremium }, set: { entitlement.setPremium($0) })) {
                        Text("Premium (debug)")
                        Text("Unlock unlimited library for testing. Debug builds only.")
                    }
                    .accessibilityIdentifier("settings_debug_premium_switch")
                    NavigationLink("Bergamot probe") { BergamotProbeView() }
                }
                #endif
            }
            .navigationTitle("Settings")
        }
        .task {
            for await premium in entitlement.premiumUpdates() { isPremium = premium }
        }
    }
}
