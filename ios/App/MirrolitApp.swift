import SwiftUI

@main
struct MirrolitApp: App {
    /// The composition root, built once; a container that cannot open its database leaves the app
    /// with nothing to show but the reason.
    @State private var container = Result { try AppContainer.live() }

    var body: some Scene {
        WindowGroup {
            switch container {
            case .success(let container):
                RootTabs(container: container)
            case .failure(let error):
                ContentUnavailableView(
                    "Mirrolit can't open its library", systemImage: "exclamationmark.triangle",
                    description: Text(error.localizedDescription))
            }
        }
    }
}
