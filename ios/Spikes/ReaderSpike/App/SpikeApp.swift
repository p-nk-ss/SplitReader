import SwiftUI

@main
struct SpikeApp: App {
    @State private var model = SpikeModel()
    var body: some Scene {
        WindowGroup { RootView(model: model) }
    }
}

/// SwiftUI chrome: a top bar and a footer that take their height from the list, plus the hidden
/// elements the UI tests read.
struct RootView: View {
    let model: SpikeModel

    var body: some View {
        VStack(spacing: 0) {
            if model.barsShown {
                Text("Chapter bar").font(.headline).frame(maxWidth: .infinity).frame(height: 56)
                    .background(.bar)
            }
            if model.options.swiftUI {
                SwiftUIReader(model: model)
            } else {
                ReaderRepresentable(model: model)
            }
            if model.barsShown {
                Text(model.position).font(.footnote.monospacedDigit()).frame(maxWidth: .infinity)
                    .frame(height: 44).background(.bar)
            }
        }
        .overlay(alignment: .topLeading) { StatusElements(model: model) }
    }
}

/// Near-invisible text elements: visible to XCUITest, not to the reader, never hit-tested.
private struct StatusElements: View {
    let model: SpikeModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            hidden(model.position, "spike.position")
            hidden(model.position2, "spike.position2")
            hidden(model.late.isEmpty ? " " : model.late, "spike.late")
            hidden(model.word.isEmpty ? " " : model.word, "spike.word")
            hidden(model.barsShown ? "shown" : "hidden", "spike.bars")
            if model.settled { hidden("settled", "spike.settled") }
            if model.holding { hidden("holding", "spike.holding") }
            hidden((model.options.swiftUI ? "swiftui " : "uikit ") + HoldStats.shared.text, "spike.debug")
            if model.options.measure { hidden(model.metrics.isEmpty ? " " : model.metrics, "spike.metrics") }
        }
        .allowsHitTesting(false)
    }

    private func hidden(_ text: String, _ id: String) -> some View {
        Text(text).font(.system(size: 2)).opacity(0.02).accessibilityIdentifier(id)
    }
}
