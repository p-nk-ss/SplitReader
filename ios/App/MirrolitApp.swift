import SwiftUI

@main
struct MirrolitApp: App {
    /// The composition root, built once; a container that cannot open its database leaves the app
    /// with nothing to show but the reason.
    @State private var container = Result { try MirrolitApp.makeContainer() }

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

    /// The live container; debug builds first apply the launch arguments (`DebugLaunch`).
    private static func makeContainer() throws -> AppContainer {
        #if DEBUG
        let launch = DebugLaunch.current
        try launch.eraseDataIfAsked()
        let container = try AppContainer.live(fetcher: launch.packFetcher())
        launch.applyTarget(to: container.preferences)
        launch.startImports(into: container.libraryViewModel)
        return container
        #else
        return try AppContainer.live()
        #endif
    }
}
