import MirrolitCore
import os
import SwiftUI

@main
struct MirrolitApp: App {
    /// The composition root, built once; a container that cannot open its database leaves the app
    /// with nothing to show but the reason.
    @State private var launched = Result {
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
            switch launched {
            case .success(let launched):
                #if DEBUG
                RootTabs(container: launched.container, speechProbe: launched.speechProbe)
                #else
                RootTabs(container: launched.container)
                #endif
            case .failure(let error):
                ContentUnavailableView(
                    "Mirrolit can't open its library", systemImage: "exclamationmark.triangle",
                    description: Text(error.localizedDescription))
            }
        }
    }

    /// The container and, in debug builds under `-debugSpeech`, the silent speech output its probe reads.
    struct Launched {
        let container: AppContainer
        #if DEBUG
        let speechProbe: DebugSpeechOutput?
        #endif
    }

    /// The live container; debug builds first apply the launch arguments (`DebugLaunch`).
    private static func makeContainer() throws -> Launched {
        #if DEBUG
        let launch = DebugLaunch.current
        for problem in [launch.packsProblem, launch.catalogProblem].compactMap({ $0 }) {
            Logger(subsystem: "io.mirrolit.app", category: "debug").error("\(problem, privacy: .public)")
        }
        try launch.eraseDataIfAsked()
        // -debugSpeech: the real synthesizer over the container's own preferences, speaking nothing.
        var speechProbe: DebugSpeechOutput?
        let speech: ((any ReadingPreferences) -> any SpeechSynthesizer)? = launch.speech
            ? { preferences in
                let (synthesizer, output) = launch.speechSynthesizer(preferences: preferences)!
                speechProbe = output
                return synthesizer
            }
            : nil
        let container = try AppContainer.live(fetcher: launch.packFetcher(), translators: launch.translatorBackends(),
            catalogTransport: launch.catalogTransport(), speech: speech,
            sessionHeadStart: launch.sessionHeadStart ?? .zero)
        launch.applyTarget(to: container.preferences)
        launch.applyTtsRate(to: container.preferences)
        launch.startImports(into: container.libraryViewModel)
        return Launched(container: container, speechProbe: speechProbe)
        #else
        return Launched(container: try AppContainer.live())
        #endif
    }
}
