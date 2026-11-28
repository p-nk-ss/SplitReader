import SwiftUI
import UIKit

/// Bumped on every translation arrival so the realized SwiftUI rows re-read their text.
@Observable
final class TranslationTicker {
    var version = 0
}

/// TextKit paragraph inside SwiftUI. Its own tap recognizer reports a word, or toggles the bars when
/// the tap is not on a word; `lastConsumed` lets the row's SwiftUI tap ignore the same touch.
struct TextBlock: UIViewRepresentable {
    let text: NSAttributedString
    let id: String
    let onWord: (String) -> Void
    let onElsewhere: () -> Void

    @MainActor static var lastConsumed = Date.distantPast

    func makeUIView(context: Context) -> TextBlockView {
        let v = TextBlockView()
        v.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:))))
        return v
    }

    func updateUIView(_ v: TextBlockView, context: Context) {
        context.coordinator.parent = self
        v.set(text)
        v.accessibilityIdentifier = id
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TextBlockView, context: Context) -> CGSize? {
        guard let w = proposal.width, w.isFinite, w > 0 else { return nil }
        return CGSize(width: w, height: uiView.height(forWidth: w))
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject {
        var parent: TextBlock
        init(parent: TextBlock) { self.parent = parent }
        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let v = g.view as? TextBlockView else { return }
            TextBlock.lastConsumed = Date()
            if let w = v.word(at: g.location(in: v)) { parent.onWord(w) } else { parent.onElsewhere() }
        }
    }
}

struct SwiftUIRow: View {
    let row: Int
    let role: Pane.Role
    let model: SpikeModel
    let ticker: TranslationTicker

    var body: some View {
        content
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                if Date().timeIntervalSince(TextBlock.lastConsumed) > 0.3 { model.barsShown.toggle() }
            }
    }

    @ViewBuilder private var content: some View {
        switch model.book.rows[row] {
        case .masthead(let c):
            Text("Chapter \(c + 1)").font(.custom("Georgia-Bold", size: 30))
                .frame(maxWidth: .infinity).frame(height: Metrics.mastheadHeight)
        case .picture(let g):
            let hues: [Color] = [.teal, .orange, .indigo, .pink, .green]
            hues[g % hues.count]
                .aspectRatio(Book.pictureSize.width / Book.pictureSize.height, contentMode: .fit)
                .frame(maxWidth: Book.pictureSize.width)
                .padding(.horizontal, Metrics.margin).padding(.vertical, Metrics.rowPadding)
        case .paragraph(let g):
            paragraph(g)
                .padding(.horizontal, Metrics.margin).padding(.vertical, Metrics.rowPadding)
        }
    }

    @ViewBuilder private func paragraph(_ g: Int) -> some View {
        let p = model.book.paragraphs[g]
        let _ = ticker.version
        let original = block(Typography.attributed(p.text), "p.\(p.chapter).\(p.index)")
        let translation = block(model.translations.text(g).map { Typography.attributed($0) }
            ?? Typography.attributed("Translating…", placeholder: true), "t.\(p.chapter).\(p.index)")
        switch role {
        case .sideBySide:
            HStack(alignment: .top, spacing: Metrics.gutter) { original; translation }
        case .original: original
        case .translation: translation
        }
    }

    private func block(_ text: NSAttributedString, _ id: String) -> some View {
        TextBlock(text: text, id: id, onWord: { model.word = $0 }, onElsewhere: { model.barsShown.toggle() })
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
