import SwiftUI

/// The app's tabs. Catalog, Words and Almanac arrive with their phases. A book file opened from
/// another app ("Open in Mirrolit") switches to the Library and is imported there.
struct RootTabs: View {
    let container: AppContainer

    enum Destination: Hashable {
        case library
        case settings
    }

    @State private var selection = Destination.library

    var body: some View {
        TabView(selection: $selection) {
            Tab("Library", systemImage: "books.vertical", value: Destination.library) {
                LibraryScreen(viewModel: container.libraryViewModel, files: container.files, parse: container.parse)
            }
            Tab("Settings", systemImage: "gearshape", value: Destination.settings) {
                SettingsScreen(entitlement: container.entitlement)
            }
        }
        .onOpenURL { url in
            selection = .library
            container.incomingFiles.handle(url)
        }
    }
}
