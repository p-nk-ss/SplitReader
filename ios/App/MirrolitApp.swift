import os
import SwiftUI

@main
struct MirrolitApp: App {
    /// The composition root, built once; a container that cannot open its database leaves the app
    /// with nothing to show but the reason.
    @State private var container = Result {
        do {
            return try MirrolitApp.makeContainer()
        } catch {
            // The screen shows the plain message; the cause (a launch error's detail) goes to the log.
            Logger(subsystem: "io.mirrolit.app", category: "launch").error("launch failed: \(String(reflecting: error), privacy: .public)")
            throw error
        }
    }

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
        for problem in [launch.packsProblem, launch.catalogProblem].compactMap({ $0 }) {
            Logger(subsystem: "io.mirrolit.app", category: "debug").error("\(problem, privacy: .public)")
        }
        try launch.eraseDataIfAsked()
        let container = try AppContainer.live(fetcher: launch.packFetcher(), translators: launch.translatorBackends(),
            catalogTransport: launch.catalogTransport())
        launch.applyTarget(to: container.preferences)
        launch.startImports(into: container.libraryViewModel)
        return container
        #else
        return try AppContainer.live()
        #endif
    }
}
