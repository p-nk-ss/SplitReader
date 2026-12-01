import SwiftUI

/// The app's tabs. Catalog, Words and Almanac arrive with their phases.
struct RootTabs: View {
    let container: AppContainer

    var body: some View {
        TabView {
            Tab("Library", systemImage: "books.vertical") {
                LibraryScreen(viewModel: container.libraryViewModel, files: container.files, parse: container.parse)
            }
            Tab("Settings", systemImage: "gearshape") {
                SettingsScreen(entitlement: container.entitlement)
            }
        }
    }
}
